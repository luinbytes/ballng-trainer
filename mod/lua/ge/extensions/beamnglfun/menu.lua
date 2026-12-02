-- beam.ng(l) fun: an imgui mod menu with vehicle, world, spawn, and key binding tools.
-- Toggle it with the "beam.ng(l) fun: toggle menu" binding (Shift+F1 by default).

local M = {}
M.dependencies = {"ui_imgui", "core_jobsystem", "core_funstuff"}

local im = ui_imgui
local arc = require("ge/extensions/beamnglfun/arc")
local max, pi, cos, sin, random = math.max, math.pi, math.cos, math.sin, math.random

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
local EXPLOSION_PLANET_RADIUS = 5
local EXPLOSION_PLANET_MASS = -3e13 -- negative mass repels, same scale as core_funstuff.explodeVehicle
local EXPLOSION_DEPTH = 0.8        -- m below the vehicle floor
local EXPLOSION_DURATION = 0.2     -- s of simulated time

-- Actions that the Keys page can rebind, in display order.
local BINDABLE_ACTIONS = {
  {action = "beamnglfun_toggleMenu", label = "Toggle menu"},
  {action = "beamnglfun_flyUp", label = "Fly up"},
  {action = "beamnglfun_flyDown", label = "Fly down"},
}

local isWindowOpen = im.BoolPtr(false)

local NEUTRAL_STATE = {invincible = false, power = 1, grip = 1, ghost = false, infiniteFuel = false, fly = false, flySpeed = 30}
local carState = deepcopy(NEUTRAL_STATE)
local carFlags = {
  invincible = im.BoolPtr(false),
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

local filterText = im.ArrayChar(FILTER_LENGTH, "")
local appliedFilter
local isReplacing = im.BoolPtr(false)
local models               -- sorted array of {key, label, search}, built on first use of the spawn page
local filteredModels = {}
local selectedModelKey
local selectedConfigs = {} -- sorted array of {key, label} for selectedModelKey

local nameCacheKey, nameCacheValue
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
  veh:queueLuaCommand("extensions.load('beamnglfun_car') beamnglfun_car.setState(" .. serialize(state) .. ")")
end

local function updateCarState(key, newValue)
  carState[key] = newValue
  local veh = getPlayerVehicle(0)
  if veh then pushCarState(veh, carState) end
end

local function getVehicleLabel(veh)
  local cacheKey = veh:getId() .. veh.partConfig
  if cacheKey == nameCacheKey then return nameCacheValue end
  local model = core_vehicles.getModel(veh.JBeam)
  local label = veh.JBeam
  if model.model then
    label = (model.model.Brand and (model.model.Brand .. " ") or "") .. (model.model.Name or veh.JBeam)
    local configKey = string.match(veh.partConfig, "([^/]+)%.pc$")
    local config = configKey and model.configs and model.configs[configKey]
    if config and config.Name then label = label .. " - " .. config.Name end
  end
  nameCacheKey, nameCacheValue = cacheKey, label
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

-- mode: an ai.lua mode such as "chase", "flee", or "disabled". The player is the target.
local function setOthersAiMode(mode)
  local command = string.format("ai.setMode(%q) ai.setTargetObjectID(%d)", mode, be:getPlayerVehicleID(0))
  forEachOtherVehicle(function(veh) veh:queueLuaCommand(command) end)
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
    arc.text(getVehicleLabel(veh))
    arc.text(string.format("%.0f km/h   top %.0f km/h   0-100 %s   altitude %.0f m   damage %.0f",
      (speed or 0) * MS_TO_KMH, topSpeed * MS_TO_KMH,
      lastZeroToHundred and string.format("%.2f s", lastZeroToHundred) or "-",
      z, mapObject and mapObject.damage or 0))
  else
    arc.text("No vehicle")
  end
  arc.text(string.format("%d vehicles   gravity %.2f m/s2   sim speed %.2fx",
    be:getObjectCount(), core_environment.getGravity() or 0, simTimeAuthority.get()), true)
end

-- Draws a slider that sends its value only when the user releases it.
local function drawSlider(label, valuePtr, minValue, maxValue, format, onRelease)
  local _, released = arc.slider(label, valuePtr, minValue, maxValue, format)
  if released then onRelease(valuePtr[0]) end
end

local function drawCarCheckbox(label, key)
  if arc.toggle(label, carFlags[key]) then updateCarState(key, carFlags[key][0]) end
end

local function drawCarPage()
  arc.card("Actions", function()
    if arc.button("Repair") then repairPlayer() end
    arc.sameLine()
    if arc.button("Drop at camera") then commands.dropPlayerAtCamera(0) end
  end)

  arc.card("Modifiers", function()
    drawCarCheckbox("Invincible", "invincible")
    drawCarCheckbox("Ghost (no collisions)", "ghost")
    drawCarCheckbox("Infinite fuel", "infiniteFuel")
    drawCarCheckbox("Fly", "fly")
    if carFlags.fly[0] then
      arc.text("Throttle/brake: forward/back, steer: turn, fly up/down keys: climb/descend", true)
    end
    drawSlider("Fly speed (m/s)", flySpeedValue, FLY_SPEED_MIN, FLY_SPEED_MAX, "%.0f", function(speed) updateCarState("flySpeed", speed) end)
    drawSlider("Power", powerValue, POWER_MIN, POWER_MAX, "x%.2f", function(scale) updateCarState("power", scale) end)
    drawSlider("Grip", gripValue, GRIP_MIN, GRIP_MAX, "x%.2f", function(scale) updateCarState("grip", scale) end)
    if arc.button("Stock power and grip") then
      powerValue[0], gripValue[0] = 1, 1
      carState.power, carState.grip = 1, 1
      local veh = getPlayerVehicle(0)
      if veh then pushCarState(veh, carState) end
    end
  end)

  arc.card("Fun stuff", function()
    if arc.button("Boost") then core_funstuff.boost() end
    arc.sameLine()
    if arc.button("Launch") then core_funstuff.flingUpward() end
    arc.sameLine()
    if arc.button("Force field") then core_funstuff.toggleForceField() end
    if arc.button("Ignite") then core_funstuff.igniteVehicle() end
    arc.sameLine()
    if arc.button("Extinguish") then core_funstuff.extinguishVehicle() end
    arc.sameLine()
    if arc.button("Explode me") then core_funstuff.explodeVehicle() end
  end)
end

local function drawWorldPage()
  arc.card("Other vehicles", function()
    if arc.button("Teleport all to me") then teleportOthersToPlayer() end
    arc.sameLine()
    if arc.button("Explode") then explodeOthers() end
    arc.sameLine()
    if arc.button("Fling") then flingOthers() end
    arc.sameLine()
    if arc.button("Delete") then core_vehicles.removeAllExceptCurrent() end
    if arc.button("AI: chase me") then setOthersAiMode("chase") end
    arc.sameLine()
    if arc.button("AI: flee") then setOthersAiMode("flee") end
    arc.sameLine()
    if arc.button("AI: stop") then setOthersAiMode("disabled") end
  end)

  arc.card("Gravity", function()
    drawSlider("Gravity (m/s2)", gravityValue, GRAVITY_MIN, GRAVITY_MAX, "%.2f", setGravity)
    if arc.button("Earth") then setGravity(EARTH_GRAVITY) end
    arc.sameLine()
    if arc.button("Moon") then setGravity(MOON_GRAVITY) end
    arc.sameLine()
    if arc.button("Zero") then setGravity(0) end
  end)

  arc.card("Simulation", function()
    drawSlider("Sim speed", simSpeedValue, SIM_SPEED_MIN, SIM_SPEED_MAX, "%.2fx", setSimSpeed)
    if arc.button("Real time") then setSimSpeed(1) end
  end)

  arc.card("Time of day", function()
    drawSlider("Time of day (h)", timeOfDayValue, 0, 24, "%.1f", setTimeOfDayHours)
    if arc.button("Noon") then setTimeOfDayHours(12) end
    arc.sameLine()
    if arc.button("Midnight") then setTimeOfDayHours(0) end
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
    arc.text("Other devices: Options > Controls > Bindings, entries named \"beam.ng(l) fun: ...\".", true)
  end)
end

local PAGES = {
  {id = "car", label = "Car", draw = drawCarPage},
  {id = "world", label = "World", draw = drawWorldPage},
  {id = "spawn", label = "Spawn", draw = drawSpawnPage},
  {id = "keys", label = "Keys", draw = drawKeysPage},
}
local currentPage = PAGES[1].id

local function drawMenu(speed)
  local shownPage, visible
  shownPage, visible, currentPage = arc.sidebar(PAGES, currentPage)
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

local function onUpdate(_, dtSim)
  local speed = updatePerformance(dtSim)
  if not isWindowOpen[0] then return end
  -- arc.window closes every scope a failed draw left open before the error reaches drawGuarded.
  drawGuarded(arc.window, WINDOW_TITLE, isWindowOpen, drawMenu, speed)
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

local function onExtensionUnloaded()
  local veh = getPlayerVehicle(0)
  if veh and isCarStateModified() then pushCarState(veh, NEUTRAL_STATE) end
end

M.toggle = toggle
M.onUpdate = onUpdate
M.onVehicleSwitched = onVehicleSwitched
M.onVehicleSpawned = onVehicleSpawned
M.onExtensionUnloaded = onExtensionUnloaded

return M
