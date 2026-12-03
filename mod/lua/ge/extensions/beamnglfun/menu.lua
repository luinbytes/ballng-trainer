-- beam.ng(l) fun: an imgui mod menu with vehicle, autopilot, world, spawn, and key binding tools,
-- plus an ESP overlay and trick scoring.
-- Toggle it with the "beam.ng(l) fun: toggle menu" binding (Shift+F1 by default).

local M = {}
M.dependencies = {"ui_imgui", "core_jobsystem", "core_funstuff"}

local im = ui_imgui
local arc = require("ge/extensions/beamnglfun/arc")
local earth = require("ge/extensions/beamnglfun/earth")
local autopilot = require("ge/extensions/beamnglfun/autopilot")
local hud = require("ge/extensions/beamnglfun/hud")
local grab = require("ge/extensions/beamnglfun/grab")
local fun = require("ge/extensions/beamnglfun/fun")
local max, floor, pi, cos, sin, random = math.max, math.floor, math.pi, math.cos, math.sin, math.random

local WINDOW_TITLE = "beam.ng(l) fun"
local LIST_HEIGHT = 300
local FILTER_LENGTH = 64

local EARTH_GRAVITY = -9.81
local MOON_GRAVITY = -1.62
local GRAVITY_MIN, GRAVITY_MAX = -30, 5
local SIM_SPEED_MIN, SIM_SPEED_MAX = 0.05, 2
local POWER_MIN, POWER_MAX = 0.25, 10
local GRIP_MIN, GRIP_MAX = 0.25, 5
local FLY_SPEED_MIN, FLY_SPEED_MAX = 5, 150
local MS_TO_KMH = 3.6
local LAUNCH_ARM_SPEED = 0.5       -- m/s, below this the 0-100 timer re-arms
local LAUNCH_TARGET_SPEED = 100 / MS_TO_KMH

local TELEPORT_MIN_RADIUS = 10     -- m
local TELEPORT_SPACING = 7         -- m of ring circumference per vehicle
local FLING_SPEED = 15             -- m/s, same as core_funstuff.flingUpward
local JUMP_SPEED = 7               -- m/s added straight up, about a 2.5 m hop
local EXPLOSION_PLANET_RADIUS = 5
local EXPLOSION_PLANET_MASS = -3e13 -- negative mass repels, same scale as core_funstuff.explodeVehicle
local EXPLOSION_DEPTH = 0.8        -- m below the vehicle floor
local EXPLOSION_DURATION = 0.2     -- s of simulated time

local AGGRESSION_MIN, AGGRESSION_MAX = 0.1, 1 -- ai.lua treats 0.3 as everyday driving and 1 as the traction limit
local SPEED_LIMIT_MAX = 300        -- km/h, 0 means no limit
local LIMIT_PERCENT_MIN, LIMIT_PERCENT_MAX = 100, 300 -- % of the posted limits, up to triple
local LAPS_MAX = 20
local TARGET_LIST_HEIGHT = 90
local TRACK_POINT_SPACING = 8      -- m between recorded track points
local TRACK_LOOP_DISTANCE = 30     -- m, a recording that ends this close to its start becomes a loop
local TRACK_STAGGER_POINTS = 3     -- track points between the start positions of racing vehicles
local ROAD_SEARCH_RADIUS = 1000    -- m around a destination to look for a road node

local AVOID_COPS_LABEL = "Avoid cops (no speeding near, outrun chases)"
local COORDINATE_LENGTH = 160      -- characters, long enough for a pasted map link
local EARTH_STOPS_MAX = 10         -- BeamNG.Earth routes through at most 10 waypoints plus the destination (gps.lua MAX_VIA)

local ESP_RANGE_MIN, ESP_RANGE_MAX = 50, 3000
-- Box corners as signs along the bounding box axes, and the 12 edges as corner index pairs.
local BOX_CORNERS = {{-1, -1, -1}, {1, -1, -1}, {-1, 1, -1}, {1, 1, -1}, {-1, -1, 1}, {1, -1, 1}, {-1, 1, 1}, {1, 1, 1}}
local BOX_EDGES = {{1, 2}, {3, 4}, {5, 6}, {7, 8}, {1, 3}, {2, 4}, {5, 7}, {6, 8}, {1, 5}, {2, 6}, {3, 7}, {4, 8}}

local TRICK_MESSAGE_CATEGORY = "beamnglfun_trick"
local TRICK_MESSAGE_SECONDS = 3
local TRICK_LIVE_MESSAGE_SECONDS = 0.5
-- FMOD in the game cannot decode Opus, so the landing sound is an Ogg Vorbis file. It is not part
-- of the repository; the README says how to add one.
local TRICK_SOUND_PATH = "/art/sound/beamnglfun/thps.ogg"

-- Actions that the Keys page can rebind, in display order.
local BINDABLE_ACTIONS = {
  {action = "beamnglfun_toggleMenu", label = "Toggle menu"},
  {action = "beamnglfun_flyUp", label = "Fly up"},
  {action = "beamnglfun_flyDown", label = "Fly down"},
  {action = "beamnglfun_autopilot", label = "Autopilot stop / resume"},
  {action = "beamnglfun_esp", label = "ESP on / off"},
  {action = "beamnglfun_grab", label = "Grab vehicle (hold)"},
  {action = "beamnglfun_throw", label = "Throw vehicle"},
  {action = "beamnglfun_jump", label = "Jump"},
}

local isWindowOpen = im.BoolPtr(false)

local NEUTRAL_STATE = {invincible = false, power = 1, grip = 1, ghost = false, infiniteFuel = false, fly = false,
  flySpeed = 30, tricks = false, invisible = false}
local carState = deepcopy(NEUTRAL_STATE)
carState.tricks = true
local carFlags = {
  invincible = im.BoolPtr(false),
  invisible = im.BoolPtr(false),
  tricks = im.BoolPtr(true),
  ghost = im.BoolPtr(false),
  infiniteFuel = im.BoolPtr(false),
  fly = im.BoolPtr(false),
}
local flySpeedValue = im.FloatPtr(NEUTRAL_STATE.flySpeed)
local powerValue = im.FloatPtr(1)
local gripValue = im.FloatPtr(1)
local gravityValue = im.FloatPtr(EARTH_GRAVITY)
local simSpeedValue = im.FloatPtr(1)
local timeOfDayValue = im.FloatPtr(12)

-- Pointers for the autopilot.settings the Drive and GPS pages edit; syncDriveSettings copies them over.
local driveSettings = autopilot.settings
local aggressionValue = im.FloatPtr(driveSettings.aggression)
local speedLimitValue = im.FloatPtr(driveSettings.speedLimitKmh)
local limitPercentValue = im.FloatPtr(driveSettings.limitPercent)
local lapsValue = im.FloatPtr(3)
local autopilotTargetId
-- One BoolPtr per boolean drive setting, keyed like autopilot.settings.
local driveFlags = {}
for _, key in ipairs({"followPostedLimits", "driveInLane", "avoidCars", "avoidCops", "takeOverEarth", "chaseCamera", "overtake", "anticipate"}) do
  driveFlags[key] = im.BoolPtr(driveSettings[key])
end

local coordinateText = im.ArrayChar(COORDINATE_LENGTH, "")
local earthStops = {}      -- array of {lat, lon}, driven in order before the typed destination
local earthStatus = ""
local trackPoints = {}     -- array of {x, y, z}
local isRecordingTrack = false

local isEspEnabled = im.BoolPtr(false)
local espRangeValue = im.FloatPtr(500)
local isEspTracers = im.BoolPtr(false)
-- Screen overlays; hudOptions is passed to hud.draw every frame without being rebuilt.
local hudOptions = {isOffscreen = false, isSpeedLimit = false, range = 0}
local isOffscreenShown = im.BoolPtr(false)
local isSpeedLimitShown = im.BoolPtr(false)
local vehicleLabels = {}   -- vehicle id -> {config, label}
local espColors            -- created on first ESP draw, since ColorF and ColorI are engine globals

local trickScore, bestTrickPoints, lastTrickText = 0, 0, ""
local hasTrickSound

local filterText = im.ArrayChar(FILTER_LENGTH, "")
local appliedFilter
local isReplacing = im.BoolPtr(false)
local models               -- sorted array of {key, label, search}, built on first use of the spawn page
local filteredModels = {}
local selectedModelKey
local selectedConfigs = {} -- sorted array of {key, label} for selectedModelKey

local topSpeed = 0         -- m/s, since the last vehicle switch
local launchTimer          -- s since the car last left a standstill, nil when not armed
local lastZeroToHundred    -- s

local keyControls          -- array of {imguiKey, control}, built on first capture
local capturingAction      -- action name waiting for a key press, or nil
local keyStatus = ""

local function isCarStateModified()
  for key, neutral in pairs(NEUTRAL_STATE) do
    if key ~= "flySpeed" and carState[key] ~= neutral then return true end
  end
  return false
end

local function pushCarState(veh, state)
  veh:setMeshAlpha(state.invisible and 0 or 1, "")
  veh:queueLuaCommand("extensions.load('beamnglfun_car') beamnglfun_car.setState(" .. serialize(state) .. ")")
end

local function updateCarState(key, newValue)
  carState[key] = newValue
  local veh = getPlayerVehicle(0)
  if veh then pushCarState(veh, carState) end
end

local function getVehicleLabel(veh)
  local cached = vehicleLabels[veh:getId()]
  if cached and cached.config == veh.partConfig then return cached.label end
  local model = core_vehicles.getModel(veh.JBeam)
  local label = veh.JBeam
  if model.model then
    label = (model.model.Brand and (model.model.Brand .. " ") or "") .. (model.model.Name or veh.JBeam)
    local configKey = string.match(veh.partConfig, "([^/]+)%.pc$")
    local config = configKey and model.configs and model.configs[configKey]
    if config and config.Name then label = label .. " - " .. config.Name end
  end
  vehicleLabels[veh:getId()] = {config = veh.partConfig, label = label}
  return label
end

local function forEachOtherVehicle(callback)
  local playerId = be:getPlayerVehicleID(0)
  local others = {}
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId then others[#others + 1] = veh end
  end
  for i, veh in ipairs(others) do callback(veh, i, #others) end
  return #others
end

local function jumpPlayer()
  local veh = getPlayerVehicle(0)
  if veh then veh:applyClusterVelocityScaleAdd(veh:getRefNodeId(), 1, 0, 0, JUMP_SPEED) end
end

-- Stands the car on its wheels where it is, facing the way it pointed, without repairing it.
local function flipPlayerUpright()
  local veh = getPlayerVehicle(0)
  if not veh then return end
  local dir = vec3(veh:getDirectionVector())
  dir.z = 0
  if dir:length() < 1e-3 then dir = vec3(0, 1, 0) end
  spawn.safeTeleport(veh, vec3(veh:getPosition()), quatFromDir(dir:normalized(), vec3(0, 0, 1)), nil, nil, false, nil, false)
end

local function repairPlayer()
  local veh = getPlayerVehicle(0)
  if not veh then return end
  spawn.safeTeleport(veh, vec3(veh:getPosition()), quatFromDir(veh:getDirectionVector(), veh:getDirectionVectorUp()), nil, nil, false)
end

-- Places every other vehicle on a ring around the player, facing the player.
local function teleportOthersToPlayer()
  local player = getPlayerVehicle(0)
  if not player then return end
  local center = vec3(player:getPosition())
  forEachOtherVehicle(function(veh, index, count)
    local radius = max(TELEPORT_MIN_RADIUS, count * TELEPORT_SPACING / (2 * pi))
    local angle = (index - 1) / count * 2 * pi
    local offset = vec3(cos(angle), sin(angle), 0) * radius
    spawn.safeTeleport(veh, center + offset, quatFromDir(-offset:normalized(), vec3(0, 0, 1)), nil, nil, false)
  end)
end

-- Puts a short-lived repelling planet under each target, then ignites its fuel and breaks it apart.
-- The planet is set on the target vehicle only, so the player is not pushed.
local function explodeOthers()
  local targetIds = {}
  forEachOtherVehicle(function(veh)
    local halfExtents = veh:getSpawnWorldOOBB():getHalfExtents()
    local sizeFactor = max(halfExtents.x, halfExtents.y, halfExtents.z) / 3
    local point = vec3(veh:getPosition()) - vec3(veh:getDirectionVectorUp()) * (halfExtents.z + EXPLOSION_DEPTH)
    veh:queueLuaCommand(string.format(
      "obj:setPlanets({%f, %f, %f, %d, %f}) fire.explodeVehicle() beamstate.breakAllBreakgroups()",
      point.x, point.y, point.z, EXPLOSION_PLANET_RADIUS, EXPLOSION_PLANET_MASS * sizeFactor))
    targetIds[#targetIds + 1] = veh:getId()
  end)
  if #targetIds == 0 then return end
  core_jobsystem.create(function(job, dtTable)
    local remaining = EXPLOSION_DURATION
    while remaining >= 0 do
      remaining = remaining - dtTable.dtSim
      job.sleep(0)
    end
    for _, vid in ipairs(targetIds) do
      local veh = getObjectByID(vid)
      if veh then veh:queueLuaCommand("obj:setPlanets({})") end
    end
  end)
end

local function flingOthers()
  forEachOtherVehicle(function(veh)
    veh:applyClusterVelocityScaleAdd(veh:getRefNodeId(), 1, 0, 0, FLING_SPEED)
  end)
end

-- mode: an ai.lua mode such as "chase", "follow", "flee", or "disabled". The player is the target.
local function setOthersAiMode(mode)
  local command = string.format("ai.setMode(%q) ai.setTargetObjectID(%d)", mode, be:getPlayerVehicleID(0))
  forEachOtherVehicle(function(veh) veh:queueLuaCommand(command) end)
end

-- Starts a level 1 pursuit of the player by every traffic police car, or ends it as evaded
-- (gameplay/police.lua setPursuitMode and evadeVehicle). Needs traffic with police cars.
local function setPoliceChase(isChasing)
  local playerId = be:getPlayerVehicleID(0)
  if not gameplay_police or playerId < 0 then return end
  if isChasing then gameplay_police.setPursuitMode(1, playerId) else gameplay_police.evadeVehicle(playerId, true) end
end

local function syncDriveSettings()
  driveSettings.aggression = aggressionValue[0]
  driveSettings.speedLimitKmh = speedLimitValue[0]
  driveSettings.limitPercent = limitPercentValue[0]
  for key, flag in pairs(driveFlags) do driveSettings[key] = flag[0] end
end

local function applyDriveSettings()
  syncDriveSettings()
  autopilot.applySettings()
end

-- Settings can change outside the menu (console, a resumed autopilot), so the pointers follow them on open.
local function loadDriveSettings()
  aggressionValue[0], speedLimitValue[0], limitPercentValue[0] = driveSettings.aggression, driveSettings.speedLimitKmh,
    driveSettings.limitPercent
  for key, flag in pairs(driveFlags) do flag[0] = driveSettings[key] end
end

-- Returns the typed coordinates as {lat, lon}, or nil after setting earthStatus.
local function readCoordinates()
  local text = ffi.string(coordinateText)
  if text:match("^%s*$") then
    earthStatus = "Type a latitude, longitude first."
    return
  end
  local lat, lon = earth.parseCoordinates(text)
  if not lat then
    earthStatus = "Coordinates: " .. tostring(lon) .. "."
    return
  end
  return {lat = lat, lon = lon}
end

local function addEarthStop()
  if #earthStops >= EARTH_STOPS_MAX then
    earthStatus = string.format("At most %d stops.", EARTH_STOPS_MAX)
    return
  end
  local stop = readCoordinates()
  if stop then
    earthStops[#earthStops + 1] = stop
    earthStatus = ""
  end
end

-- Routes through the stops to the typed destination (or to the last stop when the field is empty),
-- then lets BeamNG.Earth's autodrive drive it under the autopilot.
local function driveEarthRoute()
  local api = earth.api()
  if not api then return end
  local route = {}
  for i, stop in ipairs(earthStops) do route[i] = stop end
  if not ffi.string(coordinateText):match("^%s*$") then
    local destination = readCoordinates()
    if not destination then return end
    route[#route + 1] = destination
  end
  if #route == 0 then
    earthStatus = "Type a latitude, longitude or add stops first."
    return
  end
  local ok, reason = api.gpsSetRoute(route)
  if not ok then
    earthStatus = "GPS: " .. tostring(reason or "route not accepted") .. "."
    return
  end
  earthStatus = ""
  autopilot.engage("GPS route", autopilot.buildEarthDrive, "earth")
end

local function teleportToCoordinates()
  local api = earth.api()
  local destination = api and readCoordinates()
  if not destination then return end
  local ok, reason = api.teleport(destination.lat, destination.lon)
  earthStatus = ok and "Teleporting. The world loads around you in a few seconds." or ("Teleport: " .. tostring(reason) .. ".")
end

-- Returns the road graph node nearest to pos, or nil.
local function findRoadNode(pos)
  local node1, node2 = map.findClosestRoad(pos, ROAD_SEARCH_RADIUS)
  if not node1 then return end
  local nodes = map.getMap().nodes
  if node2 and nodes[node1] and nodes[node2] and nodes[node2].pos:distance(pos) < nodes[node1].pos:distance(pos) then
    return node2
  end
  return node1
end

local function buildDriveTo(getPosition, missingReason)
  return function()
    local pos = getPosition()
    if not pos then return nil, missingReason end
    local node = findRoadNode(pos)
    if not node then return nil, "No road near the destination." end
    return string.format("ai.setState({mode = 'manual'}) ai.setTarget(%q) ", node) .. autopilot.settingsCommand(false), nil, node
  end
end

local function getTargetVehicle()
  return autopilotTargetId and autopilotTargetId ~= be:getPlayerVehicleID(0) and getObjectByID(autopilotTargetId)
end

local function buildTargetMode(mode)
  return function()
    local target = getTargetVehicle()
    if not target then return nil, "Pick a target vehicle first." end
    return string.format("ai.setMode(%q) ai.setTargetObjectID(%d) ", mode, target:getId()) .. autopilot.settingsCommand(false)
  end
end

local function getRouteEnd()
  local planner = core_groundMarkers and core_groundMarkers.routePlanner
  local path = planner and planner.path
  return path and path[#path] and vec3(path[#path].pos)
end

local function isTrackLoop()
  local count = #trackPoints
  return count > 2 and trackPoints[1] == trackPoints[count]
end

-- Returns the track starting at point offset + 1. A loop wraps around; an open track is cut short.
local function rotateTrack(offset)
  if offset == 0 then return trackPoints end
  local rotated = {}
  if isTrackLoop() then
    local count = #trackPoints - 1
    for i = 0, count - 1 do rotated[#rotated + 1] = trackPoints[(offset + i) % count + 1] end
    rotated[#rotated + 1] = rotated[1]
  else
    for i = offset + 1, #trackPoints do rotated[#rotated + 1] = trackPoints[i] end
  end
  return rotated
end

local function buildTrackCommand(points)
  if #points < 2 then return nil, "Record a track first." end
  local options = {
    script = points,
    noOfLaps = isTrackLoop() and floor(lapsValue[0]) or 1,
    aggression = driveSettings.aggression,
    avoidCars = driveSettings.avoidCars and "on" or "off",
  }
  -- A recorded track has no posted limits, so only the cap applies.
  if driveSettings.speedLimitKmh >= 1 then
    options.routeSpeedMode = "limit"
    options.routeSpeed = driveSettings.speedLimitKmh / MS_TO_KMH
  end
  return "ai.driveUsingPath(" .. serialize(options) .. ")"
end

-- Every other vehicle races the track, each starting a few points further along.
local function raceTrackWithOthers()
  forEachOtherVehicle(function(veh, index)
    local command = buildTrackCommand(rotateTrack(index * TRACK_STAGGER_POINTS))
    if command then veh:queueLuaCommand(command) end
  end)
end

local function setTrackRecording(isRecording)
  isRecordingTrack = isRecording
  if isRecording then
    table.clear(trackPoints)
    return
  end
  local count = #trackPoints
  if count > 2 then
    local first = trackPoints[1]
    if vec3(trackPoints[count]):distance(vec3(first)) <= TRACK_LOOP_DISTANCE then
      trackPoints[count + 1] = first
    end
  end
end

local function recordTrackPoint()
  local veh = getPlayerVehicle(0)
  if not veh then return end
  local x, y, z = veh:getPositionXYZ()
  local last = trackPoints[#trackPoints]
  if last then
    local dx, dy, dz = x - last.x, y - last.y, z - last.z
    if dx * dx + dy * dy + dz * dz < TRACK_POINT_SPACING * TRACK_POINT_SPACING then return end
  end
  trackPoints[#trackPoints + 1] = {x = x, y = y, z = z}
end

local function drawVehicleBox(oobb, color)
  local center = vec3(oobb:getCenter())
  local halfExtents = oobb:getHalfExtents()
  local axisX = vec3(oobb:getAxis(0)) * halfExtents.x
  local axisY = vec3(oobb:getAxis(1)) * halfExtents.y
  local axisZ = vec3(oobb:getAxis(2)) * halfExtents.z
  local corners = {}
  for i, signs in ipairs(BOX_CORNERS) do
    corners[i] = center + axisX * signs[1] + axisY * signs[2] + axisZ * signs[3]
  end
  for _, edge in ipairs(BOX_EDGES) do
    debugDrawer:drawLine(corners[edge[1]], corners[edge[2]], color)
  end
  return center, axisZ
end

-- Draws a box, a label, and optionally a line from the player for every other vehicle in range.
local function drawEsp()
  espColors = espColors or {
    box = ColorF(0.2, 1, 0.4, 1), target = ColorF(1, 0.8, 0.1, 1), police = ColorF(1, 0.25, 0.25, 1),
    text = ColorF(1, 1, 1, 1), textBackground = ColorI(0, 0, 0, 160),
  }
  local trafficData = autopilot.getTrafficData()
  local playerId = be:getPlayerVehicleID(0)
  local player = getPlayerVehicle(0)
  local origin = player and vec3(player:getPosition())
  local range = espRangeValue[0]
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId then
      local oobb = veh:getSpawnWorldOOBB()
      local distance = origin and vec3(oobb:getCenter()):distance(origin) or 0
      if distance <= range then
        local isPolice = autopilot.isPoliceVehicle(veh, trafficData)
        local color = vid == autopilotTargetId and espColors.target or isPolice and espColors.police or espColors.box
        local center, axisZ = drawVehicleBox(oobb, color)
        local vx, vy, vz = veh:getVelocityXYZ()
        local text = string.format("%s%s  %.0f m  %.0f km/h", isPolice and "POLICE  " or "", getVehicleLabel(veh),
          distance, math.sqrt(vx * vx + vy * vy + vz * vz) * MS_TO_KMH)
        debugDrawer:drawTextAdvanced(center + axisZ, text, espColors.text, true, false, espColors.textBackground)
        if origin and isEspTracers[0] then debugDrawer:drawLine(origin, center, color) end
      end
    end
  end
end

local function toggleEsp()
  isEspEnabled[0] = not isEspEnabled[0]
end

local function playTrickSound()
  if hasTrickSound == nil then
    hasTrickSound = FS:fileExists(TRICK_SOUND_PATH)
    if not hasTrickSound then log("I", "beamnglfun", "no trick sound at " .. TRICK_SOUND_PATH) end
  end
  if hasTrickSound then Engine.Audio.playOnce("AudioGui", TRICK_SOUND_PATH) end
end

-- Called from vehicle Lua with the current jump while airborne (isFinal false) and once on touchdown.
local function onTrick(name, points, isFinal, isLanded)
  if not isFinal then
    guihooks.message(string.format("%s  %d", name, points), TRICK_LIVE_MESSAGE_SECONDS, TRICK_MESSAGE_CATEGORY)
    return
  end
  if isLanded then
    trickScore = trickScore + points
    bestTrickPoints = max(bestTrickPoints, points)
    lastTrickText = string.format("%s  +%d", name, points)
    playTrickSound()
  else
    lastTrickText = "Bail! " .. name
  end
  guihooks.message(lastTrickText, TRICK_MESSAGE_SECONDS, TRICK_MESSAGE_CATEGORY)
end

local function setGravity(gravity)
  gravityValue[0] = gravity
  core_environment.setGravity(gravity)
end

local function setSimSpeed(speed)
  simSpeedValue[0] = speed
  simTimeAuthority.set(speed)
end

-- The engine stores time of day as a fraction of a day where 0 is noon.
local function setTimeOfDayHours(hours)
  timeOfDayValue[0] = hours
  core_environment.setTimeOfDay({time = (hours / 24 + 0.5) % 1})
end

local function getTimeOfDayHours()
  local timeOfDay = core_environment.getTimeOfDay()
  return timeOfDay and timeOfDay.time and ((timeOfDay.time + 0.5) % 1) * 24 or 12
end

local function buildModelList()
  models = {}
  for _, model in ipairs(core_vehicles.getModelList(true).models) do
    local label = (model.Brand and (model.Brand .. " ") or "") .. (model.Name or model.key)
    models[#models + 1] = {key = model.key, label = label, search = (label .. " " .. model.key):lower()}
  end
  table.sort(models, function(a, b) return a.label < b.label end)
end

local function applyFilter(filter)
  appliedFilter = filter
  table.clear(filteredModels)
  local needle = filter:lower()
  for _, model in ipairs(models) do
    if needle == "" or model.search:find(needle, 1, true) then
      filteredModels[#filteredModels + 1] = model
    end
  end
end

local function selectModel(key)
  selectedModelKey = key
  table.clear(selectedConfigs)
  for configKey, config in pairs(core_vehicles.getModel(key).configs or {}) do
    selectedConfigs[#selectedConfigs + 1] = {key = configKey, label = config.Name or configKey}
  end
  table.sort(selectedConfigs, function(a, b) return a.label < b.label end)
end

local function spawnConfig(modelKey, configKey)
  local options = sanitizeVehicleSpawnOptions(modelKey, {config = configKey})
  if isReplacing[0] and getPlayerVehicle(0) then
    core_vehicles.replaceVehicle(modelKey, options)
  else
    core_vehicles.spawnNewVehicle(modelKey, options)
  end
end

-- Spawns a random config of a random model from the current filter result.
local function spawnRandom()
  if #filteredModels == 0 then return end
  local model = filteredModels[random(#filteredModels)]
  selectModel(model.key)
  if #selectedConfigs == 0 then return end
  spawnConfig(model.key, selectedConfigs[random(#selectedConfigs)].key)
end

-- Maps ImGui keys to BeamNG keyboard control names. Only names that appear in the stock
-- keyboard inputmap are listed, so every captured control is one the input system accepts.
local function buildKeyControls()
  keyControls = {}
  for code = string.byte("a"), string.byte("z") do
    local letter = string.char(code)
    keyControls[#keyControls + 1] = {im["Key_" .. letter:upper()], letter}
  end
  for digit = 0, 9 do
    keyControls[#keyControls + 1] = {im["Key_" .. digit], tostring(digit)}
    keyControls[#keyControls + 1] = {im["Key_Keypad" .. digit], "numpad" .. digit}
  end
  for number = 1, 12 do
    keyControls[#keyControls + 1] = {im["Key_F" .. number], "f" .. number}
  end
  local named = {
    PageUp = "pageup", PageDown = "pagedown", Home = "home", End = "end", Insert = "insert", Delete = "delete",
    UpArrow = "up", DownArrow = "down", LeftArrow = "left", RightArrow = "right",
    Space = "space", Tab = "tab", Backspace = "backspace", Enter = "enter", Escape = "escape",
    Comma = "comma", Period = "period", Slash = "slash", GraveAccent = "tilde",
    LeftBracket = "[", RightBracket = "]",
    KeypadAdd = "numpadadd", KeypadSubtract = "numpadminus", KeypadDivide = "numpaddivide", KeypadDecimal = "numpaddecimal",
  }
  for imguiName, control in pairs(named) do
    keyControls[#keyControls + 1] = {im["Key_" .. imguiName], control}
  end
end

-- Returns the BeamNG control name ("ctrl shift f1") for a key pressed this frame, or nil.
local function readPressedControl()
  if not keyControls then buildKeyControls() end
  for _, entry in ipairs(keyControls) do
    if im.IsKeyPressed(entry[1], false) then
      local io = im.GetIO()
      local modifiers = (io.KeyCtrl and "ctrl " or "") .. (io.KeyAlt and "alt " or "") .. (io.KeyShift and "shift " or "")
      return modifiers .. entry[2]
    end
  end
end

-- Replaces every keyboard binding of actionName with control and saves it as a user binding diff,
-- the same way the Controls options page does. Returns false when no keyboard device is registered.
local function saveKeyBinding(actionName, control)
  for _, device in ipairs(core_input_bindings.bindings) do
    local contents = device.contents
    if contents and contents.devicetype == "keyboard" then
      local updated = deepcopy(contents)
      local kept = {}
      for _, binding in ipairs(updated.bindings) do
        if binding.action ~= actionName then kept[#kept + 1] = binding end
      end
      kept[#kept + 1] = {control = control, action = actionName}
      updated.bindings = kept
      core_input_bindings.saveBindingsToDisk(updated)
      return true
    end
  end
  return false
end

local function getKeyboardControls()
  local controls = {}
  for _, device in ipairs(core_input_bindings.bindings) do
    if device.contents and device.contents.devicetype == "keyboard" then
      for _, binding in ipairs(device.contents.bindings) do
        controls[binding.action] = controls[binding.action] or binding.control
      end
    end
  end
  return controls
end

local function updatePerformance(dtSim)
  local veh = getPlayerVehicle(0)
  if not veh or dtSim <= 0 then return end
  local vx, vy, vz = veh:getVelocityXYZ()
  local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
  if speed > topSpeed then topSpeed = speed end
  if speed < LAUNCH_ARM_SPEED then
    launchTimer = 0
  elseif launchTimer then
    launchTimer = launchTimer + dtSim
    if speed >= LAUNCH_TARGET_SPEED then
      lastZeroToHundred = launchTimer
      launchTimer = nil
    end
  end
  return speed
end

local function drawInfo(speed)
  local veh = getPlayerVehicle(0)
  local altitude, damage = "-", "-"
  if veh then
    local _, _, z = veh:getPositionXYZ()
    local mapObject = map.objects[veh:getId()]
    altitude, damage = string.format("%.0f m", z), string.format("%.0f", mapObject and mapObject.damage or 0)
    arc.field("Vehicle", getVehicleLabel(veh))
    arc.field("Speed", string.format("%.0f km/h   top %.0f   0-100 %s", (speed or 0) * MS_TO_KMH, topSpeed * MS_TO_KMH,
      lastZeroToHundred and string.format("%.2f s", lastZeroToHundred) or "-"))
  else
    arc.field("Vehicle", "none", "muted")
  end
  arc.field("World", string.format("altitude %s   damage %s   %d vehicles   sim %.2fx",
    altitude, damage, be:getObjectCount(), simTimeAuthority.get()), "muted")
end

-- Draws a slider that sends its value only when the user releases it.
local function drawSlider(label, valuePtr, minValue, maxValue, format, onRelease)
  local _, released = arc.slider(label, valuePtr, minValue, maxValue, format)
  if released then onRelease(valuePtr[0]) end
end

local function drawCarCheckbox(label, key)
  if arc.toggle(label, carFlags[key]) then updateCarState(key, carFlags[key][0]) end
end

-- Button rows, each a constant table so arc.buttons gets the same labels every frame.
local ROWS = {
  carActions = {"Repair", "Flip upright", "Drop at camera"},
  stockTuning = {"Stock power and grip"},
  funMotion = {"Boost", "Jump", "Launch", "Force field"},
  funFire = {"Ignite", "Extinguish", "Explode me"},
  trickScore = {"Reset score"},
  others = {"Teleport all to me", "Explode", "Fling", "Delete"},
  othersAi = {"AI: follow me", "AI: chase me", "AI: flee", "AI: stop"},
  police = {"Start a police chase", "Lose the police"},
  gravity = {"Earth", "Moon", "Zero"},
  simulation = {"Real time"},
  timeOfDay = {"Noon", "Midnight"},
  autopilotOn = {"Stop"},
  autopilotOff = {"Resume"},
  trackIdle = {"Record track", "Race track", "Others race it"},
  trackRecording = {"Stop recording", "Race track", "Others race it"},
  gpsDrive = {"Drive there", "Add stop", "Teleport there"},
  gpsMore = {"Drive to map GPS", "Clear stops"},
}

local function drawCarPage()
  arc.card("Actions", function()
    local action = arc.buttons(ROWS.carActions)
    if action == 1 then repairPlayer()
    elseif action == 2 then flipPlayerUpright()
    elseif action == 3 then commands.dropPlayerAtCamera(0) end
  end)

  arc.card("Modifiers", function()
    drawCarCheckbox("Invincible", "invincible")
    drawCarCheckbox("Ghost (no collisions)", "ghost")
    drawCarCheckbox("Infinite fuel", "infiniteFuel")
    drawCarCheckbox("Invisible", "invisible")
    drawCarCheckbox("Fly", "fly")
    if carFlags.fly[0] then
      arc.text("Throttle/brake: forward/back, steer: turn, fly up/down keys: climb/descend", true)
    end
    drawSlider("Fly speed (m/s)", flySpeedValue, FLY_SPEED_MIN, FLY_SPEED_MAX, "%.0f", function(speed) updateCarState("flySpeed", speed) end)
    drawSlider("Power", powerValue, POWER_MIN, POWER_MAX, "x%.2f", function(scale) updateCarState("power", scale) end)
    drawSlider("Grip", gripValue, GRIP_MIN, GRIP_MAX, "x%.2f", function(scale) updateCarState("grip", scale) end)
    if arc.buttons(ROWS.stockTuning) then
      powerValue[0], gripValue[0] = 1, 1
      carState.power, carState.grip = 1, 1
      local veh = getPlayerVehicle(0)
      if veh then pushCarState(veh, carState) end
    end
  end)

  arc.card("Tricks", function()
    drawCarCheckbox("Trick points", "tricks")
    if carFlags.tricks[0] then
      arc.field("Score", string.format("%d   best jump %d", trickScore, bestTrickPoints))
      arc.field("Last", lastTrickText ~= "" and lastTrickText or "-", "accent")
      if arc.buttons(ROWS.trickScore) then trickScore, bestTrickPoints, lastTrickText = 0, 0, "" end
    end
  end)

  arc.card("Fun stuff", function()
    local motion = arc.buttons(ROWS.funMotion)
    if motion == 1 then core_funstuff.boost()
    elseif motion == 2 then jumpPlayer()
    elseif motion == 3 then core_funstuff.flingUpward()
    elseif motion == 4 then core_funstuff.toggleForceField() end
    local fire = arc.buttons(ROWS.funFire)
    if fire == 1 then core_funstuff.igniteVehicle()
    elseif fire == 2 then core_funstuff.extinguishVehicle()
    elseif fire == 3 then core_funstuff.explodeVehicle() end
  end)
end

local OTHERS_AI_MODES = {"follow", "chase", "flee", "disabled"}
local GRAVITY_PRESETS = {EARTH_GRAVITY, MOON_GRAVITY, 0}
local TIME_PRESETS = {12, 0}

local function drawWorldPage()
  arc.card("Other vehicles", function()
    local action = arc.buttons(ROWS.others)
    if action == 1 then teleportOthersToPlayer()
    elseif action == 2 then explodeOthers()
    elseif action == 3 then flingOthers()
    elseif action == 4 then core_vehicles.removeAllExceptCurrent() end
    local aiMode = arc.buttons(ROWS.othersAi)
    if aiMode then setOthersAiMode(OTHERS_AI_MODES[aiMode]) end
    local police = arc.buttons(ROWS.police)
    if police then setPoliceChase(police == 1) end
  end)

  arc.card("Overlays", function()
    arc.toggle("ESP: boxes and labels on other vehicles", isEspEnabled)
    arc.toggle("Lines", isEspTracers)
    if arc.toggle("Arrows to off-screen cars", isOffscreenShown) then hudOptions.isOffscreen = isOffscreenShown[0] end
    if arc.toggle("Speed limit sign", isSpeedLimitShown) then hudOptions.isSpeedLimit = isSpeedLimitShown[0] end
    arc.slider("ESP and arrow range (m)", espRangeValue, ESP_RANGE_MIN, ESP_RANGE_MAX, "%.0f")
  end)

  arc.card("Gravity", function()
    drawSlider("Gravity (m/s2)", gravityValue, GRAVITY_MIN, GRAVITY_MAX, "%.2f", setGravity)
    local preset = arc.buttons(ROWS.gravity)
    if preset then setGravity(GRAVITY_PRESETS[preset]) end
  end)

  arc.card("Simulation", function()
    drawSlider("Sim speed", simSpeedValue, SIM_SPEED_MIN, SIM_SPEED_MAX, "%.2fx", setSimSpeed)
    if arc.buttons(ROWS.simulation) then setSimSpeed(1) end
  end)

  arc.card("Time of day", function()
    drawSlider("Time of day (h)", timeOfDayValue, 0, 24, "%.1f", setTimeOfDayHours)
    local preset = arc.buttons(ROWS.timeOfDay)
    if preset then setTimeOfDayHours(TIME_PRESETS[preset]) end
  end)
end

local function drawFunPage()
  fun.draw(drawSlider, function(speed) simSpeedValue[0] = speed end)
end

local function drawTargetList()
  local player = getPlayerVehicle(0)
  local origin = player and vec3(player:getPosition())
  forEachOtherVehicle(function(veh)
    local vid = veh:getId()
    local distance = origin and vec3(veh:getPosition()):distance(origin) or 0
    if arc.selectable(string.format("%s  %.0f m##target%d", getVehicleLabel(veh), distance, vid), vid == autopilotTargetId) then
      autopilotTargetId = vid
    end
  end)
end

local function getTargetPosition()
  local target = getTargetVehicle()
  return target and vec3(target:getPosition())
end

local function getCameraPosition()
  local pos = core_camera.getPosition()
  return pos and vec3(pos)
end

-- Autopilot buttons: labels, and per button the command builder and the autopilot kind. The builders
-- are made once here instead of every frame.
local MODE_ROWS = {
  target = {labels = {"Follow target", "Chase target", "Drive to target"}, builds = {
    buildTargetMode("follow"), buildTargetMode("chase"), buildDriveTo(getTargetPosition, "Pick a target vehicle first.")}},
  destination = {labels = {"Drive to camera", "Drive to map route end"}, builds = {
    buildDriveTo(getCameraPosition, "No camera."), buildDriveTo(getRouteEnd, "Set a destination on the big map first.")}},
  roaming = {labels = {"Roam", "Traffic", "Drive every road"}, kinds = {nil, "traffic", nil}, builds = {
    function() return "ai.setMode('random') " .. autopilot.settingsCommand(false) end,
    function() return "ai.setMode('traffic') " .. autopilot.settingsCommand(true) end,
    function() return "ai.spanMap(0) " .. autopilot.settingsCommand(false) end}},
}

local function drawModeRow(row)
  local index = arc.buttons(row.labels)
  if index then autopilot.engage(row.labels[index], row.builds[index], row.kinds and row.kinds[index]) end
end

local function drawAutopilotState()
  local label, fleeDistance, status, copNearDistance, isRunning = autopilot.state()
  arc.field("Mode", label or "off", label and "accent" or "muted")
  if fleeDistance then
    arc.field("Police", string.format("chase, %s, %.0f m away", isRunning and "outrunning" or "fleeing", fleeDistance), "danger")
  elseif copNearDistance then
    arc.field("Police", string.format("%.0f m away, keeping the limit", copNearDistance), "warning")
  end
  if status ~= "" then arc.field("Status", status, "warning") end
end

local function drawEarthStops()
  for i, stop in ipairs(earthStops) do
    arc.field(string.format("Stop %d", i), string.format("%.5f, %.5f", stop.lat, stop.lon))
  end
end

local function drawGpsPage()
  local api = earth.api()
  if not api then
    arc.card("BeamNG.Earth", function()
      arc.text("Load the BeamNG.Earth level to drive to real-world coordinates.", true)
    end)
    return
  end
  arc.card("Position", function()
    local lat, lon = api.position()
    arc.field("You", lat and string.format("%.5f, %.5f", lat, lon) or "-")
    arc.field("GPS", earth.describeGps(api.gps()))
    drawAutopilotState()
  end)
  arc.card("Destination", function()
    arc.input("Latitude, longitude", coordinateText, COORDINATE_LENGTH)
    local action = arc.buttons(ROWS.gpsDrive)
    if action == 1 then driveEarthRoute()
    elseif action == 2 then addEarthStop()
    elseif action == 3 then teleportToCoordinates() end
    drawEarthStops()
    action = arc.buttons(ROWS.gpsMore)
    if action == 1 then autopilot.engage("Map GPS", autopilot.buildEarthDrive, "earth")
    elseif action == 2 then table.clear(earthStops) end
    if earthStatus ~= "" then arc.field("Status", earthStatus, "warning") end
    arc.text("Takes 36.5785, -118.2923, degrees-minutes-seconds, or a map link.", true)
  end)
  arc.card("Takeover", function()
    if arc.toggle("Take over BeamNG.Earth autodrive", driveFlags.takeOverEarth) then syncDriveSettings() end
    if arc.toggle("Chase camera while the autopilot drives", driveFlags.chaseCamera) then syncDriveSettings() end
    if arc.toggle("Overtake slow cars (routes only)", driveFlags.overtake) then applyDriveSettings() end
    if arc.toggle("Anticipate crashes (slow down, swerve harder)", driveFlags.anticipate) then applyDriveSettings() end
    arc.text("An autodrive started from the map (M) also uses the Drive page style and Avoid cops. "
      .. "Pressing the brake takes control back.", true)
  end)
end

local function drawDrivePage()
  arc.card("Autopilot", function()
    drawAutopilotState()
    if autopilot.state() then
      if arc.buttons(ROWS.autopilotOn) then autopilot.stop() end
    elseif autopilot.canResume() then
      if arc.buttons(ROWS.autopilotOff) then autopilot.toggle() end
    end
  end)

  arc.card("Target vehicle", function()
    arc.list("targets", nil, TARGET_LIST_HEIGHT, drawTargetList)
    drawModeRow(MODE_ROWS.target)
  end)

  arc.card("Modes", function()
    drawModeRow(MODE_ROWS.destination)
    drawModeRow(MODE_ROWS.roaming)
  end)

  arc.card("Driving style", function()
    drawSlider("Aggression", aggressionValue, AGGRESSION_MIN, AGGRESSION_MAX, "%.2f", applyDriveSettings)
    if arc.toggle("Follow posted limits", driveFlags.followPostedLimits) then applyDriveSettings() end
    if driveFlags.followPostedLimits[0] then
      drawSlider("Speed (% of posted limit)", limitPercentValue, LIMIT_PERCENT_MIN, LIMIT_PERCENT_MAX, "%.0f%%", applyDriveSettings)
    end
    drawSlider("Speed cap (km/h, 0 = none)", speedLimitValue, 0, SPEED_LIMIT_MAX, "%.0f", applyDriveSettings)
    if arc.toggle("Drive in lane", driveFlags.driveInLane) then applyDriveSettings() end
    if arc.toggle("Avoid cars", driveFlags.avoidCars) then applyDriveSettings() end
    if arc.toggle(AVOID_COPS_LABEL, driveFlags.avoidCops) then applyDriveSettings() end
  end)

  arc.card("Track", function()
    local action = arc.buttons(isRecordingTrack and ROWS.trackRecording or ROWS.trackIdle)
    if action == 1 then
      setTrackRecording(not isRecordingTrack)
    elseif action == 2 then
      autopilot.engage("Race track", function() return buildTrackCommand(trackPoints) end)
    elseif action == 3 then
      raceTrackWithOthers()
    end
    if isRecordingTrack or #trackPoints > 0 then
      arc.field("Track", string.format("%d points, %s", #trackPoints, isTrackLoop() and "loop" or "open"))
    end
    if isRecordingTrack then
      arc.text("Drive the track; end near the start to make a loop.", true)
    end
    arc.slider("Laps (loops only)", lapsValue, 1, LAPS_MAX, "%.0f")
  end)
end

local function drawModelList()
  for _, model in ipairs(filteredModels) do
    if arc.selectable(model.label .. "##" .. model.key, model.key == selectedModelKey) then
      selectModel(model.key)
    end
  end
end

local function drawConfigList()
  if not selectedModelKey then
    arc.text("Pick a model, then click a config to spawn it.", true)
  end
  for _, config in ipairs(selectedConfigs) do
    if arc.selectable(config.label .. "##" .. config.key, false) then
      spawnConfig(selectedModelKey, config.key)
    end
  end
end

local function drawSpawnPage()
  if not models then buildModelList() end
  arc.card("Filter", function()
    arc.input("Filter", filterText, FILTER_LENGTH)
    local filter = ffi.string(filterText)
    if filter ~= appliedFilter then applyFilter(filter) end
    arc.toggle("Replace current vehicle", isReplacing)
    if arc.button("Random") then spawnRandom() end
  end)

  arc.card("Vehicles", function()
    local halfWidth = arc.availWidth() * 0.5 - 4
    arc.list("models", halfWidth, LIST_HEIGHT, drawModelList)
    arc.sameLine()
    arc.list("configs", nil, LIST_HEIGHT, drawConfigList)
  end)
end

local function drawKeysPage()
  if capturingAction then
    local control = readPressedControl()
    if control == "escape" then
      capturingAction, keyStatus = nil, "Cancelled."
    elseif control then
      if saveKeyBinding(capturingAction, control) then
        keyStatus = "Bound to " .. control .. "."
      else
        keyStatus = "No keyboard found; binding not saved."
      end
      capturingAction = nil
    end
  end

  arc.card("Bindings", function()
    local controls = getKeyboardControls()
    for _, entry in ipairs(BINDABLE_ACTIONS) do
      local isCapturing = capturingAction == entry.action
      if arc.button((isCapturing and "Press a key..." or "Change") .. "###" .. entry.action) then
        capturingAction = isCapturing and nil or entry.action
        keyStatus = ""
      end
      arc.sameLine()
      arc.text(entry.label .. ": " .. (controls[entry.action] or "unbound"))
    end
    arc.text(keyStatus)
    arc.text("Escape cancels. The pressed key also triggers its current game action.", true)
    arc.text("Grab aims with the camera at any distance and pulls the vehicle in front of it; Throw launches it.", true)
    arc.text("Other devices: Options > Controls > Bindings, entries named \"beam.ng(l) fun: ...\".", true)
  end)
end

-- rows: the widest rows of each page, for the minimum window width. lines and fixed: the page height in
-- arc rows plus list pixels, for the default size. tests/menu_spec.lua checks both against what each page draws.
local PAGES = {
  {id = "car", label = "Car", icon = "car", draw = drawCarPage, lines = 29,
    rows = {ROWS.carActions, ROWS.funMotion, ROWS.funFire, {slider = "Fly speed (m/s)"}}},
  {id = "drive", label = "Drive", icon = "drive", draw = drawDrivePage, lines = 28, fixed = TARGET_LIST_HEIGHT + 6,
    rows = {MODE_ROWS.target.labels, MODE_ROWS.destination.labels, ROWS.trackRecording,
      {slider = "Speed cap (km/h, 0 = none)"}, {slider = "Speed (% of posted limit)"}, {toggle = AVOID_COPS_LABEL}}},
  -- Measured with the BeamNG.Earth level loaded, the autopilot off, and no stops; each stop adds a line.
  {id = "gps", label = "GPS", icon = "gps", draw = drawGpsPage, lines = 22,
    rows = {ROWS.gpsDrive, ROWS.gpsMore, {toggle = "Take over BeamNG.Earth autodrive"}}},
  {id = "world", label = "World", icon = "world", draw = drawWorldPage, lines = 29,
    rows = {ROWS.others, ROWS.othersAi, ROWS.police, {toggle = "ESP: boxes and labels on other vehicles"}}},
  {id = "fun", label = "Fun", icon = "fun", draw = drawFunPage, lines = 26,
    rows = {fun.ROWS.timeEffects, fun.ROWS.teardown, fun.ROWS.weather, {slider = fun.LABELS.dayLength}}},
  {id = "spawn", label = "Spawn", icon = "spawn", draw = drawSpawnPage, lines = 12, fixed = LIST_HEIGHT + 6,
    rows = {{toggle = "Replace current vehicle"}}},
  {id = "keys", label = "Keys", icon = "keys", draw = drawKeysPage, lines = 19,
    rows = {{"Press a key..."}}},
}
local currentPage = PAGES[1].id
local isSidebarCollapsed = im.BoolPtr(false) -- session only, kept while the menu is closed
local LAYOUT = {pages = PAGES, collapsed = isSidebarCollapsed}

local function drawMenu(speed)
  local shownPage, visible
  shownPage, visible, currentPage = arc.sidebar(PAGES, currentPage, isSidebarCollapsed)
  if not visible then return end
  for _, page in ipairs(PAGES) do
    if page.id == shownPage then
      arc.header(page.label)
      arc.card("Live", drawInfo, speed)
      page.draw()
    end
  end
end

-- A draw error closes the menu so it is logged once instead of every frame.
local function drawGuarded(drawFn, ...)
  local ok, err = pcall(drawFn, ...)
  if not ok then
    isWindowOpen[0] = false
    log("E", "beamnglfun", "menu draw failed, closing menu: " .. tostring(err))
  end
end

-- An ESP error turns the ESP off so it is logged once instead of every frame.
local function updateOverlays(dtReal)
  if isRecordingTrack then recordTrackPoint() end
  hudOptions.range = espRangeValue[0]
  hudOptions.targetId = autopilotTargetId
  local isHudOk, hudErr = pcall(hud.draw, hudOptions, dtReal)
  if not isHudOk then
    hudOptions.isOffscreen, hudOptions.isSpeedLimit, isOffscreenShown[0], isSpeedLimitShown[0] = false, false, false, false
    log("E", "beamnglfun", "overlay draw failed, turning the arrows and the speed limit sign off: " .. tostring(hudErr))
  end
  if isEspEnabled[0] then
    local ok, err = pcall(drawEsp)
    if not ok then
      isEspEnabled[0] = false
      log("E", "beamnglfun", "ESP draw failed, turning ESP off: " .. tostring(err))
    end
  end
end

local function onUpdate(dtReal, dtSim)
  local speed = updatePerformance(dtSim)
  updateOverlays(dtReal)
  local isGrabOk, grabErr = pcall(grab.update, dtSim)
  if not isGrabOk then
    grab.setHeld(false)
    log("E", "beamnglfun", "grabber update failed, letting go: " .. tostring(grabErr))
  end
  -- An autopilot error stops the autopilot so it is logged once instead of every frame.
  local ok, err = pcall(autopilot.update, dtReal, dtSim)
  if not ok then
    driveFlags.avoidCops[0] = false
    syncDriveSettings()
    autopilot.stop()
    log("E", "beamnglfun", "autopilot update failed, stopping it and turning Avoid cops off: " .. tostring(err))
  end
  if not isWindowOpen[0] then return end
  -- arc.window closes every scope a failed draw left open before the error reaches drawGuarded.
  drawGuarded(arc.window, WINDOW_TITLE, isWindowOpen, LAYOUT, drawMenu, speed)
end

local function toggle()
  isWindowOpen[0] = not isWindowOpen[0]
  if isWindowOpen[0] then
    gravityValue[0] = core_environment.getGravity() or EARTH_GRAVITY
    simSpeedValue[0] = simTimeAuthority.get()
    timeOfDayValue[0] = getTimeOfDayHours()
    loadDriveSettings()
    fun.load()
  end
end

-- The modifiers follow the player: the previous vehicle goes back to stock.
local function onVehicleSwitched(oldId, newId, player)
  if player ~= 0 then return end
  topSpeed, launchTimer, lastZeroToHundred = 0, nil, nil
  if not isCarStateModified() then return end
  local oldVeh = getObjectByID(oldId)
  if oldVeh then pushCarState(oldVeh, NEUTRAL_STATE) end
  local newVeh = getObjectByID(newId)
  if newVeh then pushCarState(newVeh, carState) end
end

-- A reloaded or replaced vehicle starts with fresh vehicle Lua, so the modifiers are sent again.
local function onVehicleSpawned(vid, veh)
  if vid == be:getPlayerVehicleID(0) and isCarStateModified() then pushCarState(veh, carState) end
end

-- Trick points are on by default, so the player vehicle gets the state as soon as the menu loads.
local function onExtensionLoaded()
  local veh = getPlayerVehicle(0)
  if veh and isCarStateModified() then pushCarState(veh, carState) end
end

-- The helper modules are dropped from package.loaded so a Lua reload (Ctrl+L) or redeploy gets their new code.
local function onExtensionUnloaded()
  autopilot.shutdown()
  local veh = getPlayerVehicle(0)
  if veh and isCarStateModified() then pushCarState(veh, NEUTRAL_STATE) end
  for _, name in ipairs({"arc", "earth", "autopilot", "hud", "grab", "fun", "detour", "hazard"}) do package.loaded["ge/extensions/beamnglfun/" .. name] = nil end
end

M.toggle = toggle
M.toggleAutopilot = autopilot.toggle
M.toggleEsp = toggleEsp
M.setGrab = grab.setHeld
M.throwGrabbed = grab.throw
M.jump = jumpPlayer
M.onAutopilotReleased = autopilot.onReleased
M.onTrick = onTrick
M.onBeamNGEarthRouteArrived = autopilot.onEarthArrived
M.onUpdate = onUpdate
M.onExtensionLoaded = onExtensionLoaded
M.onVehicleSwitched = onVehicleSwitched
M.onVehicleSpawned = onVehicleSpawned
M.onExtensionUnloaded = onExtensionUnloaded

return M
