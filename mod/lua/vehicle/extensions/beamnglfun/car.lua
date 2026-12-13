-- Vehicle-side half of beam.ng(l) fun: invincibility, power and grip scaling, ghost mode,
-- infinite fuel, flight, trick scoring, and handing control back from the AI autopilot.
-- The game engine side (beamnglfun_menu) drives it through setState() and watchTakeover().

local M = {}

local min, max, abs, floor, pi = math.min, math.max, math.abs, math.floor, math.pi

local FLY_VELOCITY_RESPONSE = 2.5 -- 1/s, how fast the velocity converges to the stick target
local FLY_MAX_ACCEL = 40          -- m/s^2, caps the steering force so collisions still matter
local FLY_CLIMB_RATIO = 0.5       -- climb speed as a fraction of the fly speed
local LEVEL_STIFFNESS = 30        -- 1/s^2, pulls roll and pitch back to level
local LEVEL_DAMPING = 10          -- 1/s, damps roll and pitch oscillation
local YAW_RATE_MAX = 1.6          -- rad/s at full steering
local YAW_RESPONSE = 6            -- 1/s
local MIN_HEADING_LENGTH = 0.1    -- below this the nose points almost straight up or down
local FIRE_CHECK_INTERVAL = 0.5   -- s between checks for burning nodes while invincible
local TAKEOVER_THRESHOLD = 0.15   -- brake pedal change that hands control back from the AI
local TAKEOVER_INPUT = "brake"    -- only the brake ends the autopilot, so a steering or throttle nudge does not
local DRIVER_INPUTS = {"throttle", "brake", "steering", "parkingbrake"}

local TRICK_MIN_AIR_TIME = 0.4    -- s, shorter hops are bumps, not tricks
local TRICK_LANDED_UP_MIN = 0.6   -- up vector z on touchdown; below this the landing is a bail
local TRICK_REPORT_INTERVAL = 0.1 -- s between live updates sent to the menu while airborne
local TRICK_TURN_TOLERANCE = 0.2  -- fraction of a turn still counted, since an upright landing ends a bit short
local AIR_POINTS_PER_SECOND = 100
local SPIN_POINTS = 100           -- per 180 degrees around the up axis
local FLIP_POINTS = 500           -- per full turn around the right axis
local ROLL_POINTS = 400           -- per full turn around the forward axis

local state = {invincible = false, power = 1, grip = 1, ghost = false, infiniteFuel = false, fly = false, flySpeed = 30, tricks = false}
local isReapplyPending = false
local liftUp, liftDown = 0, 0

local worldUp = vec3(0, 0, 1)
local prevFwd, prevUp, prevRight = vec3(), vec3(), vec3()
local hasPrevBasis = false
local linearAccel, angularAccel = vec3(), vec3()

local originalDeflateTire
local originalBreakers = {}       -- device -> {lockUp, onBreak} replaced while invincible
local fireCheckTimer = 0
local takeoverBaseline            -- driver brake value when the autopilot engaged, nil when not watching
local isAiStopIgnored = false     -- the game engine side drives the AI and may leave it idle between route plans
local trick                       -- current jump: airTime, roll, pitch, and yaw (rad), nil while grounded
local trickFwd, trickUp, trickRight = vec3(), vec3(), vec3()
local hookRoam                    -- hookRoam(isHooked), defined with the Roam path code below

local function nop() end

-- Engines and gearboxes break through device:lockUp() and device:onBreak() (overrev, hydrolock,
-- oil starvation, impacts), and tires pop through beamstate.deflateTire() (spike strips, heat).
-- Beam strength alone does not cover those, so they are disabled while invincible.
local function applyDamageGuards(isEnabled)
  if isEnabled then
    if not originalDeflateTire then
      originalDeflateTire = beamstate.deflateTire
      beamstate.deflateTire = nop
    end
    for _, device in pairs(powertrain.getDevices()) do
      if not originalBreakers[device] and (device.lockUp or device.onBreak) then
        originalBreakers[device] = {device.lockUp, device.onBreak}
        if device.lockUp then device.lockUp = nop end
        if device.onBreak then device.onBreak = nop end
      end
    end
  else
    if originalDeflateTire then
      beamstate.deflateTire = originalDeflateTire
      originalDeflateTire = nil
    end
    for device, saved in pairs(originalBreakers) do
      device.lockUp, device.onBreak = saved[1], saved[2]
    end
    table.clear(originalBreakers)
  end
end

local function stopPuncturesAndFire(dt)
  for _, wheel in pairs(wheels.wheels) do
    wheel.isPunctured = false
  end
  fireCheckTimer = fireCheckTimer - dt
  if fireCheckTimer > 0 then return end
  fireCheckTimer = FIRE_CHECK_INTERVAL
  for _, node in pairs(fire.hotNodes) do
    if (node.intensity or 0) > 0 then
      fire.extinguishVehicle()
      return
    end
  end
end

local function applyInvincible(isEnabled)
  applyDamageGuards(isEnabled)
  for _, beam in pairs(v.data.beams) do
    if isEnabled then
      obj:setBeamStrength(beam.cid, math.huge)
      obj:setBeamDeform(beam.cid, math.huge)
    else
      obj:setBeamStrength(beam.cid, beam.beamStrength)
      obj:setBeamDeform(beam.cid, beam.beamDeform)
    end
  end
end

local function applyPower(scale)
  for _, engine in ipairs(powertrain.getDevicesByCategory("engine")) do
    -- A torque state of 0 means the engine is broken or disabled; scaling must not revive it.
    if engine.outputTorqueState > 0 then
      engine.outputTorqueState = scale
    end
  end
end

local function setNodeGrip(cid, scale)
  local node = v.data.nodes[cid]
  local friction = type(node.frictionCoef) == "number" and node.frictionCoef or 1
  local sliding = type(node.slidingFrictionCoef) == "number" and node.slidingFrictionCoef or friction
  obj:setNodeFrictionSlidingCoefs(cid, friction * scale, sliding * scale)
end

local function applyGrip(scale)
  for _, wheel in pairs(wheels.wheelRotators) do
    for _, cid in pairs(wheel.nodes or {}) do setNodeGrip(cid, scale) end
    for _, cid in pairs(wheel.treadNodes or {}) do setNodeGrip(cid, scale) end
  end
end

-- Tops up every energy storage (fuel, battery, nitrous, air) that reports a capacity.
local function refillStorages()
  for _, storage in pairs(energyStorage.getStorages()) do
    local capacity = storage.energyCapacity
    if type(capacity) == "number" and storage.storedEnergy < capacity then
      storage.storedEnergy = capacity
    end
  end
end

-- Returns the world-space rotation vector (axis times angle) between two body bases.
-- For a unit axis a rotated by r: cross(a0, a1) = r - a(a.r), and summing over three
-- orthogonal axes gives 2r. This avoids depending on the sign convention of the roll/pitch/yaw API.
local function rotationBetween(fwd0, up0, right0, fwd, up, right)
  return (fwd0:cross(fwd) + up0:cross(up) + right0:cross(right)) / 2
end

local function estimateAngularVelocity(fwd, up, right, dt)
  local w = rotationBetween(prevFwd, prevUp, prevRight, fwd, up, right) / dt
  prevFwd:set(fwd)
  prevUp:set(up)
  prevRight:set(right)
  return w
end

local function countTurns(angle, turn)
  return floor(abs(angle) / turn + TRICK_TURN_TOLERANCE)
end

-- Names and scores a jump. Angles are accumulated rotations in rad around the body's forward (roll),
-- right (pitch, positive lifts the nose), and up (yaw) axes.
-- Returns the trick name and its points; each distinct rotation trick adds 1 to the multiplier.
local function describeTrick(airTime, roll, pitch, yaw)
  local spins = countTurns(yaw, pi)
  local flips = countTurns(pitch, 2 * pi)
  local rolls = countTurns(roll, 2 * pi)
  local parts = {string.format("Air %.1f s", airTime)}
  local multiplier = 1
  if spins > 0 then
    parts[#parts + 1] = (spins * 180) .. " Spin"
    multiplier = multiplier + 1
  end
  if flips > 0 then
    parts[#parts + 1] = (pitch > 0 and "Backflip" or "Frontflip") .. (flips > 1 and (" x" .. flips) or "")
    multiplier = multiplier + 1
  end
  if rolls > 0 then
    parts[#parts + 1] = "Barrel Roll" .. (rolls > 1 and (" x" .. rolls) or "")
    multiplier = multiplier + 1
  end
  local base = floor(airTime * AIR_POINTS_PER_SECOND) + spins * SPIN_POINTS + flips * FLIP_POINTS + rolls * ROLL_POINTS
  local name = table.concat(parts, " + ")
  if multiplier > 1 then name = name .. " x" .. multiplier end
  return name, base * multiplier
end

-- Wheel contact material -1 on both sides means the wheel touches nothing, the same test as
-- the game's airtime statistic (extensions/gameplayStatisticModules/watchAirtime.lua).
local function isAirborne()
  if (wheels.wheelCount or 0) == 0 then return false end
  for i = 0, wheels.wheelCount - 1 do
    local wheel = wheels.wheels[i]
    if wheel and (wheel.contactMaterialID1 ~= -1 or wheel.contactMaterialID2 ~= -1) then return false end
  end
  return true
end

local function reportTrick(name, points, isFinal, isLanded)
  obj:queueGameEngineLua(string.format("if beamnglfun_menu then beamnglfun_menu.onTrick(%q, %d, %s, %s) end",
    name, points, tostring(isFinal), tostring(isLanded)))
end

local function updateTricks(dt)
  local fwd = obj:getDirectionVector():normalized()
  local up = obj:getDirectionVectorUp():normalized()
  local right = fwd:cross(up)
  if isAirborne() then
    if not trick then
      trick = {airTime = 0, roll = 0, pitch = 0, yaw = 0, reportTimer = 0}
    else
      local rotation = rotationBetween(trickFwd, trickUp, trickRight, fwd, up, right)
      trick.roll = trick.roll + rotation:dot(fwd)
      trick.pitch = trick.pitch + rotation:dot(right)
      trick.yaw = trick.yaw + rotation:dot(up)
      trick.airTime = trick.airTime + dt
      trick.reportTimer = trick.reportTimer - dt
      if trick.airTime >= TRICK_MIN_AIR_TIME and trick.reportTimer <= 0 then
        trick.reportTimer = TRICK_REPORT_INTERVAL
        local name, points = describeTrick(trick.airTime, trick.roll, trick.pitch, trick.yaw)
        reportTrick(name, points, false, false)
      end
    end
    trickFwd:set(fwd)
    trickUp:set(up)
    trickRight:set(right)
  elseif trick then
    if trick.airTime >= TRICK_MIN_AIR_TIME then
      local name, points = describeTrick(trick.airTime, trick.roll, trick.pitch, trick.yaw)
      reportTrick(name, points, true, up.z >= TRICK_LANDED_UP_MIN)
    end
    trick = nil
  end
end

local function updateFlight(dt)
  local fwd = obj:getDirectionVector():normalized()
  local up = obj:getDirectionVectorUp():normalized()
  local right = fwd:cross(up)
  if not hasPrevBasis then
    prevFwd:set(fwd)
    prevUp:set(up)
    prevRight:set(right)
    hasPrevBasis = true
    return
  end
  local angularVelocity = estimateAngularVelocity(fwd, up, right, dt)

  local values = electrics.values
  local drive = (values.throttle_input or 0) - (values.brake_input or 0)
  local climb = liftUp - liftDown
  local steer = values.steering_input or 0

  local heading = fwd:z0()
  local headingLength = heading:length()
  if headingLength > MIN_HEADING_LENGTH then
    heading = heading / headingLength
  else
    heading:set(0, 0, 0)
  end

  local speed = state.flySpeed
  local targetVelocity = heading * (drive * speed) + worldUp * (climb * speed * FLY_CLIMB_RATIO)
  linearAccel:set((targetVelocity - obj:getVelocity()) * FLY_VELOCITY_RESPONSE)
  local accelLength = linearAccel:length()
  if accelLength > FLY_MAX_ACCEL then
    linearAccel:setScaled(FLY_MAX_ACCEL / accelLength)
  end
  linearAccel.z = linearAccel.z - obj:getGravity()

  local levelAxis = up:cross(worldUp)
  local targetYawRate = -steer * YAW_RATE_MAX
  angularAccel:set(
    levelAxis.x * LEVEL_STIFFNESS - angularVelocity.x * LEVEL_DAMPING,
    levelAxis.y * LEVEL_STIFFNESS - angularVelocity.y * LEVEL_DAMPING,
    (targetYawRate - angularVelocity.z) * YAW_RESPONSE)

  thrusters.applyAccel(linearAccel, dt, nil, angularAccel)
end

local function applyAll()
  if state.invincible then applyInvincible(true) end
  if state.power ~= 1 then applyPower(state.power) end
  if state.grip ~= 1 then applyGrip(state.grip) end
  if state.ghost then obj:setGhostEnabled(true) end
end

-- Applies only the fields that differ from the current state.
-- newState: table with invincible, ghost, infiniteFuel, and fly (booleans), power and grip (scale factors),
-- and flySpeed (m/s).
local function setState(newState)
  if newState.invincible ~= state.invincible then applyInvincible(newState.invincible) end
  if newState.power ~= state.power then applyPower(newState.power) end
  if newState.grip ~= state.grip then applyGrip(newState.grip) end
  if newState.ghost ~= state.ghost then obj:setGhostEnabled(newState.ghost) end
  if newState.fly ~= state.fly then hasPrevBasis = false end
  if not newState.tricks or newState.fly then trick = nil end
  state = newState
end

-- Called by the beamnglfun_flyUp and beamnglfun_flyDown input actions.
-- direction: 1 for up, -1 for down. value: key or axis value from 0 to 1.
local function setLift(direction, value)
  if direction > 0 then liftUp = value else liftDown = value end
end

-- ai.lua switches the gearbox to arcade whenever the AI starts and back to the saved mode when it stops
-- (ai.lua saveGearboxMode and restoreSavedGearboxMode), and vehicleController's setGearboxBehavior
-- posts a "shifter mode changed" message on every call. BeamNG.Earth's autodrive stops and starts the
-- AI between route parts, so the message would repeat all drive long. While the autopilot drives, a
-- call for the mode already set is skipped and the rest change the mode without the message.
local SHIFTER_MESSAGE_CATEGORY = "vehicle.shiftermode"
local originalSetGearboxMode
local function setGearboxModeSilently(behavior)
  local postMessage = guihooks.messageForSeatedPlayers
  guihooks.messageForSeatedPlayers = function(message)
    if type(message) == "table" and message.category == SHIFTER_MESSAGE_CATEGORY then return end
    return postMessage(message)
  end
  -- The hook must be restored even when the gearbox call fails, or every later message is affected.
  local isOk, failure = pcall(originalSetGearboxMode, behavior)
  guihooks.messageForSeatedPlayers = postMessage
  if not isOk then error(failure, 0) end
end

local function guardGearboxMessages(isGuarded)
  local main = controller and controller.mainController
  if not main then return end
  if isGuarded and not originalSetGearboxMode and type(main.setGearboxMode) == "function" then
    originalSetGearboxMode = main.setGearboxMode
    main.setGearboxMode = function(behavior)
      if behavior == main.gearboxBehavior then return end
      setGearboxModeSilently(behavior)
    end
  elseif not isGuarded and originalSetGearboxMode then
    main.setGearboxMode, originalSetGearboxMode = originalSetGearboxMode, nil
  end
end

-- Starts or stops watching for driver input while the AI drives this vehicle.
-- isWatching: true right after the menu engages the autopilot.
-- shouldIgnoreAiStop: true when game engine Lua feeds the AI its route (BeamNG.Earth's GPS autodrive),
-- so a disabled AI only means the next route part has not arrived yet.
local function watchTakeover(isWatching, shouldIgnoreAiStop)
  isAiStopIgnored = shouldIgnoreAiStop == true
  guardGearboxMessages(isWatching)
  hookRoam(isWatching)
  if not isWatching then
    takeoverBaseline = nil
    return
  end
  local driver = input.lastInputs["local"] or {}
  takeoverBaseline = driver[TAKEOVER_INPUT] or 0
end

local function notifyReleased(reason)
  takeoverBaseline = nil
  guardGearboxMessages(false)
  hookRoam(false)
  obj:queueGameEngineLua(string.format("if beamnglfun_menu then beamnglfun_menu.onAutopilotReleased(%d, %q) end", obj:getId(), reason))
end

-- A brake change disables the AI. The AI overwrote the input state every frame, so the driver's
-- current values are sent again to apply keys already held. The AI also turns itself off on arrival
-- or when no road is close enough (ai.lua warningAIDisabled).
local function checkTakeover()
  if ai.mode == "disabled" and not isAiStopIgnored then
    notifyReleased("ai")
    return
  end
  local driver = input.lastInputs["local"]
  -- The script AI that drives detours sends its brake without a source (scriptai.lua
  -- input.event("brake", brake, 2)), so it lands in the driver's inputs. Follow it as the baseline
  -- while it drives, and after it ends, so its last brake value is not taken for the driver.
  if ai.mode == "script" then
    takeoverBaseline = driver and driver[TAKEOVER_INPUT] or 0
    return
  end
  if not driver or abs((driver[TAKEOVER_INPUT] or 0) - takeoverBaseline) <= TAKEOVER_THRESHOLD then return end
  ai.setMode("disabled")
  for _, name in ipairs(DRIVER_INPUTS) do
    input.event(name, driver[name] or 0, FILTER_KBD, nil, nil, nil, "local")
  end
  notifyReleased("driver")
end

local function upvalueIndex(fn, name)
  local index = 1
  while true do
    local upvalueName = debug.getupvalue(fn, index)
    if not upvalueName then return nil end
    if upvalueName == name then return index end
    index = index + 1
  end
end

local function findUpvalue(fn, name)
  local index = upvalueIndex(fn, name)
  return index and select(2, debug.getupvalue(fn, index))
end

local function isFinite(number) return number == number and abs(number) ~= math.huge end

-- ai.lua learns a throttle to acceleration line (throttleAccModel, ai.lua:61) and never resets it. A
-- rewind, teleport, or grab feeds it an acceleration spike that leaves its bias at -inf and its
-- smoother at NaN, and from then on throttleBrakeController asks for zero throttle on every route.
-- A broken model is put back to its starting values (common/filters.lua lineFitting:reset).
local aiUpdateSeen, aiThrottleModel, aiThrottleSmoother
local function repairAiThrottleModel()
  local update = ai.updateGFX
  if update ~= aiUpdateSeen then
    aiUpdateSeen = update
    local throttleBrakeController = type(update) == "function" and findUpvalue(update, "throttleBrakeController")
    aiThrottleModel = throttleBrakeController and findUpvalue(throttleBrakeController, "throttleAccModel")
    aiThrottleSmoother = throttleBrakeController and findUpvalue(throttleBrakeController, "throttleAccModelSmoother")
  end
  if not (aiThrottleModel and aiThrottleSmoother) then return end
  if isFinite(aiThrottleModel.weight) and isFinite(aiThrottleModel.bias) and isFinite(aiThrottleSmoother.state) then return end
  aiThrottleModel:reset()
  aiThrottleSmoother:reset()
end

-- Roam (ai.lua random mode) plans a new random path only once less than getMinPlanLen() is left (up to
-- 550 m, ai.lua:960 and 5300), and getRandomPath stops about 300 m out (graphpath.lua:1640). The plan's
-- last node then has no next path node and gets speed 0 (ai.lua:3750), so the car brakes for a path end
-- at every handoff, and short replacements fail the targetSpeed >= ego.speed check (ai.lua:5333). Like
-- traffic mode does (ai.lua:4869-4878), the path is extended with the same random generator, so it
-- reaches past the planning horizon: once after each frame (extendRoamPath), and inside getRandomPath
-- itself while the autopilot watches, because the AI runs before the extensions (vehicle/main.lua:94, 99)
-- and plans a fresh route (start, new map, ai.lua:5181) in the same frame it asks for the path.
local ROAM_PATH_AHEAD = 850 -- m of path ahead of the car (plan plus the rest of the path)
local Graphpath, stockGetRandomPath -- graphpath's class table and its own method while the wrapper is in
-- The AI can reject a candidate every frame while keeping its active route.
local activeEnd, candidateEnd = {}, {}
local loggedFailures = {}

-- Per-frame failures are logged once, not every frame.
local function logOnce(where, failure)
  if loggedFailures[where] then return end
  loggedFailures[where] = true
  log("E", "beamnglfun_car", where .. " failed: " .. tostring(failure))
end

local function pathLength(positions, path, fromIndex)
  local length = 0
  for i = fromIndex, #path do length = length + positions[path[i - 1]]:distance(positions[path[i]]) end
  return length
end

-- Appends random parts until `ahead` (m from the car to the path end) reaches ROAM_PATH_AHEAD.
-- firstIndex: the path index the car is at. dirMult: getRandomPath's lane weight, as ai.lua:5323 passes it.
-- A path end that random parts only lead back from is not tried again until the car passes a node.
local function appendParts(mapData, path, firstIndex, ahead, dirMult, deadEnd)
  local count = #path
  if not path[2] or (mapData == deadEnd.map and path[count] == deadEnd.node and path[count - 1] == deadEnd.behind
    and path[firstIndex] == deadEnd.from) then return end
  local positions, graph = mapData.positions, mapData.graph
  ahead = ahead or pathLength(positions, path, 2)
  if ahead >= ROAM_PATH_AHEAD then return end
  local getRandomPath = stockGetRandomPath or mapData.getRandomPath
  local isAhead = {}
  for i = max(1, min(firstIndex, count - 1)), count do isAhead[path[i]] = true end
  while ahead < ROAM_PATH_AHEAD do
    count = #path
    local part = getRandomPath(mapData, path[count], path[count - 1], dirMult)
    assert(type(part) == "table" and part[1] == path[count], "invalid path continuation")
    local isDeadEnd = not part[2]
    -- Stops before a node already ahead: a dead end turns back, so ai.lua plans its own stop there.
    for i = 2, isDeadEnd and 1 or #part do
      if isAhead[part[i]] then
        isDeadEnd = true
        break
      end
      local prev, node = part[i - 1], part[i]
      assert(positions[prev] and positions[node], "missing path position")
      assert(not graph or (graph[prev] and graph[prev][node]), "missing path edge")
      ahead = ahead + positions[prev]:distance(positions[node])
      isAhead[node] = true
      path[#path + 1] = node
    end
    if isDeadEnd then
      deadEnd.map, deadEnd.node, deadEnd.behind, deadEnd.from = mapData, path[#path], path[#path - 1], path[firstIndex]
      return
    end
  end
end

local function extendPath(mapData, path, ...)
  local count = #path
  local isOk, failure = pcall(appendParts, mapData, path, ...)
  if not isOk then
    for i = #path, count + 1, -1 do path[i] = nil end
    logOnce("Roam path extension", failure)
  end
end

local function isRoamMap(mapData)
  return takeoverBaseline ~= nil and ai.mode == "random" and mapmgr ~= nil and mapData == mapmgr.mapData
end

-- Every Graphpath shares one class table (graphpath.lua:120-131), so a map that vehicle/mapmgr.lua:55
-- builds later gets the wrapper too; other maps and other AI modes get the stock result untouched. A path
-- that turns back through nodeBehind (only a dead end ahead, graphpath.lua:1647) stays stock as well.
local function roamRandomPath(mapData, nodeAhead, nodeBehind, dirMult)
  local path = stockGetRandomPath(mapData, nodeAhead, nodeBehind, dirMult)
  if type(path) == "table" and path[2] and path[2] ~= nodeBehind and isRoamMap(mapData) then
    extendPath(mapData, path, 1, nil, dirMult, candidateEnd)
  end
  return path
end

local function wrapRandomPath(isWrapped)
  if isWrapped and not stockGetRandomPath then
    local isOk, graphpath = pcall(require, "graphpath")
    Graphpath = isOk and type(graphpath) == "table" and graphpath.newGraphpath and getmetatable(graphpath.newGraphpath())
    if type(Graphpath) == "table" and type(Graphpath.getRandomPath) == "function" then
      stockGetRandomPath, Graphpath.getRandomPath = Graphpath.getRandomPath, roamRandomPath
    end
  -- shortcut: a wrapper put on top of this one keeps it in place (inert while not watching), until a reload.
  elseif not isWrapped and stockGetRandomPath and Graphpath.getRandomPath == roamRandomPath then
    Graphpath.getRandomPath, stockGetRandomPath = stockGetRandomPath, nil
  end
end

-- ai.lua trims the driven part of the path only while racing is off (ai.lua:5681), so the extended path
-- would grow all drive long, and racing changes nothing else outside manual mode (ai.lua:5371). Roam
-- holds it at nil, which ai.lua reads as off and which tells it apart from a later ai.setRacing(false).
local heldRacingOpt -- ai.lua's opt table while its racing flag is held
local function holdRacing(isHeld)
  if isHeld then
    local opt = type(ai.setRacing) == "function" and findUpvalue(ai.setRacing, "opt")
    if type(opt) == "table" and opt.racing then opt.racing, heldRacingOpt = nil, opt end
  elseif heldRacingOpt then
    if heldRacingOpt.racing == nil then heldRacingOpt.racing = true end
    heldRacingOpt = nil
  end
end

hookRoam = function(isHooked)
  wrapRandomPath(isHooked)
  if not isHooked then
    activeEnd, candidateEnd = {}, {}
    holdRacing(false)
  end
end

local roamUpdateSeen, roamRouteIndex, roamMapIndex
local function extendRoamPath()
  local update = ai.updateGFX
  if update ~= roamUpdateSeen then
    roamUpdateSeen = update
    roamRouteIndex = type(update) == "function" and upvalueIndex(update, "currentRoute")
    roamMapIndex = type(update) == "function" and upvalueIndex(update, "mapData")
  end
  if not (roamRouteIndex and roamMapIndex and mapmgr) then return end
  local _, route = debug.getupvalue(update, roamRouteIndex)
  local _, mapData = debug.getupvalue(update, roamMapIndex)
  -- A new map (BeamNG.Earth rebuilds it while driving) drops the route in ai.lua's next frame anyway.
  if not (route and route.path and route.plan and mapData and mapData == mapmgr.mapData) then return end
  local path, plan = route.path, route.plan
  local firstIndex = plan[1] and plan[1].pathidx
  local lastIndex = plan.planCount and plan[plan.planCount] and plan[plan.planCount].pathidx
  if not (firstIndex and lastIndex and path[2]) then return end
  -- The same measure as ai.lua's replan check (ai.lua:5300).
  local ahead = (plan.planLen or 0) + pathLength(mapData.positions, path, lastIndex + 1)
  if ahead < ROAM_PATH_AHEAD then extendPath(mapData, path, firstIndex, ahead, ai.driveInLaneFlag == "on" and 1e4 or 1, activeEnd) end
end

local function updateGFX(dt)
  if isReapplyPending then
    isReapplyPending = false
    applyAll()
  end
  if takeoverBaseline then
    repairAiThrottleModel()
    checkTakeover()
    if takeoverBaseline and ai.mode == "random" then
      holdRacing(true)
      local isOk, failure = pcall(extendRoamPath)
      if not isOk then logOnce("Roam path extension", failure) end
    elseif takeoverBaseline then
      holdRacing(false)
    end
  end
  if state.invincible then stopPuncturesAndFire(dt) end
  if state.infiniteFuel then refillStorages() end
  if state.fly and dt > 0 then
    updateFlight(dt)
  elseif state.tricks and dt > 0 then
    updateTricks(dt)
  end
end

-- The physics reset restores beams, friction, and engine torque after this hook runs,
-- so the modifiers are re-applied on the next frame instead.
local function onReset()
  isReapplyPending = true
  hasPrevBasis = false
  trick = nil
end

-- Gives back everything hooked while watching, so a reload starts from the stock functions.
local function onExtensionUnloaded()
  watchTakeover(false)
end

M.setState = setState
M.setLift = setLift
M.watchTakeover = watchTakeover
M.describeTrick = describeTrick
M.updateGFX = updateGFX
M.onReset = onReset
M.onExtensionUnloaded = onExtensionUnloaded

return M
