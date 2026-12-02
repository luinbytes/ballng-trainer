-- Run from the repo root: luajit tests/menu_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local game = require('tests.game_stub')

local MENU_PATH = './mod/lua/ge/extensions/beamnglfun/menu.lua'
local PAGES = { 'Car', 'World', 'Spawn', 'Keys' }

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

-- Clicks the sidebar row of `page` (when given) and draws one frame.
local function frame(menu, page, dtSim)
  if page then mock.scriptLabel('Selectable1', page, true) end
  menu.onUpdate(1 / 60, dtSim or 1 / 60)
end

local function selectPage(menu, page)
  frame(menu, page)
  mock.reset()
end

-- Fresh menu per case so module state never leaks between cases.
local function openMenu(page)
  local menu = dofile(MENU_PATH)
  menu.toggle()
  if page then selectPage(menu, page) end
  return menu
end

local function firstIndex(name, from, pred)
  for i = from or 1, #mock.calls do
    local c = mock.calls[i]
    if c.name == name and (not pred or pred(c)) then return i end
  end
end

-- The page header is the first text drawn in the content region.
local function drawnPage()
  local inner = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_content_inner' end)
  local header = inner and firstIndex('TextUnformatted', inner)
  return header and mock.calls[header].args[1]
end

local function cardTitles()
  local titles = {}
  for _, c in ipairs(mock.calls) do if c.name == 'TextColored' then titles[#titles + 1] = c.args[3] end end
  return table.concat(titles, ', ')
end

local function texts()
  local list = {}
  for _, c in ipairs(mock.calls) do if c.name == 'TextUnformatted' then list[#list + 1] = c.args[1] end end
  return list
end

local function countErrors()
  local errors = { n = 0 }
  _G.log = function(level, _, message)
    if level == 'E' then errors.n, errors.last = errors.n + 1, message end
  end
  return errors
end

-- Evaluates the state table that pushCarState serialized into the last queued command.
local function lastPushedState(veh)
  local cmd = veh.queued[#veh.queued]
  assert(cmd, 'no command queued on vehicle ' .. veh.id)
  local literal = cmd:match('setState%((.*)%)$')
  assert(literal, 'last command is not a setState call: ' .. cmd)
  return loadstring('return ' .. literal)()
end

case('every page draws with balanced scopes, its header, and the Live card', function()
  local menu = openMenu()
  local cards = {
    Car = 'Live, Actions, Modifiers, Fun stuff',
    World = 'Live, Other vehicles, Gravity, Simulation, Time of day',
    Spawn = 'Live, Filter, Vehicles',
    Keys = 'Live, Bindings',
  }
  for _, page in ipairs(PAGES) do
    selectPage(menu, page)
    frame(menu)
    balanced()
    eq(drawnPage(), page, 'header')
    eq(cardTitles(), cards[page], page .. ' cards')
    eq(mock.counts.Begin, 1, page .. ' one window')
  end
end)

case('the Live card shows vehicle info on every page, or No vehicle', function()
  local menu = openMenu()
  for _, page in ipairs(PAGES) do
    selectPage(menu, page)
    frame(menu)
    local lines = texts()
    eq(lines[2], 'Gavril D-Series - D10', page .. ' vehicle label')
    assert(lines[3]:find('km/h   top'), page .. ' speed line: ' .. lines[3])
    assert(lines[4]:find('vehicles   gravity'), page .. ' world line: ' .. lines[4])
  end
  game.player = nil
  mock.reset()
  frame(menu, 'Car')
  eq(texts()[2], 'No vehicle')
end)

case('page selection persists across frames and across close and open', function()
  local menu = openMenu()
  frame(menu)
  eq(drawnPage(), 'Car', 'default page')
  frame(menu, 'Spawn')
  mock.reset()
  frame(menu)
  eq(drawnPage(), 'Spawn', 'next frame')
  menu.toggle()
  mock.reset()
  frame(menu)
  eq(mock.counts.Begin, nil, 'closed')
  menu.toggle()
  frame(menu)
  eq(drawnPage(), 'Spawn', 'after reopening')
end)

case('closing the window with its close button keeps it closed', function()
  local menu = openMenu()
  mock.script('Begin', function(_, open) open[0] = false return true end)
  frame(menu)
  balanced()
  mock.reset()
  frame(menu)
  eq(mock.counts.Begin, nil, 'Begin calls after closing')
end)

case('closed menu draws nothing', function()
  local menu = dofile(MENU_PATH)
  menu.onUpdate(1 / 60, 1 / 60)
  eq(mock.counts.Begin, nil, 'Begin calls')
end)

case('checking Invincible pushes the state to the player vehicle', function()
  local menu = openMenu()
  mock.scriptLabel('Checkbox', '##Invincible', mock.flip)
  frame(menu, 'Car')
  local state = lastPushedState(game.player)
  eq(state.invincible, true, 'invincible')
  eq(state.power, 1, 'power untouched')
end)

case('modifiers move to the new vehicle on switch and the old one goes back to stock', function()
  local menu = openMenu()
  local other = game.addVehicle(2)
  mock.scriptLabel('Checkbox', '##Ghost (no collisions)', mock.flip)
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
  menu.onVehicleSwitched(1, 2, 0)
  eq(#game.player.queued + #other.queued, 0, 'queued commands')
end)

case('teleport all places others on a ring facing the player', function()
  local menu = openMenu('World')
  for id = 2, 5 do game.addVehicle(id) end
  game.player.pos = { x = 100, y = 50, z = 10 }
  mock.scriptLabel('Button', 'Teleport all to me', true)
  frame(menu)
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
  local menu = openMenu('World')
  local other = game.addVehicle(2)
  mock.scriptLabel('Button', 'AI: chase me', true)
  frame(menu)
  eq(other.queued[1], 'ai.setMode("chase") ai.setTargetObjectID(1)', 'queued AI command')
  eq(#game.player.queued, 0, 'player AI untouched')
end)

case('time of day hours map to the engine fraction where 0 is noon', function()
  local menu = openMenu('World')
  mock.scriptLabel('Button', 'Midnight', true)
  frame(menu)
  near(game.timeOfDay.time, 0.5, 'midnight')
  mock.scriptLabel('Button', 'Noon', true)
  frame(menu)
  near(game.timeOfDay.time, 0, 'noon')
end)

case('spawn list filters models and a config click spawns it', function()
  local menu = openMenu('Spawn')
  local function rows(child)
    local listed = {}
    for _, c in ipairs(mock.calls) do
      if c.name == 'Selectable1' and c.child == child then listed[#listed + 1] = c.args[1] end
    end
    return table.concat(listed, ', ')
  end
  mock.script('InputText', function(_, buffer) ffi.copy(buffer, 'etk') return true end)
  frame(menu)
  eq(rows('models'), 'ETK 800 Series##etk800', 'filtered model rows')
  eq(rows('configs'), '', 'config rows before model selection')
  mock.reset()
  mock.scriptLabel('Selectable1', 'ETK 800 Series##etk800', true)
  frame(menu)
  eq(rows('configs'), 'D10##d10, D15##d15', 'config rows after model selection')
  mock.scriptLabel('Selectable1', 'D10##d10', true)
  frame(menu)
  local spawned = game.find('spawnNewVehicle')
  assert(spawned, 'spawnNewVehicle was not called')
  eq(spawned.args[1], 'etk800', 'spawned model')
  eq(spawned.args[2].config, 'd10', 'spawned config')
end)

case('Change captures the next key with modifiers and saves only that binding', function()
  local menu = openMenu('Keys')
  mock.scriptLabel('Button', 'Change###beamnglfun_toggleMenu', true)
  frame(menu)
  mock.press('Key_F12', { KeyCtrl = true, KeyShift = true })
  frame(menu)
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
  local menu = openMenu('Keys')
  mock.scriptLabel('Button', 'Change###beamnglfun_flyUp', true)
  frame(menu)
  mock.press('Key_Escape')
  frame(menu)
  eq(game.find('saveBindingsToDisk'), nil, 'save call')
  eq(mock.counts.IsKeyPressed > 0, true, 'capture read the key')
end)

for _, name in ipairs({ 'Begin', 'PopStyleVar', 'EndChild' }) do
  case(name .. ' error closes the menu, logs once, and releases scopes and styles', function()
    local menu = openMenu()
    local errors = countErrors()
    if name == 'EndChild' then mock.script('EndChild', function() end) end -- sidebar
    mock.script(name, function() error('injected ' .. name) end)
    frame(menu)
    local pushed = string.format('%d colors, %d vars', #mock.style.color, #mock.style.var)
    eq(pushed, '0 colors, 0 vars', 'styles still pushed')
    eq(errors.n, 1, 'logged errors')
    assert(errors.last:find('injected ' .. name, 1, true), 'log includes the original error')
    eq(mock.counts.End, 1, 'Begin was called and requires End')
    balanced()
    local calls = #mock.calls
    frame(menu)
    eq(#mock.calls, calls, 'no ImGui calls after closing')
    eq(errors.n, 1, 'logged errors after the next frame')
    balanced()
  end)
end

case('a draw error closes the menu, logs once, and keeps scopes balanced', function()
  local menu = openMenu('World')
  local errors = countErrors()
  core_vehicles.removeAllExceptCurrent = nil
  mock.scriptLabel('Button', 'Delete', true)
  frame(menu)
  balanced()
  eq(errors.n, 1, 'logged errors')
  mock.reset()
  frame(menu, 'World')
  eq(mock.counts.Begin, nil, 'Begin calls after closing')
  eq(errors.n, 1, 'logged errors after the next frame')
end)

case('an error in a control on each page closes the menu, logs once, and stays balanced', function()
  local function boom() error('boom') end
  local inject = {
    Car = function() mock.scriptLabel('Button', 'Boost', boom) end,
    World = function() mock.scriptLabel('SliderFloat', '##Gravity (m/s2)', boom) end,
    Spawn = function() mock.scriptLabel('Selectable1', 'ETK 800 Series##etk800', boom) end,
    Keys = function() mock.scriptLabel('Button', 'Change###beamnglfun_flyUp', boom) end,
  }
  for _, page in ipairs(PAGES) do
    mock.install()
    game.install()
    local menu = openMenu(page)
    local errors = countErrors()
    inject[page]()
    frame(menu)
    local ok, what = mock.balanced()
    if not ok then error(page .. ' unbalanced ' .. what) end
    eq(errors.n, 1, page .. ' logged errors')
    mock.reset()
    frame(menu)
    eq(mock.counts.Begin, nil, page .. ' Begin calls after closing')
    eq(errors.n, 1, page .. ' logged errors after the next frame')
  end
end)

case('a slider sends its value only on release', function()
  local menu = openMenu()
  frame(menu, 'Car')
  local before = #game.player.queued
  mock.scriptLabel('SliderFloat', '##Power', mock.setTo(3))
  frame(menu)
  eq(#game.player.queued, before, 'nothing sent while dragging')
  mock.script('IsItemDeactivatedAfterEdit', false) -- Fly speed
  mock.script('IsItemDeactivatedAfterEdit', true)  -- Power
  frame(menu)
  eq(#game.player.queued, before + 1, 'sent once on release')
  near(lastPushedState(game.player).power, 3, 'power')
  selectPage(menu, 'World')
  mock.scriptLabel('SliderFloat', '##Gravity (m/s2)', mock.setTo(-3))
  frame(menu)
  eq(game.find('setGravity'), nil, 'gravity not set while dragging')
  mock.script('IsItemDeactivatedAfterEdit', true)
  frame(menu)
  near(game.find('setGravity').args[1], -3, 'gravity set on release')
end)

case('Replace current vehicle swaps the car and Random spawns from the filter', function()
  local menu = openMenu('Spawn')
  mock.scriptLabel('Checkbox', '##Replace current vehicle', mock.flip)
  mock.script('InputText', function(_, buffer) ffi.copy(buffer, 'gavril') return true end)
  frame(menu)
  mock.scriptLabel('Button', 'Random', true)
  frame(menu)
  local replaced = game.find('replaceVehicle')
  assert(replaced, 'replaceVehicle was not called')
  eq(replaced.args[1], 'pickup', 'only the filtered model')
  eq(game.find('spawnNewVehicle'), nil, 'no new vehicle')
end)

case('the key capture button label changes while capturing and keeps its ID', function()
  local menu = openMenu('Keys')
  local function captureLabel()
    local index = firstIndex('Button', 1, function(c) return c.args[1]:match('##beamnglfun_flyDown$') end)
    return mock.calls[index].args[1]
  end
  frame(menu)
  local idle = captureLabel()
  mock.scriptLabel('Button', idle, true)
  frame(menu)
  mock.reset()
  frame(menu)
  local active = captureLabel()
  eq(idle:match('^(.-)##'), 'Change')
  eq(active:match('^(.-)##'), 'Press a key...')
  local idleId = idle:match('###(.+)$') or idle
  local activeId = active:match('###(.+)$') or active
  eq(activeId, idleId, 'capture button ID')
  eq(idleId, 'beamnglfun_flyDown', 'ID is the action')
  local list = table.concat(texts(), '|')
  assert(list:find('Fly down: unbound', 1, true), 'binding line: ' .. list)
  mock.press('Key_F5')
  frame(menu)
  local saved = game.find('saveBindingsToDisk')
  assert(saved, 'bindings were not saved')
  local last = saved.args[1].bindings[#saved.args[1].bindings]
  eq(last.action, 'beamnglfun_flyDown') eq(last.control, 'f5')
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

if failures > 0 then os.exit(1) end
