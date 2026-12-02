-- Run from the repo root: luajit tests/menu_spec.lua
package.path = './?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local game = require('tests.game_stub')

local MENU_PATH = './mod/lua/ge/extensions/beamnglfun/menu.lua'
local TABS = { 'Car', 'Drive', 'World', 'Spawn', 'Keys' }

local failures = 0
local function case(name, fn)
  mock.install()
  game.install()
  local ok, err = pcall(fn)
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function near(a, b, msg) if math.abs(a - b) > 1e-6 then error((msg or 'near') .. ': expected ' .. b .. ', got ' .. a, 2) end end
local function balanced() local ok, what = mock.balanced() if not ok then error('unbalanced ' .. what, 2) end end

-- Fresh menu per case so module state never leaks between cases.
local function openMenu()
  local menu = dofile(MENU_PATH)
  menu.toggle()
  return menu
end

local function frame(menu, tab, dtSim)
  mock.scriptLabel('BeginTabItem', tab, true)
  menu.onUpdate(1 / 60, dtSim or 1 / 60)
end

-- Evaluates the state table that pushCarState serialized into the last queued command.
local function lastPushedState(veh)
  local cmd = veh.queued[#veh.queued]
  assert(cmd, 'no command queued on vehicle ' .. veh.id)
  local literal = cmd:match('setState%((.*)%)$')
  assert(literal, 'last command is not a setState call: ' .. cmd)
  return loadstring('return ' .. literal)()
end

case('every tab draws with balanced scopes and only known imgui calls', function()
  local menu = openMenu()
  for _, tab in ipairs(TABS) do
    mock.reset()
    frame(menu, tab)
    balanced()
    eq(mock.counts.EndTabItem, 1, tab .. ' EndTabItem calls')
  end
end)

case('closed menu draws nothing', function()
  local menu = dofile(MENU_PATH)
  menu.onUpdate(1 / 60, 1 / 60)
  eq(mock.counts.Begin, nil, 'Begin calls')
end)

case('checking Invincible pushes the state to the player vehicle', function()
  local menu = openMenu()
  mock.scriptLabel('Checkbox', 'Invincible', mock.flip)
  frame(menu, 'Car')
  local state = lastPushedState(game.player)
  eq(state.invincible, true, 'invincible')
  eq(state.power, 1, 'power untouched')
end)

case('modifiers move to the new vehicle on switch and the old one goes back to stock', function()
  local menu = openMenu()
  local other = game.addVehicle(2)
  mock.scriptLabel('Checkbox', 'Ghost (no collisions)', mock.flip)
  frame(menu, 'Car')
  local old = game.player
  game.switchPlayer(2)
  menu.onVehicleSwitched(1, 2, 0)
  eq(lastPushedState(old).ghost, false, 'old vehicle ghost')
  eq(lastPushedState(other).ghost, true, 'new vehicle ghost')
end)

case('switching with stock modifiers queues nothing', function()
  local menu = openMenu()
  local other = game.addVehicle(2)
  mock.scriptLabel('Checkbox', 'Trick points', mock.flip)
  frame(menu, 'Car')
  table.clear(game.player.queued)
  menu.onVehicleSwitched(1, 2, 0)
  eq(#game.player.queued + #other.queued, 0, 'queued commands')
end)

case('teleport all places others on a ring facing the player', function()
  local menu = openMenu()
  for id = 2, 5 do game.addVehicle(id) end
  game.player.pos = { x = 100, y = 50, z = 10 }
  mock.scriptLabel('Button', 'Teleport all to me', true)
  frame(menu, 'World')
  local placed = 0
  for _, entry in ipairs(game.log) do
    if entry.name == 'safeTeleport' then
      placed = placed + 1
      local veh, pos, rot, _, _, removeTraffic = unpack(entry.args, 1, 6)
      local offset = pos - vec3(game.player.pos)
      if offset:length() < 10 - 1e-6 then error('vehicle ' .. veh.id .. ' closer than the minimum radius') end
      near(rot.dir:dot(offset:normalized()), -1, 'vehicle ' .. veh.id .. ' faces the player')
      eq(removeTraffic, false, 'traffic is not cleared')
    end
  end
  eq(placed, 4, 'teleported vehicles')
end)

case('AI chase targets the player on every other vehicle', function()
  local menu = openMenu()
  local other = game.addVehicle(2)
  mock.scriptLabel('Button', 'AI: chase me', true)
  frame(menu, 'World')
  eq(other.queued[1], 'ai.setMode("chase") ai.setTargetObjectID(1)', 'queued AI command')
  eq(#game.player.queued, 0, 'player AI untouched')
end)

case('time of day hours map to the engine fraction where 0 is noon', function()
  local menu = openMenu()
  mock.scriptLabel('Button', 'Midnight', true)
  frame(menu, 'World')
  near(game.timeOfDay.time, 0.5, 'midnight')
  mock.scriptLabel('Button', 'Noon', true)
  frame(menu, 'World')
  near(game.timeOfDay.time, 0, 'noon')
end)

case('spawn list filters models and a config click spawns it', function()
  local menu = openMenu()
  mock.script('InputText', function(_, buffer) ffi.copy(buffer, 'etk') return true end)
  frame(menu, 'Spawn')
  mock.reset()
  frame(menu, 'Spawn')
  local listed = {}
  for _, c in ipairs(mock.calls) do if c.name == 'Selectable1' then listed[#listed + 1] = c.args[1] end end
  eq(#listed, 1, 'filtered model rows')
  eq(listed[1], 'ETK 800 Series##etk800', 'model row label')
  mock.scriptLabel('Selectable1', 'ETK 800 Series##etk800', true)
  frame(menu, 'Spawn')
  mock.scriptLabel('Selectable1', 'D10##d10', true)
  frame(menu, 'Spawn')
  local spawned = game.find('spawnNewVehicle')
  assert(spawned, 'spawnNewVehicle was not called')
  eq(spawned.args[1], 'etk800', 'spawned model')
  eq(spawned.args[2].config, 'd10', 'spawned config')
end)

case('Change captures the next key with modifiers and saves only that binding', function()
  local menu = openMenu()
  mock.scriptLabel('Button', 'Change##beamnglfun_toggleMenu', true)
  frame(menu, 'Keys')
  mock.press('Key_F12', { KeyCtrl = true, KeyShift = true })
  frame(menu, 'Keys')
  local saved = game.find('saveBindingsToDisk')
  assert(saved, 'bindings were not saved')
  local byAction = {}
  for _, b in ipairs(saved.args[1].bindings) do
    byAction[b.action] = byAction[b.action] or {}
    table.insert(byAction[b.action], b.control)
  end
  eq(#byAction.beamnglfun_toggleMenu, 1, 'toggle bindings')
  eq(byAction.beamnglfun_toggleMenu[1], 'ctrl shift f12', 'new control')
  eq(byAction.parkingbrake[1], 'space', 'unrelated binding kept')
  eq(byAction.beamnglfun_flyUp[1], 'pageup', 'other mod binding kept')
  eq(game.keyboard.bindings[1].control, 'shift f1', 'live bindings are not mutated')
end)

case('Escape cancels a key capture without saving', function()
  local menu = openMenu()
  mock.scriptLabel('Button', 'Change##beamnglfun_flyUp', true)
  frame(menu, 'Keys')
  mock.press('Key_Escape')
  frame(menu, 'Keys')
  eq(game.find('saveBindingsToDisk'), nil, 'save call')
end)

case('a draw error closes the menu, logs once, and keeps scopes balanced', function()
  local menu = openMenu()
  local errors = 0
  _G.log = function(level) if level == 'E' then errors = errors + 1 end end
  core_vehicles.removeAllExceptCurrent = nil
  mock.scriptLabel('Button', 'Delete', true)
  frame(menu, 'World')
  balanced()
  eq(errors, 1, 'logged errors')
  mock.reset()
  frame(menu, 'World')
  eq(mock.counts.Begin, nil, 'Begin calls after closing')
  eq(errors, 1, 'logged errors after the next frame')
end)

case('0-100 timer measures from standstill to 100 km/h', function()
  local menu = dofile(MENU_PATH)
  local dt = 0.1
  local accel = 10 -- m/s^2, reaches 100 km/h after about 2.78 s
  local speed = 0
  for _ = 1, 40 do
    game.player.vel = { x = speed, y = 0, z = 0 }
    menu.onUpdate(dt, dt)
    speed = speed + accel * dt
  end
  menu.toggle()
  frame(menu, 'Car')
  local info
  for _, c in ipairs(mock.calls) do
    if c.name == 'TextUnformatted' and c.args[1]:find('0%-100') then info = c.args[1] end
  end
  assert(info, 'info line not drawn')
  local seconds = tonumber(info:match('0%-100 ([%d.]+) s'))
  assert(seconds, 'no 0-100 time in: ' .. info)
  if seconds < 2.7 or seconds > 2.9 then error('0-100 time out of range: ' .. seconds) end
end)

case('trick points are on by default and pushed when the menu loads', function()
  local menu = dofile(MENU_PATH)
  menu.onExtensionLoaded()
  eq(lastPushedState(game.player).tricks, true, 'tricks')
end)

case('invisible hides every mesh of the player vehicle and switching restores the old one', function()
  local menu = openMenu()
  game.addVehicle(2)
  mock.scriptLabel('Checkbox', 'Invisible', mock.flip)
  frame(menu, 'Car')
  eq(game.player.alpha, 0, 'alpha')
  eq(game.player.alphaMesh, '', 'all meshes')
  local old = game.player
  game.switchPlayer(2)
  menu.onVehicleSwitched(1, 2, 0)
  eq(old.alpha, 1, 'old vehicle visible again')
  eq(game.player.alpha, 0, 'new vehicle hidden')
end)

case('follow target engages the AI with the picked vehicle and watches for takeover', function()
  local menu = openMenu()
  game.addVehicle(2)
  mock.scriptLabel('Button', 'Follow target', true)
  frame(menu, 'Drive')
  eq(#game.player.queued, 0, 'nothing sent without a target')
  mock.scriptLabel('Selectable1', 'Gavril D-Series - D10  0 m##target2', true)
  frame(menu, 'Drive')
  mock.scriptLabel('Button', 'Follow target', true)
  frame(menu, 'Drive')
  local cmd = game.player.queued[#game.player.queued]
  assert(cmd:find('ai.setMode("follow") ai.setTargetObjectID(2)', 1, true), cmd)
  assert(cmd:find('watchTakeover(true)', 1, true), cmd)
  menu.onAutopilotReleased(1, 'driver')
  menu.toggleAutopilot()
  assert(game.player.queued[#game.player.queued]:find('setMode("follow")', 1, true), 'toggle resumes the last mode')
  menu.toggleAutopilot()
  assert(game.player.queued[#game.player.queued]:find("ai.setMode('disabled')", 1, true), 'toggle stops')
end)

case('drive to camera targets the road node nearest the camera', function()
  local menu = openMenu()
  mock.scriptLabel('Button', 'Drive to camera', true)
  frame(menu, 'Drive')
  local cmd = game.player.queued[#game.player.queued]
  assert(cmd:find("ai.setState({mode = 'manual'}) ai.setTarget(\"n2\")", 1, true), cmd)
end)

case('a recorded track that ends near its start races as a loop with laps', function()
  local menu = openMenu()
  mock.scriptLabel('Button', 'Record track', true)
  frame(menu, 'Drive')
  for _, p in ipairs({ { 0, 0 }, { 20, 0 }, { 20, 20 }, { 0, 20 }, { 5, 3 } }) do
    game.player.pos = { x = p[1], y = p[2], z = 0 }
    menu.onUpdate(1 / 60, 1 / 60)
  end
  mock.scriptLabel('Button', 'Stop recording', true)
  frame(menu, 'Drive')
  mock.scriptLabel('Button', 'Race track', true)
  frame(menu, 'Drive')
  local cmd = game.player.queued[#game.player.queued]
  local literal = cmd:match('^ai%.driveUsingPath%((.-)%) extensions')
  assert(literal, cmd)
  local options = loadstring('return ' .. literal)()
  eq(#options.script, 6, 'points including the closing point')
  eq(options.script[6].x, options.script[1].x, 'loop closed')
  eq(options.noOfLaps, 3, 'laps')
end)

case('ESP draws a 12-edge box and a label for each other vehicle in range', function()
  local menu = openMenu()
  local near = game.addVehicle(2)
  near.pos = { x = 30, y = 0, z = 0 }
  local far = game.addVehicle(3)
  far.pos = { x = 5000, y = 0, z = 0 }
  menu.toggleEsp()
  menu.onUpdate(1 / 60, 1 / 60)
  local lines, texts = 0, {}
  for _, entry in ipairs(game.log) do
    if entry.name == 'drawLine' then lines = lines + 1 end
    if entry.name == 'drawText' then texts[#texts + 1] = entry.args[2] end
  end
  eq(lines, 12, 'box edges')
  eq(#texts, 1, 'labels')
  assert(texts[1]:find('30 m', 1, true), texts[1])
end)

case('a landed trick adds points and plays the sound; a bail adds nothing', function()
  local menu = openMenu()
  game.files['/art/sound/beamnglfun/thps.ogg'] = true
  menu.onTrick('Air 1.0 s + 360 Spin x2', 600, true, true)
  menu.onTrick('Air 2.0 s', 200, true, false)
  assert(game.find('playOnce'), 'sound played')
  local plays = 0
  for _, entry in ipairs(game.log) do if entry.name == 'playOnce' then plays = plays + 1 end end
  eq(plays, 1, 'sound only on the landing')
  mock.reset()
  frame(menu, 'Car')
  local info
  for _, c in ipairs(mock.calls) do
    if c.name == 'TextUnformatted' and c.args[1]:find('Trick score') then info = c.args[1] end
  end
  assert(info and info:find('Trick score 600', 1, true) and info:find('Bail!', 1, true), tostring(info))
end)

if failures > 0 then os.exit(1) end
