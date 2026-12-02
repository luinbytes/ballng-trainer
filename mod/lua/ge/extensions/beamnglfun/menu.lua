-- beam.ng(l) fun: an imgui mod menu with vehicle, autopilot, world, spawn, and key binding tools,
-- plus an ESP overlay and trick scoring.
-- Toggle it with the "beam.ng(l) fun: toggle menu" binding (Shift+F1 by default).

local M = {}
M.dependencies = {"ui_imgui", "core_jobsystem", "core_funstuff"}

local im = ui_imgui
local max, floor, pi, cos, sin, random = math.max, math.floor, math.pi, math.cos, math.sin, math.random

local WINDOW_TITLE = "beam.ng(l) fun"
local WINDOW_SIZE = im.ImVec2(470, 540)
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
local EXPLOSION_PLANET_RADIUS = 5
local EXPLOSION_PLANET_MASS = -3e13 -- negative mass repels, same scale as core_funstuff.explodeVehicle
local EXPLOSION_DEPTH = 0.8        -- m below the vehicle floor
local EXPLOSION_DURATION = 0.2     -- s of simulated time

local AGGRESSION_MIN, AGGRESSION_MAX = 0.1, 1 -- ai.lua treats 0.3 as everyday driving and 1 as the traction limit
local SPEED_LIMIT_MAX = 300        -- km/h, 0 means no limit
local LAPS_MAX = 20
local TARGET_LIST_HEIGHT = 90
local TRACK_POINT_SPACING = 8      -- m between recorded track points
local TRACK_LOOP_DISTANCE = 30     -- m, a recording that ends this close to its start becomes a loop
local TRACK_STAGGER_POINTS = 3     -- track points between the start positions of racing vehicles
local ROAD_SEARCH_RADIUS = 1000    -- m around a destination to look for a road node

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

-- Actions that the Keys tab can rebind, in display order.
local BINDABLE_ACTIONS = {
  {action = "beamnglfun_toggleMenu", label = "Toggle menu"},
  {action = "beamnglfun_flyUp", label = "Fly up"},
  {action = "beamnglfun_flyDown", label = "Fly down"},
  {action = "beamnglfun_autopilot", label = "Autopilot stop / resume"},
  {action = "beamnglfun_esp", label = "ESP on / off"},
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

local aggressionValue = im.FloatPtr(0.5)
local speedLimitValue = im.FloatPtr(0)
local lapsValue = im.FloatPtr(3)
local isDrivingInLane = im.BoolPtr(false)
local isAvoidingCars = im.BoolPtr(true)
local autopilotTargetId
local activeAutopilot      -- {label, vehicleId} while the AI drives the player vehicle
local lastAutopilot        -- {label, buildCommand} for resuming with the toggle key
local autopilotStatus = ""
local trackPoints = {}     -- array of {x, y, z}
local isRecordingTrack = false

local isEspEnabled = im.BoolPtr(false)
local espRangeValue = im.FloatPtr(500)
local isEspTracers = im.BoolPtr(false)
local vehicleLabels = {}   -- id .. partConfig -> display name
local espColors            -- created on first ESP draw, since ColorF and ColorI are engine globals

local trickScore, bestTrickPoints, lastTrickText = 0, 0, ""
local hasTrickSound

local filterText = im.ArrayChar(FILTER_LENGTH, "")
local appliedFilter
local isReplacing = im.BoolPtr(false)
local models               -- sorted array of {key, label, search}, built on first use of the spawn tab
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
  local cacheKey = veh:getId() .. veh.partConfig
  if vehicleLabels[cacheKey] then return vehicleLabels[cacheKey] end
  local model = core_vehicles.getModel(veh.JBeam)
  local label = veh.JBeam
  if model.model then
    label = (model.model.Brand and (model.model.Brand .. " ") or "") .. (model.model.Name or veh.JBeam)
    local configKey = string.match(veh.partConfig, "([^/]+)%.pc$")
    local config = configKey and model.configs and model.configs[configKey]
    if config and config.Name then label = label .. " - " .. config.Name end
  end
  vehicleLabels[cacheKey] = label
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

-- AI driving settings from the Drive tab, as vehicle Lua. Traffic mode sets its own speed and lane rules.
local function buildAiSettings(isTraffic)
  local command = string.format("ai.setAggression(%f) ai.setAvoidCars(%q)", aggressionValue[0], isAvoidingCars[0] and "on" or "off")
  if isTraffic then return command end
  command = command .. string.format(" ai.driveInLane(%q)", isDrivingInLane[0] and "on" or "off")
  if speedLimitValue[0] >= 1 then
    return command .. string.format(" ai.setSpeedMode('limit') ai.setSpeed(%f)", speedLimitValue[0] / MS_TO_KMH)
  end
  return command .. " ai.setSpeedMode('off')"
end

-- buildCommand returns the vehicle Lua that starts the AI, or nil and a reason.
local function engageAutopilot(label, buildCommand)
  local veh = getPlayerVehicle(0)
  if not veh then
    autopilotStatus = "No vehicle."
    return
  end
  local command, reason = buildCommand(veh)
  if not command then
    autopilotStatus = reason
    return
  end
  veh:queueLuaCommand(command .. " extensions.load('beamnglfun_car') beamnglfun_car.watchTakeover(true)")
  activeAutopilot = {label = label, vehicleId = veh:getId()}
  lastAutopilot = {label = label, buildCommand = buildCommand}
  autopilotStatus = ""
end

local function stopAutopilot()
  if not activeAutopilot then return end
  local veh = getObjectByID(activeAutopilot.vehicleId)
  if veh then
    veh:queueLuaCommand("ai.setMode('disabled') if beamnglfun_car then beamnglfun_car.watchTakeover(false) end")
  end
  activeAutopilot = nil
end

local function toggleAutopilot()
  if activeAutopilot then
    stopAutopilot()
  elseif lastAutopilot then
    engageAutopilot(lastAutopilot.label, lastAutopilot.buildCommand)
  end
end

-- Called from vehicle Lua when the driver took control back (reason "driver") or the AI stopped
-- by itself (reason "ai": arrived, no route, or no road close enough).
local function onAutopilotReleased(vehicleId, reason)
  if activeAutopilot and activeAutopilot.vehicleId == vehicleId then
    activeAutopilot = nil
    autopilotStatus = reason == "driver" and "You took control." or "The AI stopped: arrived, no route, or no road nearby."
  end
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
    return string.format("ai.setState({mode = 'manual'}) ai.setTarget(%q) ", node) .. buildAiSettings(false)
  end
end

local function getTargetVehicle()
  return autopilotTargetId and autopilotTargetId ~= be:getPlayerVehicleID(0) and getObjectByID(autopilotTargetId)
end

local function buildTargetMode(mode)
  return function()
    local target = getTargetVehicle()
    if not target then return nil, "Pick a target vehicle first." end
    return string.format("ai.setMode(%q) ai.setTargetObjectID(%d) ", mode, target:getId()) .. buildAiSettings(false)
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
    aggression = aggressionValue[0],
    avoidCars = isAvoidingCars[0] and "on" or "off",
  }
  if speedLimitValue[0] >= 1 then
    options.routeSpeedMode = "limit"
    options.routeSpeed = speedLimitValue[0] / MS_TO_KMH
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
    box = ColorF(0.2, 1, 0.4, 1), target = ColorF(1, 0.8, 0.1, 1),
    text = ColorF(1, 1, 1, 1), textBackground = ColorI(0, 0, 0, 160),
  }
  local playerId = be:getPlayerVehicleID(0)
  local player = getPlayerVehicle(0)
  local origin = player and vec3(player:getPosition())
  local range = espRangeValue[0]
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId then
      local oobb = veh:getSpawnWorldOOBB()
      local distance = origin and vec3(oobb:getCenter()):distance(origin) or 0
      if distance <= range then
        local color = vid == autopilotTargetId and espColors.target or espColors.box
        local center, axisZ = drawVehicleBox(oobb, color)
        local vx, vy, vz = veh:getVelocityXYZ()
        local text = string.format("%s  %.0f m  %.0f km/h", getVehicleLabel(veh), distance,
          math.sqrt(vx * vx + vy * vy + vz * vz) * MS_TO_KMH)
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
  if veh then
    local _, _, z = veh:getPositionXYZ()
    local mapObject = map.objects[veh:getId()]
    im.TextUnformatted(getVehicleLabel(veh))
    im.TextUnformatted(string.format("%.0f km/h   top %.0f km/h   0-100 %s   altitude %.0f m   damage %.0f",
      (speed or 0) * MS_TO_KMH, topSpeed * MS_TO_KMH,
      lastZeroToHundred and string.format("%.2f s", lastZeroToHundred) or "-",
      z, mapObject and mapObject.damage or 0))
  else
    im.TextUnformatted("No vehicle")
  end
  im.TextUnformatted(string.format("%d vehicles   gravity %.2f m/s2   sim speed %.2fx",
    be:getObjectCount(), core_environment.getGravity() or 0, simTimeAuthority.get()))
end

-- Draws a slider that sends its value only when the user releases it.
local function drawSlider(label, valuePtr, minValue, maxValue, format, onRelease)
  im.SliderFloat(label, valuePtr, minValue, maxValue, format)
  if im.IsItemDeactivatedAfterEdit() then onRelease(valuePtr[0]) end
end

local function drawCarCheckbox(label, key)
  if im.Checkbox(label, carFlags[key]) then updateCarState(key, carFlags[key][0]) end
end

local function drawCarTab()
  if im.Button("Repair") then repairPlayer() end
  im.SameLine()
  if im.Button("Drop at camera") then commands.dropPlayerAtCamera(0) end

  drawCarCheckbox("Invincible", "invincible")
  im.SameLine()
  drawCarCheckbox("Ghost (no collisions)", "ghost")
  im.SameLine()
  drawCarCheckbox("Infinite fuel", "infiniteFuel")
  drawCarCheckbox("Invisible", "invisible")
  im.SameLine()
  drawCarCheckbox("Trick points", "tricks")
  im.SameLine()
  drawCarCheckbox("Fly", "fly")
  if carFlags.fly[0] then
    im.TextUnformatted("Throttle/brake: forward/back, steer: turn, fly up/down keys: climb/descend")
  end
  drawSlider("Fly speed (m/s)", flySpeedValue, FLY_SPEED_MIN, FLY_SPEED_MAX, "%.0f", function(speed) updateCarState("flySpeed", speed) end)
  drawSlider("Power", powerValue, POWER_MIN, POWER_MAX, "x%.2f", function(scale) updateCarState("power", scale) end)
  drawSlider("Grip", gripValue, GRIP_MIN, GRIP_MAX, "x%.2f", function(scale) updateCarState("grip", scale) end)
  if im.Button("Stock power and grip") then
    powerValue[0], gripValue[0] = 1, 1
    carState.power, carState.grip = 1, 1
    local veh = getPlayerVehicle(0)
    if veh then pushCarState(veh, carState) end
  end

  if carFlags.tricks[0] then
    im.TextUnformatted(string.format("Trick score %d   best %d   %s", trickScore, bestTrickPoints, lastTrickText))
    im.SameLine()
    if im.Button("Reset score") then trickScore, bestTrickPoints, lastTrickText = 0, 0, "" end
  end

  im.Separator()
  if im.Button("Boost") then core_funstuff.boost() end
  im.SameLine()
  if im.Button("Launch") then core_funstuff.flingUpward() end
  im.SameLine()
  if im.Button("Force field") then core_funstuff.toggleForceField() end
  if im.Button("Ignite") then core_funstuff.igniteVehicle() end
  im.SameLine()
  if im.Button("Extinguish") then core_funstuff.extinguishVehicle() end
  im.SameLine()
  if im.Button("Explode me") then core_funstuff.explodeVehicle() end
end

local function drawWorldTab()
  im.TextUnformatted("Other vehicles")
  if im.Button("Teleport all to me") then teleportOthersToPlayer() end
  im.SameLine()
  if im.Button("Explode") then explodeOthers() end
  im.SameLine()
  if im.Button("Fling") then flingOthers() end
  im.SameLine()
  if im.Button("Delete") then core_vehicles.removeAllExceptCurrent() end
  if im.Button("AI: follow me") then setOthersAiMode("follow") end
  im.SameLine()
  if im.Button("AI: chase me") then setOthersAiMode("chase") end
  im.SameLine()
  if im.Button("AI: flee") then setOthersAiMode("flee") end
  im.SameLine()
  if im.Button("AI: stop") then setOthersAiMode("disabled") end

  im.Checkbox("ESP: boxes and labels on other vehicles", isEspEnabled)
  im.SameLine()
  im.Checkbox("Lines", isEspTracers)
  im.SliderFloat("ESP range (m)", espRangeValue, ESP_RANGE_MIN, ESP_RANGE_MAX, "%.0f")

  im.Separator()
  drawSlider("Gravity (m/s2)", gravityValue, GRAVITY_MIN, GRAVITY_MAX, "%.2f", setGravity)
  if im.Button("Earth") then setGravity(EARTH_GRAVITY) end
  im.SameLine()
  if im.Button("Moon") then setGravity(MOON_GRAVITY) end
  im.SameLine()
  if im.Button("Zero") then setGravity(0) end

  drawSlider("Sim speed", simSpeedValue, SIM_SPEED_MIN, SIM_SPEED_MAX, "%.2fx", setSimSpeed)
  if im.Button("Real time") then setSimSpeed(1) end

  drawSlider("Time of day (h)", timeOfDayValue, 0, 24, "%.1f", setTimeOfDayHours)
  if im.Button("Noon") then setTimeOfDayHours(12) end
  im.SameLine()
  if im.Button("Midnight") then setTimeOfDayHours(0) end
end

local function drawAutopilotButton(label, buildCommand)
  if im.Button(label) then engageAutopilot(label, buildCommand) end
end

local function applyAiSettingsNow()
  local veh = activeAutopilot and getObjectByID(activeAutopilot.vehicleId)
  if veh then veh:queueLuaCommand(buildAiSettings(false)) end
end

local function drawDriveTab()
  im.TextUnformatted("Autopilot: " .. (activeAutopilot and activeAutopilot.label or "off") .. "   " .. autopilotStatus)
  if activeAutopilot then
    im.SameLine()
    if im.Button("Stop") then stopAutopilot() end
  end
  im.TextUnformatted("Throttle, brake, or steering takes control back.")

  im.TextUnformatted("Target vehicle")
  if im.BeginChild1("targets", im.ImVec2(0, TARGET_LIST_HEIGHT), true) then
    local player = getPlayerVehicle(0)
    local origin = player and vec3(player:getPosition())
    forEachOtherVehicle(function(veh)
      local vid = veh:getId()
      local distance = origin and vec3(veh:getPosition()):distance(origin) or 0
      if im.Selectable1(string.format("%s  %.0f m##target%d", getVehicleLabel(veh), distance, vid), vid == autopilotTargetId) then
        autopilotTargetId = vid
      end
    end)
  end
  im.EndChild()
  drawAutopilotButton("Follow target", buildTargetMode("follow"))
  im.SameLine()
  drawAutopilotButton("Chase target", buildTargetMode("chase"))
  im.SameLine()
  drawAutopilotButton("Drive to target", buildDriveTo(function()
    local target = getTargetVehicle()
    return target and vec3(target:getPosition())
  end, "Pick a target vehicle first."))
  drawAutopilotButton("Drive to camera", buildDriveTo(function()
    local pos = core_camera.getPosition()
    return pos and vec3(pos)
  end, "No camera."))
  im.SameLine()
  drawAutopilotButton("Drive to map route end", buildDriveTo(getRouteEnd, "Set a destination on the big map first."))
  drawAutopilotButton("Roam", function() return "ai.setMode('random') " .. buildAiSettings(false) end)
  im.SameLine()
  drawAutopilotButton("Traffic", function() return "ai.setMode('traffic') " .. buildAiSettings(true) end)
  im.SameLine()
  drawAutopilotButton("Drive every road", function() return "ai.spanMap(0) " .. buildAiSettings(false) end)

  drawSlider("Aggression", aggressionValue, AGGRESSION_MIN, AGGRESSION_MAX, "%.2f", applyAiSettingsNow)
  drawSlider("Speed limit (km/h, 0 = none)", speedLimitValue, 0, SPEED_LIMIT_MAX, "%.0f", applyAiSettingsNow)
  if im.Checkbox("Drive in lane", isDrivingInLane) then applyAiSettingsNow() end
  im.SameLine()
  if im.Checkbox("Avoid cars", isAvoidingCars) then applyAiSettingsNow() end

  im.Separator()
  if im.Button(isRecordingTrack and "Stop recording" or "Record track") then setTrackRecording(not isRecordingTrack) end
  im.SameLine()
  im.TextUnformatted(string.format("%d points, %s", #trackPoints, isTrackLoop() and "loop" or "open"))
  if isRecordingTrack then
    im.TextUnformatted("Drive the track; end near the start to make a loop.")
  end
  im.SliderFloat("Laps (loops only)", lapsValue, 1, LAPS_MAX, "%.0f")
  drawAutopilotButton("Race track", function() return buildTrackCommand(trackPoints) end)
  im.SameLine()
  if im.Button("Others race it") then raceTrackWithOthers() end
end

local function drawSpawnTab()
  if not models then buildModelList() end
  im.InputText("Filter", filterText, FILTER_LENGTH)
  local filter = ffi.string(filterText)
  if filter ~= appliedFilter then applyFilter(filter) end
  im.Checkbox("Replace current vehicle", isReplacing)
  im.SameLine()
  if im.Button("Random") then spawnRandom() end

  local halfWidth = im.GetContentRegionAvail().x * 0.5 - 4
  if im.BeginChild1("models", im.ImVec2(halfWidth, LIST_HEIGHT), true) then
    for _, model in ipairs(filteredModels) do
      if im.Selectable1(model.label .. "##" .. model.key, model.key == selectedModelKey) then
        selectModel(model.key)
      end
    end
  end
  im.EndChild()
  im.SameLine()
  if im.BeginChild1("configs", im.ImVec2(0, LIST_HEIGHT), true) then
    if not selectedModelKey then
      im.TextUnformatted("Pick a model, then click a config to spawn it.")
    end
    for _, config in ipairs(selectedConfigs) do
      if im.Selectable1(config.label .. "##" .. config.key, false) then
        spawnConfig(selectedModelKey, config.key)
      end
    end
  end
  im.EndChild()
end

local function drawKeysTab()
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

  local controls = getKeyboardControls()
  for _, entry in ipairs(BINDABLE_ACTIONS) do
    local isCapturing = capturingAction == entry.action
    if im.Button((isCapturing and "Press a key..." or "Change") .. "##" .. entry.action) then
      capturingAction = isCapturing and nil or entry.action
      keyStatus = ""
    end
    im.SameLine()
    im.TextUnformatted(entry.label .. ": " .. (controls[entry.action] or "unbound"))
  end
  im.TextUnformatted(keyStatus)
  im.TextUnformatted("Escape cancels. The pressed key also triggers its current game action.")
  im.TextUnformatted("Other devices: Options > Controls > Bindings, entries named \"beam.ng(l) fun: ...\".")
end

-- A draw error closes the menu so it is logged once instead of every frame.
local function drawGuarded(drawFn, ...)
  local ok, err = pcall(drawFn, ...)
  if not ok then
    isWindowOpen[0] = false
    log("E", "beamnglfun", "menu draw failed, closing menu: " .. tostring(err))
  end
end

-- shortcut: the guard sits inside each tab item, so an error inside a list child of the Spawn tab
-- still leaves that child open for one frame; wrap the child bodies too if that ever happens.
local function drawTab(label, drawFn)
  if im.BeginTabItem(label) then
    drawGuarded(drawFn)
    im.EndTabItem()
  end
end

-- An ESP error turns the ESP off so it is logged once instead of every frame.
local function updateOverlays()
  if isRecordingTrack then recordTrackPoint() end
  if isEspEnabled[0] then
    local ok, err = pcall(drawEsp)
    if not ok then
      isEspEnabled[0] = false
      log("E", "beamnglfun", "ESP draw failed, turning ESP off: " .. tostring(err))
    end
  end
end

local function onUpdate(_, dtSim)
  local speed = updatePerformance(dtSim)
  updateOverlays()
  if not isWindowOpen[0] then return end
  im.SetNextWindowSize(WINDOW_SIZE, im.Cond_FirstUseEver)
  if im.Begin(WINDOW_TITLE, isWindowOpen) then
    drawGuarded(drawInfo, speed)
    if im.BeginTabBar("tabs") then
      drawTab("Car", drawCarTab)
      drawTab("Drive", drawDriveTab)
      drawTab("World", drawWorldTab)
      drawTab("Spawn", drawSpawnTab)
      drawTab("Keys", drawKeysTab)
      im.EndTabBar()
    end
  end
  im.End()
end

local function toggle()
  isWindowOpen[0] = not isWindowOpen[0]
  if isWindowOpen[0] then
    gravityValue[0] = core_environment.getGravity() or EARTH_GRAVITY
    simSpeedValue[0] = simTimeAuthority.get()
    timeOfDayValue[0] = getTimeOfDayHours()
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

local function onExtensionUnloaded()
  stopAutopilot()
  local veh = getPlayerVehicle(0)
  if veh and isCarStateModified() then pushCarState(veh, NEUTRAL_STATE) end
end

M.toggle = toggle
M.toggleAutopilot = toggleAutopilot
M.toggleEsp = toggleEsp
M.onAutopilotReleased = onAutopilotReleased
M.onTrick = onTrick
M.onUpdate = onUpdate
M.onExtensionLoaded = onExtensionLoaded
M.onVehicleSwitched = onVehicleSwitched
M.onVehicleSpawned = onVehicleSpawned
M.onExtensionUnloaded = onExtensionUnloaded

return M
