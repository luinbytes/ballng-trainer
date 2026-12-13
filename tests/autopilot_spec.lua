-- Run from the repo root: luajit tests/autopilot_spec.lua
-- Module-level cases. Menu-driven flows (police, stuck recovery, BeamNG.Earth) are in menu_spec.lua.
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local game = require('tests.game_stub')

local failures = 0
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function has(text, part) if not text:find(part, 1, true) then error('missing ' .. part .. ' in: ' .. text, 2) end end
local function case(name, fn)
  game.install()
  _G.gameplay_traffic, _G.beamngEarth_api = nil, nil
  package.loaded['beamngEarth/gps'] = nil
  for _, m in ipairs({ 'autopilot', 'earth' }) do package.loaded['ge/extensions/beamnglfun/' .. m] = nil end
  local ok, err = pcall(fn, require('ge/extensions/beamnglfun/autopilot'))
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end

local function lastQueued() return game.player.queued[#game.player.queued] or '' end

-- A road n1 to n2 posted at limit m/s.
local function installRoad(limit)
  _G.map.getMap = function()
    return { nodes = {
      n1 = { pos = vec3(0, 0, 0), links = { n2 = { speedLimit = limit } } },
      n2 = { pos = vec3(500, 0, 0), links = {} },
    } }
  end
end

local function runFor(autopilot, seconds)
  for _ = 1, math.ceil(seconds / 0.5) do autopilot.update(0.5, 0.5) end
end

case('the settings command covers aggression, cars, awareness, lane, and speed', function(autopilot)
  local s = autopilot.settings
  eq(autopilot.settingsCommand(false), 'ai.setAggression(0.500000) ai.setAvoidCars("on") '
    .. 'ai.setParameters({awarenessForceCoef = 0.500000}) ai.setRacing(true) ai.driveInLane("on") ai.setSpeedMode(\'legal\')', 'defaults')
  eq(autopilot.settingsCommand(true), 'ai.setAggression(0.500000) ai.setAvoidCars("on") '
    .. 'ai.setParameters({awarenessForceCoef = 0.500000}) ai.setRacing(true)', 'traffic keeps its own lane and speed rules')
  s.followPostedLimits, s.speedLimitKmh, s.avoidCars = false, 90, false
  has(autopilot.settingsCommand(false), 'awarenessForceCoef = 0.250000')
  has(autopilot.settingsCommand(false), "ai.setSpeedMode('limit') ai.setSpeed(25.000000)")
  s.speedLimitKmh = 0
  has(autopilot.settingsCommand(false), "ai.setSpeedMode('off')")
end)

case('the posted limit comes from the road edge under the car, either direction', function(autopilot)
  installRoad(80 / 3.6)
  eq(autopilot.postedLimit(vec3(10, 0, 0)), 80 / 3.6, 'n1 to n2')
  _G.map.findClosestRoad = function() return 'n2', 'n1', 2 end
  eq(autopilot.postedLimit(vec3(10, 0, 0)), 80 / 3.6, 'n2 to n1 uses the reverse link')
  installRoad(math.huge)
  eq(autopilot.postedLimit(vec3(10, 0, 0)), nil, 'no limit on the edge')
  _G.map.findClosestRoad = function() return nil end
  eq(autopilot.postedLimit(vec3(10, 0, 0)), nil, 'off the road')
end)

case('a percentage of the posted limit drives the speed controller, capped and resent only on change', function(autopilot)
  installRoad(80 / 3.6)
  game.player.vel = vec3(20, 0, 0)
  autopilot.settings.limitPercent = 110
  autopilot.engage('Roam', function() return 'ai.setMode(\'random\')' end)
  runFor(autopilot, 0.5)
  eq(lastQueued(), string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", 88 / 3.6), '10 % over 80 km/h')
  local count = #game.player.queued
  runFor(autopilot, 2)
  eq(#game.player.queued, count, 'unchanged target is not resent')
  autopilot.settings.speedLimitKmh = 50
  autopilot.applySettings()
  runFor(autopilot, 0.5)
  eq(lastQueued(), string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", 50 / 3.6), 'the cap wins')
  autopilot.settings.speedLimitKmh, autopilot.settings.limitPercent = 0, 300
  autopilot.applySettings()
  runFor(autopilot, 0.5)
  eq(lastQueued(), string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", 240 / 3.6), 'triple the posted limit')
end)

case('engage reports a missing vehicle or a build reason, and toggle resumes the last mode', function(autopilot)
  autopilot.engage('Drive', function() return nil, 'No road near the destination.' end)
  eq(select(3, autopilot.state()), 'No road near the destination.', 'reason')
  eq(autopilot.canResume(), false, 'nothing to resume')
  autopilot.engage('Roam', function() return "ai.setMode('random')" end)
  has(lastQueued(), "ai.setMode('random') extensions.load('beamnglfun_car') beamnglfun_car.watchTakeover(true)")
  autopilot.toggle()
  has(lastQueued(), "ai.setMode('disabled')")
  eq(autopilot.canResume(), true, 'resumable')
  autopilot.toggle()
  has(lastQueued(), "ai.setMode('random')")
  autopilot.onReleased(1, 'driver')
  eq(select(3, autopilot.state()), 'You took control.', 'driver takeover')
  game.player = nil
  autopilot.engage('Roam', function() return 'x' end)
  eq(select(3, autopilot.state()), 'No vehicle.', 'no vehicle')
end)

case('only a successful change of car stops the previous AI and its takeover watch', function(autopilot)
  local old = game.player
  local function roam() return "ai.setMode('random')" end
  autopilot.engage('Roam', roam)
  autopilot.engage('Roam', roam)
  eq(#old.queued, 2, 'same car keeps driving')

  game.addVehicle(2)
  game.switchPlayer(2)
  autopilot.engage('Drive', function() return nil, 'No route.' end)
  eq(#old.queued, 2, 'failed build leaves the previous car alone')
  eq(autopilot.state(), 'Roam')
  autopilot.engage('Roam', roam)
  eq(old.queued[3], "ai.setMode('disabled') if beamnglfun_car then beamnglfun_car.watchTakeover(false) end")
  has(lastQueued(), 'watchTakeover(true)')
end)

case('an autodrive started on the BeamNG.Earth map is adopted and its paths get the menu settings', function(autopilot)
  local isAutodriving = false
  _G.beamngEarth_api = { version = function() return 1 end, has = function() return true end,
    inWorld = function() return true end, gps = function() return { remaining = 1 } end }
  local gps = {}
  function gps.setAutodrive(isOn) isAutodriving = isOn end
  function gps.autodrive() return isAutodriving end
  function gps.aiCommand(ids) return 'drive(' .. table.concat(ids or {}, ',') .. ')' end
  package.loaded['beamngEarth/gps'] = gps
  game.player.vel = vec3(20, 0, 0)
  runFor(autopilot, 0.5)
  eq(autopilot.state(), nil, 'idle while Earth is off')
  isAutodriving = true
  runFor(autopilot, 0.5)
  eq(autopilot.state(), 'GPS autodrive', 'adopted')
  has(lastQueued(), 'watchTakeover(true, true)')
  has(gps.aiCommand({ 'a', 'b' }), 'drive(a,b) ai.setAggression(0.500000)')
  autopilot.settings.takeOverEarth = false
  autopilot.shutdown()
  eq(gps.aiCommand({ 'a' }), 'drive(a)', 'shutdown restores the path command')
  eq(isAutodriving, false, 'and stops the autodrive')
end)

case('each new BeamNG.Earth path part keeps the speed controller speed instead of the plain posted limit', function(autopilot)
  installRoad(80 / 3.6)
  local isAutodriving = false
  _G.beamngEarth_api = { version = function() return 1 end, has = function() return true end,
    inWorld = function() return true end, gps = function() return { remaining = 1 } end }
  local gps = {}
  function gps.setAutodrive(isOn) isAutodriving = isOn end
  function gps.autodrive() return isAutodriving end
  function gps.aiCommand(ids) return 'drive(' .. table.concat(ids or {}, ',') .. ')' end
  package.loaded['beamngEarth/gps'] = gps
  game.player.vel = vec3(30, 0, 0)
  autopilot.settings.limitPercent = 150
  autopilot.engage('GPS route', autopilot.buildEarthDrive, 'earth')
  runFor(autopilot, 0.5)
  local limit = string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", 120 / 3.6)
  eq(lastQueued(), limit, 'controller speed sent')
  local count = #game.player.queued
  for part = 1, 5 do
    local command = gps.aiCommand({ 'n' .. part, 'n' .. (part + 1) })
    eq(command:sub(-#limit), limit, 'path part ' .. part .. ' ends with the controller speed: ' .. command)
    runFor(autopilot, 0.5)
  end
  eq(#game.player.queued, count, 'no speed resend after the handoffs')
  autopilot.settings.limitPercent = 100
  autopilot.applySettings()
  local plain = gps.aiCommand({ 'n9', 'n10' })
  eq(plain:sub(-#"ai.setSpeedMode('legal')"), "ai.setSpeedMode('legal')", 'plain posted limits keep the legal mode')
  autopilot.shutdown()
end)

if failures > 0 then os.exit(1) end
