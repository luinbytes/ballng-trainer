-- Autopilot core for beamnglfun_menu: the game's AI drives the player vehicle with the Drive page
-- settings, driver input takes control back, police are avoided (no speeding near them, flight from a
-- pursuit), posted speed limits are followed with an optional margin, a stuck car is put back on the
-- road, and BeamNG.Earth's GPS autodrive is taken over while it runs.
-- Required as ge/extensions/beamnglfun/autopilot. Not an extension. Game globals are read at call time.

local earth = require("ge/extensions/beamnglfun/earth")
local detour = require("ge/extensions/beamnglfun/detour")
local hazard = require("ge/extensions/beamnglfun/hazard")

local autopilot = {}

local MS_TO_KMH = 3.6
-- A police car within nearDistance m makes the AI keep to the posted limit, since speeding near police
-- starts a pursuit (gameplay/police.lua score levels). A pursuit of the player makes it run (see
-- RUN_COMMAND) or flee. After the pursuit ends and every police car has stayed beyond clearDistance m
-- for clearSeconds, the interrupted mode resumes.
local COP_AVOIDANCE = {nearDistance = 120, clearDistance = 250, clearSeconds = 5}
local CHECK_INTERVAL = 0.5        -- s between police, speed limit, stuck, and BeamNG.Earth checks
local SPEED_RESEND_DELTA = 0.5    -- m/s the target speed must change by before it is sent again
-- ai.lua awarenessForceCoef scales how far the path bends around other cars (default 0.25). Higher keeps
-- speed by swerving past traffic instead of braking behind it, and gives police cars a wider berth.
local AWARENESS = {default = 0.25, avoiding = 0.5, police = 0.9}
local NEAR_POLICE_COMMAND = string.format("ai.setSpeedMode('legal') ai.setParameters({awarenessForceCoef = %f})",
  AWARENESS.police)
-- The police arrest a car that stays slow within 20 m of a slow police car for 5 s, and give up once
-- they stay 200 m away (80 m out of sight) for 45 s (gameplay/traffic/vehicle.lua pursuit timers). So
-- a chased AI with somewhere to go keeps driving there flat out, swerving around every car, police
-- included. Flee mode (ai.lua fleePlan) is slow and turns back toward the police on a sparse road
-- network, so it is kept only for modes without a destination.
local RUN_COMMAND = string.format("ai.setAggression(1) ai.setAvoidCars('on') ai.driveInLane('off') ai.setRacing(true) "
  .. "ai.setSpeedMode('off') ai.setParameters({awarenessForceCoef = %f})", AWARENESS.police)
-- Slower than speed m/s for seconds of simulated time counts as stuck. The first fix is the game's own
-- rewind along the path the car drove (rewindSeconds of it); stuck again within retryWindow s of that
-- means the rewind did not help, so the car goes to the last road instead. Traffic mode is left alone
-- because it waits at red lights.
-- A car that has driven less than minDriven m since the autopilot started only gets its AI restarted:
-- the rewind replays the car's recorded history, which reaches back across a teleport.
local STUCK = {speed = 1.5, seconds = 12, rewindSeconds = 3, resumeDelay = 1.5, retryWindow = 60, minDriven = 50}
-- During a pursuit nothing is teleported. A car slower than slowSpeed m/s for slowSeconds with vehicles
-- across its lane (a police roadblock) drives a detour around them, well inside the 5 s arrest time; a
-- car stuck for stuckSeconds with nothing in front backs up and tries again. slack s are added to a
-- detour's planned duration before the AI takes over again. A second detour within retryWindow s tries
-- the other side first.
local CHASED = {slowSpeed = 4, slowSeconds = 1, stuckSeconds = 2.5, slack = 2, retryWindow = 20}
-- Stuck detection that low speed alone misses. Progress: the car must have moved minDistance m in a
-- straight line over the last window s (chasedWindow s in a pursuit), so wheel spin, rocking back and
-- forth, and crawling into bushes count as stuck while the speedometer still moves. Off road: farther
-- than offRoadDistance m beyond the nearest road's edge for offRoadSeconds makes the car drive back to
-- it. Neither is checked in the first grace s after the AI starts, while it gets going. The first
-- escapes driven within escapeWindow s come before the rewind (only escapes during a pursuit), each
-- reversing to the next of escapeSides.
local PROGRESS = {window = 15, chasedWindow = 6, minDistance = 10, offRoadDistance = 6, offRoadSeconds = 3, grace = 5,
  escapes = 2, escapeWindow = 60, escapeSides = {1, -1, 0}}

-- Every interval s the closest approach of each nearby vehicle is predicted (hazard.lua). A conflict
-- within horizon s caps the speed at a share of the current speed, from minShare when it is about to
-- happen to maxShare at the horizon (never below minSpeed m/s), and raises the AI's swerve force to
-- awareness. Normal driving returns after clearSeconds without a conflict. In a pursuit police cars
-- are ignored and the shares are chasedShares: braking for a chaser is what an arrest needs, so a
-- chased car swerves rather than stops.
local HAZARD = {interval = 0.1, horizon = 3, clearSeconds = 1, awareness = 1.2, minSpeed = 3, minShare = 0.3, maxShare = 0.8,
  chasedShares = {0.6, 0.9}}

autopilot.COP_NEAR_DISTANCE = COP_AVOIDANCE.nearDistance

-- The Drive page edits these and then calls applySettings().
-- speedLimitKmh: a cap, 0 for none. limitPercent: the speed as a percentage of the posted limits (100 to
-- 300). The AI's limit speed mode is a ceiling, so it still brakes for corners at any percentage.
-- overtake: ai.lua's racing planner, which builds left and right alternative plans and switches to one
-- when a vehicle ahead slows the car and the pass is faster and within grip (ai.lua opt.racing, manual
-- mode only). anticipate: slow down and swerve harder for predicted crashes (HAZARD).
autopilot.settings = {
  aggression = 0.5, speedLimitKmh = 0, followPostedLimits = true, limitPercent = 100,
  driveInLane = true, avoidCars = true, avoidCops = false, takeOverEarth = true, chaseCamera = true,
  overtake = true, anticipate = true,
}

local active               -- {label, vehicleId, build, kind, destination} while the AI drives
local last                 -- {label, build, kind, destination} for resuming
local status = ""
local fleeing              -- {id, distance, isRunning} of the nearest police car during a pursuit
local copNearDistance      -- m to the nearest police car while it keeps the AI at the limit, else nil
local clearTime, checkTimer, simTime = 0, 0, 0
local stuckTime = 0        -- s of simulated time below STUCK.speed
local recovery             -- {phase = "rewind" or "settle", timer} while a stuck recovery runs
local sinceRewind = math.huge -- s of simulated time since the last rewind
local sentSpeed            -- m/s last sent by the speed controller, nil when it must send again
local slowTime = 0         -- s of simulated time below CHASED.slowSpeed during a pursuit
local lastDetour           -- {side, age} of the newest detour around a block
local drivenSinceEngage = 0 -- m driven since the autopilot last started
local hazardTimer, hazardClearTime = 0, 0
local hazardCommand        -- vehicle Lua slowing the AI for the current predicted conflict, nil when none
local hazardId             -- vehicle id of that conflict
local progressSamples = {} -- {pos, time} of the car every check since the AI started, oldest first
local driveTime = 0        -- s of simulated time since the AI started
local offRoadTime = 0      -- s of simulated time beyond PROGRESS.offRoadDistance
local escapes = {count = 0, age = math.huge} -- escape maneuvers driven, and s since the newest

local function resetProgress()
  progressSamples, driveTime, offRoadTime = {}, 0, 0
end

-- With a margin or a cap the controller below sets the speed from the road under the car. Plain posted
-- limits use the AI's own legal mode, which also slows down ahead of a lower limit.
local function usesSpeedController()
  local s = autopilot.settings
  return s.followPostedLimits and (s.limitPercent > 100 or s.speedLimitKmh >= 1)
end

local function speedCommand()
  local s = autopilot.settings
  if s.followPostedLimits then return "ai.setSpeedMode('legal')" end
  if s.speedLimitKmh >= 1 then
    return string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", s.speedLimitKmh / MS_TO_KMH)
  end
  return "ai.setSpeedMode('off')"
end

-- The Drive page settings as vehicle Lua. Traffic mode keeps its own lane and speed rules.
function autopilot.settingsCommand(isTraffic)
  local s = autopilot.settings
  local command = string.format("ai.setAggression(%f) ai.setAvoidCars(%q) ai.setParameters({awarenessForceCoef = %f}) ai.setRacing(%s)",
    s.aggression, s.avoidCars and "on" or "off", s.avoidCars and AWARENESS.avoiding or AWARENESS.default, tostring(s.overtake))
  if isTraffic then return command end
  return command .. string.format(" ai.driveInLane(%q) ", s.driveInLane and "on" or "off") .. speedCommand()
end

-- Appended to every path BeamNG.Earth gives the AI (earth.overridePaths), so the Drive page settings
-- replace the ones Earth passes to ai.driveUsingPath.
-- The vehicle Lua for how the AI drives right now: running from a pursuit, or the Drive page style with
-- the posted limit near police.
local function drivingCommand()
  if fleeing then return RUN_COMMAND end
  local isTraffic = active.kind == "traffic"
  -- The settings leave traffic's speed mode alone, so undo the limit a predicted conflict set.
  return autopilot.settingsCommand(isTraffic) .. (isTraffic and " ai.setSpeedMode('legal')" or "")
    .. (copNearDistance and (" " .. NEAR_POLICE_COMMAND) or "")
end

local function limitCommand(speed)
  return string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", speed)
end

-- The speed controller's last speed rides along, or every new path part (each a few seconds apart)
-- drops the AI to the plain posted limit until the next check, and it brakes (ai.lua:3794-3805).
local function earthPathSuffix(ids)
  if not (active and active.kind == "earth") then return nil end
  local speedHold = hazardCommand
  if not speedHold and sentSpeed and not fleeing and usesSpeedController() then speedHold = limitCommand(sentSpeed) end
  if not speedHold then sentSpeed = nil end
  return drivingCommand() .. (speedHold and (" " .. speedHold) or "")
end

-- The chase camera stays behind the car through rewinds and teleports. The orbit and external cameras
-- keep their own angle and end up beside or in front of the car after one.
local function useChaseCamera()
  if not (autopilot.settings.chaseCamera and core_camera) then return end
  if core_camera.getActiveCamName(0) ~= "chase" then core_camera.setByName(0, "chase") end
end

local function watchCommand(kind)
  return " extensions.load('beamnglfun_car') beamnglfun_car.watchTakeover(true" .. (kind == "earth" and ", true)" or ")")
end

local function disableVehicle(veh)
  if veh then
    veh:queueLuaCommand("ai.setMode('disabled') if beamnglfun_car then beamnglfun_car.watchTakeover(false) end")
  end
end

-- build(veh, destination) returns the vehicle Lua that starts the AI and, when it drives to a road node,
-- that node; or nil and a reason. destination: the node to keep driving to when resuming, else nil. kind: "earth" when BeamNG.Earth's autodrive feeds the AI (build turned it on),
-- "traffic" for traffic mode, or nil.
function autopilot.engage(label, build, kind, destination)
  local veh = getPlayerVehicle(0)
  if not veh then
    status = "No vehicle."
    return
  end
  local command, reason, node = build(veh, destination)
  if not command then
    status = reason
    return
  end
  local vehicleId = veh:getId()
  if active and active.vehicleId ~= vehicleId then disableVehicle(getObjectByID(active.vehicleId)) end
  if active and active.kind == "earth" and kind ~= "earth" then earth.setAutodrive(false) end
  if kind == "earth" then earth.overridePaths(earthPathSuffix) end
  veh:queueLuaCommand(command .. watchCommand(kind))
  active = {label = label, vehicleId = vehicleId, build = build, kind = kind, destination = node}
  last = {label = label, build = build, kind = kind, destination = node}
  status, fleeing, copNearDistance, clearTime, sentSpeed, stuckTime, recovery = "", nil, nil, 0, nil, 0, nil
  drivenSinceEngage, hazardCommand, hazardId, hazardClearTime = 0, nil, nil, 0
  resetProgress()
  useChaseCamera()
end

-- Forgets the active autopilot after the vehicle or BeamNG.Earth ended it.
local function release(newStatus)
  if active and active.kind == "earth" then earth.setAutodrive(false) end
  active, fleeing, copNearDistance, sentSpeed, recovery, status = nil, nil, nil, nil, nil, newStatus
end

local function stopWatching(vehicleId)
  local veh = getObjectByID(vehicleId)
  if veh then veh:queueLuaCommand("if beamnglfun_car then beamnglfun_car.watchTakeover(false) end") end
end

function autopilot.stop()
  if not active then return end
  local veh = getObjectByID(active.vehicleId)
  release("")
  disableVehicle(veh)
end

function autopilot.toggle()
  if active then
    autopilot.stop()
  elseif last then
    autopilot.engage(last.label, last.build, last.kind, last.destination)
  end
end

-- Called from vehicle Lua when the driver took control back (reason "driver") or the AI stopped by
-- itself (reason "ai": arrived, no route, or no road close enough).
function autopilot.onReleased(vehicleId, reason)
  if active and active.vehicleId == vehicleId then
    release(reason == "driver" and "You took control." or "The AI stopped: arrived, no route, or no road nearby.")
  end
end

-- BeamNG.Earth's arrival event: its autodrive brakes at the destination and turns off.
function autopilot.onEarthArrived()
  if active and active.kind == "earth" then
    stopWatching(active.vehicleId)
    release("Arrived.")
  end
end

-- Starts BeamNG.Earth's autodrive to its current GPS destination with the Drive page settings.
function autopilot.buildEarthDrive()
  local api = earth.api()
  if not api then return nil, "Load the BeamNG.Earth level first." end
  if not earth.hasAutodrive() then return nil, "This BeamNG.Earth version has no autodrive the menu can use." end
  if not api.gps() then return nil, "No GPS destination. Type coordinates or set one on the map (M)." end
  earth.setAutodrive(true)
  return autopilot.settingsCommand(false)
end

-- An autodrive started from BeamNG.Earth's own map becomes the menu's autopilot.
local function adoptEarthAutodrive()
  local veh = getPlayerVehicle(0)
  if not veh or not earth.overridePaths(earthPathSuffix) then return end
  veh:queueLuaCommand(autopilot.settingsCommand(false) .. watchCommand("earth"))
  active = {label = "GPS autodrive", vehicleId = veh:getId(), build = autopilot.buildEarthDrive, kind = "earth"}
  last = {label = active.label, build = active.build, kind = "earth"}
  status, fleeing, copNearDistance, clearTime, sentSpeed, stuckTime, recovery = "", nil, nil, 0, nil, 0, nil
  resetProgress()
end

function autopilot.getTrafficData()
  return gameplay_traffic and gameplay_traffic.getTrafficData()
end

function autopilot.isPoliceVehicle(veh, trafficData)
  local trafficEntry = trafficData and trafficData[veh:getId()]
  if trafficEntry then return trafficEntry.roleName == "police" end
  -- Police cars spawned by hand are not traffic, so their config file name is the only hint.
  return (veh.partConfig or ""):lower():find("police", 1, true) ~= nil
end

-- The player's pursuit level from the traffic system: -1 busted, 0 none, 1 and up a pursuit
-- (gameplay/police.lua setPursuitMode).
local function pursuitMode(trafficData, vehicleId)
  local entry = trafficData and trafficData[vehicleId]
  return entry and entry.pursuit and entry.pursuit.mode or 0
end

-- Returns the nearest police vehicle other than the player and its distance from origin, or nil.
local function findNearestCop(origin, trafficData)
  local playerId = be:getPlayerVehicleID(0)
  local nearest, nearestDistance
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId and autopilot.isPoliceVehicle(veh, trafficData) then
      local distance = vec3(veh:getPosition()):distance(origin)
      if not nearestDistance or distance < nearestDistance then nearest, nearestDistance = veh, distance end
    end
  end
  return nearest, nearestDistance
end

-- With a destination (a BeamNG.Earth route or a drive-to node) the AI keeps driving it with
-- RUN_COMMAND; BeamNG.Earth's next path parts get the same suffix. Without one, flee mode plans roads
-- away from the police car (ai.lua fleePlan), with car avoidance on and lane keeping off.
local function startFleeing(veh, cop, distance)
  local isRunning = active.kind == "earth" or active.destination ~= nil
  fleeing, clearTime = {id = cop:getId(), distance = distance, isRunning = isRunning}, 0
  if isRunning then
    veh:queueLuaCommand(RUN_COMMAND)
    return
  end
  veh:queueLuaCommand(string.format(
    "ai.setMode('flee') ai.setTargetObjectID(%d) ai.setAvoidCars('on') ai.driveInLane('off') ai.setSpeedMode('off')"
      .. " ai.setParameters({awarenessForceCoef = %f})", cop:getId(), AWARENESS.police))
end

-- Restarts the active autopilot after a recovery. The distance driven carries over, because only a
-- teleport (which resets it) puts history the rewind must not replay behind the car.
local function resume()
  local driven = drivenSinceEngage
  autopilot.engage(active.label, active.build, active.kind, active.destination)
  drivenSinceEngage = driven
end

-- Sends the speed rule for a police car coming into or leaving nearDistance.
local function setCopNear(veh, distance)
  local wasNear = copNearDistance ~= nil
  copNearDistance = distance
  if (distance ~= nil) == wasNear then return end
  sentSpeed = nil
  if distance then
    veh:queueLuaCommand(NEAR_POLICE_COMMAND)
  elseif active.kind ~= "traffic" then
    veh:queueLuaCommand(autopilot.settingsCommand(false))
  end
end

-- Applies COP_AVOIDANCE. Returns true while fleeing or after the police arrested the car.
local function updateCopAvoidance(veh, elapsed)
  local trafficData = autopilot.getTrafficData()
  local pursuit = pursuitMode(trafficData, active.vehicleId)
  if pursuit < 0 then
    autopilot.stop()
    status = "Busted: the police stopped the car."
    return true
  end
  local cop, distance = findNearestCop(vec3(veh:getPosition()), trafficData)
  if not fleeing then
    if pursuit > 0 and cop then startFleeing(veh, cop, distance) return true end
    setCopNear(veh, cop and distance <= COP_AVOIDANCE.nearDistance and distance or nil)
    return false
  end
  if pursuit > 0 or (cop and distance <= COP_AVOIDANCE.clearDistance) then
    clearTime = 0
    if not cop then return true end
    if not fleeing.isRunning and cop:getId() ~= fleeing.id and distance <= COP_AVOIDANCE.nearDistance then
      veh:queueLuaCommand(string.format("ai.setTargetObjectID(%d)", cop:getId()))
    end
    fleeing.id, fleeing.distance = cop:getId(), distance
    return true
  end
  clearTime = clearTime + elapsed
  if clearTime < COP_AVOIDANCE.clearSeconds then return true end
  resume()
  return false
end

-- Returns the speed limit (m/s) of the road nearest pos from the game's road graph (map.lua sets
-- edge.speedLimit on every edge), or nil off the roads.
function autopilot.postedLimit(pos)
  local node1, node2 = map.findClosestRoad(pos)
  if not node1 then return nil end
  local nodes = map.getMap().nodes
  local a, b = nodes[node1], nodes[node2]
  local edge = (a and a.links and a.links[node2]) or (b and b.links and b.links[node1])
  local limit = edge and edge.speedLimit
  if limit and limit < math.huge then return limit end
  return nil
end

local function updateSpeed(veh)
  if active.kind == "traffic" or copNearDistance or hazardCommand or not usesSpeedController() then return end
  local limit = autopilot.postedLimit(vec3(veh:getPosition()))
  if not limit then return end
  local s = autopilot.settings
  local target = limit * s.limitPercent / 100
  if s.speedLimitKmh >= 1 then target = math.min(target, s.speedLimitKmh / MS_TO_KMH) end
  if sentSpeed and math.abs(target - sentSpeed) < SPEED_RESEND_DELTA then return end
  sentSpeed = target
  veh:queueLuaCommand(limitCommand(target))
end

-- Sends changed Drive page settings to the AI that is driving now.
function autopilot.applySettings()
  if not active then return end
  if fleeing then
    if not autopilot.settings.avoidCops then resume() end
    return
  end
  local veh = getObjectByID(active.vehicleId)
  if not veh then return end
  sentSpeed = nil
  if not autopilot.settings.avoidCops then copNearDistance = nil end
  veh:queueLuaCommand(autopilot.settingsCommand(active.kind == "traffic")
    .. (copNearDistance and (" " .. NEAR_POLICE_COMMAND) or ""))
end

-- Hands the car to the script AI along plan.path. BeamNG.Earth's autodrive is paused first, or its
-- next path would take the AI back. then: "detour" plans a detour when the reverse ends.
local function startDetour(veh, plan, newStatus, thenAction, doneStatus)
  if active.kind == "earth" then earth.setAutodrive(false) end
  veh:queueLuaCommand(detour.command(plan.path))
  recovery = {phase = "detour", timer = plan.duration + CHASED.slack, thenAction = thenAction,
    doneStatus = doneStatus or "Got around the block."}
  if plan.side then lastDetour = {side = plan.side, age = 0} end
  status = newStatus
end

-- Drives around a block, or backs up first when it is too close. Returns true when a maneuver started.
local function tryDetour(veh)
  local avoidSide = lastDetour and lastDetour.age < CHASED.retryWindow and lastDetour.side or nil
  local plan = detour.around(veh, avoidSide)
  if not plan then return false end
  if plan.reverse then
    startDetour(veh, detour.back(veh), "Blocked in a chase, backing up to get around.", "detour")
  else
    startDetour(veh, plan, "Blocked in a chase, driving around the block.")
  end
  return true
end

-- Ends a finished recovery. Returns true while one still runs.
local function updateRecovery(veh, elapsedSim)
  recovery.timer = recovery.timer - elapsedSim
  if recovery.timer > 0 then return true end
  if recovery.phase == "rewind" then
    veh:queueLuaCommand("recovery.stopRecovering()")
    recovery = {phase = "settle", timer = STUCK.resumeDelay}
    return true
  end
  local doneStatus, thenAction = recovery.doneStatus, recovery.thenAction
  recovery = nil
  if thenAction == "detour" and tryDetour(veh) then return true end
  fleeing, copNearDistance = nil, nil
  resume()
  status = doneStatus or "Freed a stuck car."
  return true
end

-- Records the car's position. Returns true when it moved less than PROGRESS.minDistance m over the
-- last window s.
local function isWithoutProgress(pos, window)
  progressSamples[#progressSamples + 1] = {pos = pos, time = driveTime}
  while #progressSamples > 1 and driveTime - progressSamples[2].time >= window do table.remove(progressSamples, 1) end
  local oldest = progressSamples[1]
  return driveTime - oldest.time >= window and oldest.pos:distance(pos) < PROGRESS.minDistance
end

-- Drives the car out with the script AI, never teleporting: back to the road when it is off it, around
-- vehicles across its lane, else a reverse that swings to the next side.
local function escape(veh, beyond)
  if escapes.age > PROGRESS.escapeWindow then escapes.count = 0 end
  local side = PROGRESS.escapeSides[escapes.count % #PROGRESS.escapeSides + 1]
  escapes.count, escapes.age = escapes.count + 1, 0
  local toRoad = beyond and beyond > PROGRESS.offRoadDistance and detour.toRoad(veh, side ~= 0 and side or 1)
  if toRoad then
    startDetour(veh, toRoad, "Off the road, driving back to it.", nil, "Back on the road.")
  elseif not tryDetour(veh) then
    startDetour(veh, detour.back(veh, side), fleeing and "Stuck in a chase, backing up." or "Stuck, backing up.",
      nil, "Freed a stuck car.")
  end
end

-- During a pursuit: a detour around vehicles across the lane, or an escape when stuck or without
-- progress. Returns true when a maneuver started.
local function updateChasedStuck(veh, speed, elapsedSim, isSettled, isStalled, beyond)
  slowTime = speed < CHASED.slowSpeed and slowTime + elapsedSim or 0
  stuckTime = speed < STUCK.speed and stuckTime + elapsedSim or 0
  if slowTime >= CHASED.slowSeconds and tryDetour(veh) then
    slowTime, stuckTime = 0, 0
    return true
  end
  if (stuckTime < CHASED.stuckSeconds or not isSettled) and not isStalled then return false end
  slowTime, stuckTime = 0, 0
  escape(veh, beyond)
  return true
end

-- Frees a car that has not moved for STUCK.seconds and restarts the AI after. Returns true while a
-- recovery runs. The takeover watch is stopped first so the paused AI does not count as the AI giving up.
local function updateStuck(veh, elapsedSim)
  sinceRewind = sinceRewind + elapsedSim
  escapes.age = escapes.age + elapsedSim
  if lastDetour then lastDetour.age = lastDetour.age + elapsedSim end
  if recovery then return updateRecovery(veh, elapsedSim) end
  if active.kind == "traffic" or elapsedSim <= 0 then return false end
  local vx, vy, vz = veh:getVelocityXYZ()
  local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
  drivenSinceEngage = drivenSinceEngage + speed * elapsedSim
  driveTime = driveTime + elapsedSim
  local isSettled = driveTime >= PROGRESS.grace
  -- Moving faster than CHASED.slowSpeed right now is progress the next samples will show.
  local isStalled = isSettled
    and isWithoutProgress(vec3(veh:getPosition()), fleeing and PROGRESS.chasedWindow or PROGRESS.window)
    and speed < CHASED.slowSpeed
  local beyond = detour.offRoad(veh)
  offRoadTime = isSettled and beyond and beyond > PROGRESS.offRoadDistance and offRoadTime + elapsedSim or 0
  local isStuckOffRoad = offRoadTime >= PROGRESS.offRoadSeconds
  if fleeing then
    return updateChasedStuck(veh, speed, elapsedSim, isSettled, isStalled or isStuckOffRoad, beyond)
  end
  slowTime = 0
  stuckTime = speed < STUCK.speed and stuckTime + elapsedSim or 0
  if not isStuckOffRoad and stuckTime < STUCK.seconds and not isStalled then return false end
  stuckTime = 0
  if (isStuckOffRoad or drivenSinceEngage >= STUCK.minDriven)
    and (escapes.age > PROGRESS.escapeWindow or escapes.count < PROGRESS.escapes) then
    escape(veh, beyond)
    return true
  end
  if active.kind == "earth" then earth.setAutodrive(false) end
  disableVehicle(veh)
  if drivenSinceEngage < STUCK.minDriven then
    recovery = {phase = "settle", timer = STUCK.resumeDelay}
    status = "Stuck at the start, restarting the AI."
  elseif sinceRewind > STUCK.retryWindow then
    -- vehicle/recovery.lua startRecovering: the animated rewind the recover key does.
    veh:queueLuaCommand("recovery.startRecovering()")
    recovery, sinceRewind = {phase = "rewind", timer = STUCK.rewindSeconds}, 0
    status = "Stuck, rewinding."
  else
    -- spawn.lua teleportToLastRoad: the last recorded point on a road, facing the driving direction, repaired.
    spawn.teleportToLastRoad(veh, {resetVehicle = true})
    recovery, drivenSinceEngage = {phase = "settle", timer = STUCK.resumeDelay}, 0
    status = "Still stuck, moving the car to the last road."
  end
  return true
end

-- Applies HAZARD: slows the AI once per predicted conflict and restores the driving style after.
local function updateHazard(veh, elapsed)
  -- The pursuit level, not fleeing, decides: fleeing starts at the next 0.5 s check.
  local trafficData = autopilot.getTrafficData()
  local isChased = pursuitMode(trafficData, veh:getId()) > 0
  local isIgnored = isChased and function(_, other) return autopilot.isPoliceVehicle(other, trafficData) end or nil
  local threat = autopilot.settings.anticipate and hazard.find(veh, HAZARD.horizon, isIgnored)
  if threat then
    hazardClearTime = 0
    if threat.id == hazardId then return end
    local vx, vy, vz = veh:getVelocityXYZ()
    local minShare, maxShare = HAZARD.minShare, HAZARD.maxShare
    if isChased then minShare, maxShare = HAZARD.chasedShares[1], HAZARD.chasedShares[2] end
    local share = math.max(minShare, math.min(maxShare, threat.ttc / HAZARD.horizon))
    local target = math.max(HAZARD.minSpeed, math.sqrt(vx * vx + vy * vy + vz * vz) * share)
    hazardId = threat.id
    hazardCommand = string.format("ai.setSpeedMode('limit') ai.setSpeed(%f) ai.setParameters({awarenessForceCoef = %f})",
      target, HAZARD.awareness)
    veh:queueLuaCommand(hazardCommand)
    return
  end
  if not hazardCommand then return end
  hazardClearTime = hazardClearTime + elapsed
  if hazardClearTime < HAZARD.clearSeconds then return end
  hazardCommand, hazardId, sentSpeed = nil, nil, nil
  veh:queueLuaCommand(drivingCommand())
end

-- Runs the periodic checks; cheap on frames between them. dtSim is 0 while the game is paused.
function autopilot.update(dtReal, dtSim)
  checkTimer = checkTimer + dtReal
  simTime = simTime + (dtSim or dtReal)
  hazardTimer = hazardTimer + dtReal
  if active and not recovery and hazardTimer >= HAZARD.interval then
    local veh = getObjectByID(active.vehicleId)
    if veh then updateHazard(veh, hazardTimer) end
    hazardTimer = 0
  end
  if checkTimer < CHECK_INTERVAL then return end
  local elapsed, elapsedSim = checkTimer, simTime
  checkTimer, simTime = 0, 0
  if not active then
    if autopilot.settings.takeOverEarth and earth.isAutodriving() then adoptEarthAutodrive() end
    return
  end
  local veh = getObjectByID(active.vehicleId)
  if not veh then
    release("The vehicle is gone.")
    return
  end
  if updateStuck(veh, elapsedSim) then return end
  if active.kind == "earth" and not earth.isAutodriving() then
    stopWatching(active.vehicleId)
    release("BeamNG.Earth ended the autodrive: car damaged, GPS cleared, or level left.")
    return
  end
  if autopilot.settings.avoidCops and updateCopAvoidance(veh, elapsed) then return end
  if not fleeing then updateSpeed(veh) end
end

-- What the status rows show: the mode label or nil when off, the distance to the nearest police car
-- during a pursuit or nil, the last status message ("" when there is none), the distance to a police car
-- the AI slows down for or nil, and whether the chased AI keeps driving to its destination.
function autopilot.state()
  return active and active.label, fleeing and fleeing.distance, status, copNearDistance, fleeing and fleeing.isRunning
end

function autopilot.canResume() return active == nil and last ~= nil end

-- Stops the autopilot and hands BeamNG.Earth its own path command back, for unloading the menu.
function autopilot.shutdown()
  autopilot.stop()
  earth.restorePaths()
end

return autopilot
