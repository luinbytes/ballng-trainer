-- Run from the repo root: luajit tests/menu_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local game = require('tests.game_stub')

local MENU_PATH = './mod/lua/ge/extensions/beamnglfun/menu.lua'
local PAGES = { 'Car', 'Drive', 'GPS', 'World', 'Fun', 'Spawn', 'Keys' }

local failures = 0
local function case(name, fn)
  mock.install()
  game.install()
  _G.beamngEarth_api, _G.gameplay_traffic = nil, nil
  package.loaded['beamngEarth/gps'], package.loaded['beamngEarth/places'] = nil, nil
  package.loaded['ge/extensions/beamnglfun/earth'], package.loaded['ge/extensions/beamnglfun/autopilot'] = nil, nil
  local ok, err = pcall(fn)
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function near(a, b, msg) if math.abs(a - b) > 1e-6 then error((msg or 'near') .. ': expected ' .. b .. ', got ' .. a, 2) end end
local function balanced() local ok, what = mock.balanced() if not ok then error('unbalanced ' .. what, 2) end end

-- Clicks the sidebar row of `page` (when given) and draws one frame.
local function frame(menu, page, dtSim)
  if page then mock.scriptLabel('Selectable1', '##' .. page:lower(), true) end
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

-- The page header is the text arc.sidebar draws in the fixed part of the content region.
local function drawnPage()
  local header = firstIndex('TextUnformatted', 1, function(c) return c.child == '##arc_content' end)
  return header and mock.calls[header].args[1]
end

local function expectContentAtTop()
  eq(mock.counts.SetNextWindowScroll, 1, 'one scroll reset')
  local reset = firstIndex('SetNextWindowScroll')
  local inner = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_content_inner' end)
  eq(firstIndex('BeginChild1', reset + 1), inner, 'reset applies to the scrolling child')
  eq(mock.calls[reset].args[1].y, 0, 'start at the top')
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

-- The value an arc.field row with `label` drew this frame, or nil.
-- Searches from the end so a page header with the same text (World, GPS) is skipped.
local function fieldValue(label)
  local list = texts()
  for i = #list - 1, 1, -1 do if list[i] == label then return list[i + 1] end end
end

-- Key caps drawn on the Keys page row whose label is `label`, joined by commas.
local function keyCaps(label)
  local row = firstIndex('TextUnformatted', 1, function(c) return c.args[1] == label end)
  assert(row, 'no key row ' .. label)
  local caps = {}
  for i = row + 1, firstIndex('Button', row) do
    if mock.calls[i].name == 'ImDrawList_AddText1' then caps[#caps + 1] = mock.calls[i].args[4] end
  end
  return table.concat(caps, ',')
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

-- Fake BeamNG.Earth in its level: the API extension global and the gps module (api.lua 1.8, gps.lua).
local function installFakeEarth()
  local fake = { isAutodriving = false }
  _G.beamngEarth_api = {
    version = function() return 1, 8 end,
    has = function() return true end,
    inWorld = function() return true end,
    position = function() return 60.16952, 24.93545 end,
    gps = function() return fake.gpsState end,
    gpsSetRoute = function(points) fake.route, fake.gpsState = points, { planning = true } return true end,
    teleport = function(lat, lon) fake.teleport = { lat, lon } return true end,
  }
  fake.gps = {}
  function fake.gps.setAutodrive(isOn) fake.isAutodriving = isOn return isOn end
  function fake.gps.autodrive() return fake.isAutodriving end
  function fake.gps.aiCommand(ids) return 'drive(' .. table.concat(ids or {}, ',') .. ')' end
  package.loaded['beamngEarth/gps'] = fake.gps
  return fake
end

-- Card order with the columns stacked (the mock content is 400 wide): left column, then right.
local CARDS = {
  Car = 'Actions, Modifiers, Live, Tricks, Fun stuff',
  Drive = 'Autopilot, Target vehicle, Driving style, Track',
  GPS = 'BeamNG.Earth',
  World = 'Other vehicles, Overlays, Gravity, Simulation, Time of day',
  Fun = 'Weather, Day cycle, Time, Traffic, Car chaos',
  Spawn = 'Filter, Vehicles',
  Keys = 'Bindings',
}

case('every page draws with balanced scopes, its fixed header, and its cards task first', function()
  local menu = openMenu()
  for _, page in ipairs(PAGES) do
    selectPage(menu, page)
    frame(menu)
    balanced()
    eq(drawnPage(), page, 'header')
    eq(cardTitles(), CARDS[page], page .. ' cards')
    eq(mock.counts.Begin, 1, page .. ' one window')
  end
  installFakeEarth()
  selectPage(menu, 'GPS')
  frame(menu)
  eq(cardTitles(), 'Destination, Position, Takeover', 'GPS cards with BeamNG.Earth')
  balanced()
end)

case('the Live card is on the Car page after the core controls and shows vehicle info, or none', function()
  local menu = openMenu()
  frame(menu, 'Car')
  eq(fieldValue('Vehicle'), 'Gavril D-Series - D10', 'vehicle label')
  assert(fieldValue('Speed'):find('km/h   top'), 'speed line: ' .. fieldValue('Speed'))
  assert(fieldValue('World'):find('vehicles   sim'), 'world line: ' .. fieldValue('World'))
  for _, page in ipairs(PAGES) do
    if page ~= 'Car' then
      selectPage(menu, page)
      frame(menu)
      assert(not cardTitles():find('Live', 1, true), page .. ' has no Live card')
    end
  end
  game.player = nil
  selectPage(menu, 'Car')
  frame(menu)
  eq(fieldValue('Vehicle'), 'none')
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
  expectContentAtTop()
end)

case('page entry resets scroll on the first frame and ordinary frames preserve scroll', function()
  local menu = openMenu()
  frame(menu)
  expectContentAtTop()
  local shown = 'Car'
  for _, nextPage in ipairs({ 'Drive', 'Keys', 'Drive', 'Car' }) do
    mock.reset()
    frame(menu, nextPage)
    eq(drawnPage(), shown, 'click frame still shows the old page')
    eq(mock.counts.SetNextWindowScroll, nil, 'preserve scroll on the old page')
    mock.reset()
    frame(menu)
    eq(drawnPage(), nextPage, 'new page')
    expectContentAtTop()
    shown = nextPage
  end
  mock.reset()
  frame(menu, 'Car')
  mock.reset()
  frame(menu)
  eq(mock.counts.SetNextWindowScroll, nil, 'clicking the current page preserves scroll')
  balanced()
end)

case('the close button keeps the window closed until it reopens at the top of the current page', function()
  local menu = openMenu('Keys')
  frame(menu)
  mock.reset()
  mock.script('Begin', function(_, open) open[0] = false return true end)
  frame(menu)
  balanced()
  mock.reset()
  frame(menu)
  eq(mock.counts.Begin, nil, 'Begin calls after closing')
  menu.toggle()
  frame(menu)
  eq(drawnPage(), 'Keys', 'after reopening')
  expectContentAtTop()
end)

case('closed menu draws nothing', function()
  local menu = dofile(MENU_PATH)
  menu.onUpdate(1 / 60, 1 / 60)
  eq(mock.counts.Begin, nil, 'Begin calls')
end)

case('checking Invincible pushes the state to the player vehicle', function()
  local menu = openMenu()
  mock.scriptLabel('Button', '##Invincible', true)
  frame(menu, 'Car')
  local state = lastPushedState(game.player)
  eq(state.invincible, true, 'invincible')
  eq(state.power, 1, 'power untouched')
end)

case('modifiers move to the new vehicle on switch and the old one goes back to stock', function()
  local menu = openMenu()
  local other = game.addVehicle(2)
  mock.scriptLabel('Button', '##Ghost (no collisions)', true)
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
  mock.scriptLabel('Button', '##Trick points', true)
  frame(menu, 'Car')
  table.clear(game.player.queued)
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

case('Fun page: weather, day cycle, instant time effects, traffic, and car chaos', function()
  game.rain = 300
  game.timeOfDay = { time = 0, play = true, dayLength = 600 }
  local traffic = {}
  _G.gameplay_traffic = {
    getTrafficVars = function() return { activeAmount = 7 } end,
    getTrafficAmount = function() return 9 end,
    setActiveAmount = function(n) traffic.active = n end,
    setupTraffic = function(n) traffic.setup = n end,
    deleteVehicles = function() traffic.deleted = true end,
    getTrafficData = function() return {} end,
  }
  local menu = openMenu('Fun')
  frame(menu)
  eq(fieldValue('Traffic cars'), '9', 'traffic count shown')
  mock.scriptLabel('Button', 'Storm', true)
  frame(menu)
  eq(game.rain, 8000, 'storm rain')
  mock.scriptLabel('Button', 'Slow motion', true)
  frame(menu)
  eq(game.find('setSimSpeedInstant').args[1], 0.1, 'slow motion is instant')
  mock.scriptLabel('Button', 'Pause or resume', true)
  frame(menu)
  assert(game.find('togglePause'), 'pause toggled')
  mock.scriptLabel('Button', 'Real-time day', true)
  frame(menu)
  eq(game.timeOfDay.dayLength, 86400, 'real-time day length')
  mock.scriptLabel('Button', '##Time passes', true)
  frame(menu)
  eq(game.timeOfDay.play, false, 'day cycle stopped')
  mock.scriptLabel('Button', 'Spawn traffic', true)
  frame(menu)
  eq(traffic.setup, -1, 'auto traffic amount')
  mock.scriptLabel('Button', 'Remove traffic', true)
  frame(menu)
  eq(traffic.deleted, true, 'traffic removed')
  mock.scriptLabel('Button', 'Break panels', true)
  frame(menu)
  assert(game.find('funstuff.breakAllBreakgroups'), 'panels broken')
  mock.scriptLabel('Button', 'Flat tires', true)
  frame(menu)
  assert(game.find('funstuff.deflateTires'), 'tires deflated')
  mock.scriptLabel('Button', 'Random paint', true)
  frame(menu)
  frame(menu)
  eq(fieldValue('Traffic cars'), '9', 'page still draws')
  local text = table.concat(texts(), '|')
  assert(text:find('This model has no factory paints.', 1, true), 'paint status: ' .. text)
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
    Drive = function() mock.scriptLabel('Button', 'Follow target', boom) end,
    GPS = function() installFakeEarth() mock.scriptLabel('Button', 'Drive there', boom) end,
    World = function() mock.scriptLabel('SliderFloat', '##Gravity (m/s2)', boom) end,
    Fun = function() mock.scriptLabel('Button', 'Storm', boom) end,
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
  mock.script('IsItemDeactivatedAfterEdit', false) -- ESP range
  mock.script('IsItemDeactivatedAfterEdit', true)  -- Gravity
  frame(menu)
  near(game.find('setGravity').args[1], -3, 'gravity set on release')
end)

case('Replace current vehicle swaps the car and Random spawns from the filter', function()
  local menu = openMenu('Spawn')
  mock.scriptLabel('Button', '##Replace current vehicle', true)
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
  eq(keyCaps('Fly down'), 'unbound', 'binding row')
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

case('trick points are on by default and pushed when the menu loads', function()
  local menu = dofile(MENU_PATH)
  menu.onExtensionLoaded()
  eq(lastPushedState(game.player).tricks, true, 'tricks')
end)

case('invisible hides every mesh of the player vehicle and switching restores the old one', function()
  local menu = openMenu()
  game.addVehicle(2)
  mock.scriptLabel('Button', '##Invisible', true)
  frame(menu, 'Car')
  eq(game.player.alpha, 0, 'alpha')
  eq(game.player.alphaMesh, '', 'all meshes')
  local old = game.player
  game.switchPlayer(2)
  menu.onVehicleSwitched(1, 2, 0)
  eq(old.alpha, 1, 'old vehicle visible again')
  eq(game.player.alpha, 0, 'new vehicle hidden')
end)

case('follow target keeps its selected vehicle and ImGui ID as the name and distance change', function()
  local menu = openMenu('Drive')
  local target = game.addVehicle(2)
  mock.scriptLabel('Button', 'Follow target', true)
  frame(menu, 'Drive')
  eq(#game.player.queued, 0, 'nothing sent without a target')
  mock.scriptLabel('Selectable1', 'Gavril D-Series - D10  0 m###target2', true)
  frame(menu, 'Drive')
  target.partConfig = 'vehicles/pickup/d15.pc'
  target.pos = vec3(25, 0, 0)
  mock.reset()
  mock.scriptLabel('Button', 'Follow target', true)
  frame(menu, 'Drive')
  local row = firstIndex('Selectable1', 1, function(c) return c.args[1] == 'Gavril D-Series - D15  25 m###target2' end)
  assert(row, 'updated label keeps the vehicle ID suffix')
  eq(mock.calls[row].args[2], true, 'vehicle remains selected')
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
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Drive to camera', true)
  frame(menu, 'Drive')
  local cmd = game.player.queued[#game.player.queued]
  assert(cmd:find("ai.setState({mode = 'manual'}) ai.setTarget(\"n2\")", 1, true), cmd)
end)

case('a recorded track that ends near its start races as a loop with laps', function()
  local menu = openMenu('Drive')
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
  local lines, labels = 0, {}
  for _, entry in ipairs(game.log) do
    if entry.name == 'drawLine' then lines = lines + 1 end
    if entry.name == 'drawText' then labels[#labels + 1] = entry.args[2] end
  end
  eq(lines, 12, 'box edges')
  eq(#labels, 1, 'labels')
  assert(labels[1]:find('30 m', 1, true), labels[1])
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
  eq(fieldValue('Score'), '600   best jump 600', 'score')
  eq(fieldValue('Last'), 'Bail! Air 2.0 s', 'last trick')
end)

local function lastQueued(veh) return veh.queued[#veh.queued] or '' end
local function has(text, part) if not text:find(part, 1, true) then error('missing ' .. part .. ' in: ' .. text, 2) end end

-- Runs the menu for `seconds` of real time in autopilot check steps.
local function runFor(menu, seconds)
  for _ = 1, math.ceil(seconds / 0.5) do menu.onUpdate(0.5, 0.5) end
end

case('every Drive page control calls its handler', function()
  local menu = openMenu('Drive')
  local other = game.addVehicle(2)
  frame(menu)
  balanced()
  mock.scriptLabel('Selectable1', 'Gavril D-Series - D10  0 m###target2', true)
  frame(menu)
  local buttons = {
    { 'Follow target', 'ai.setMode("follow") ai.setTargetObjectID(2)' },
    { 'Chase target', 'ai.setMode("chase") ai.setTargetObjectID(2)' },
    { 'Drive to target', "ai.setTarget(\"n1\")" },
    { 'Drive to camera', "ai.setTarget(\"n2\")" },
    { 'Roam', "ai.setMode('random')" },
    { 'Traffic', "ai.setMode('traffic')" },
    { 'Drive every road', 'ai.spanMap(0)' },
  }
  for _, b in ipairs(buttons) do
    mock.scriptLabel('Button', b[1], true)
    frame(menu)
    has(lastQueued(game.player), b[2])
    has(lastQueued(game.player), 'watchTakeover(true)')
  end
  mock.reset()
  frame(menu)
  eq(fieldValue('Mode'), 'Drive every road', 'mode row')
  has(lastQueued(game.player), "ai.driveInLane(\"on\") ai.setSpeedMode('legal')")

  mock.scriptLabel('SliderFloat', '##Aggression', mock.setTo(0.8))
  frame(menu)
  mock.script('IsItemDeactivatedAfterEdit', true) -- Aggression
  frame(menu)
  has(lastQueued(game.player), 'ai.setAggression(0.800000)')
  mock.scriptLabel('Button', '##Follow posted limits', true)
  frame(menu)
  has(lastQueued(game.player), "ai.setSpeedMode('off')")
  mock.scriptLabel('SliderFloat', '##Speed cap (km/h, 0 = none)', mock.setTo(72))
  frame(menu)
  mock.script('IsItemDeactivatedAfterEdit', false) -- Aggression
  mock.script('IsItemDeactivatedAfterEdit', true)  -- Speed cap
  frame(menu)
  has(lastQueued(game.player), "ai.setSpeedMode('limit') ai.setSpeed(20.000000)")
  mock.scriptLabel('Button', '##Drive in lane', true)
  frame(menu)
  has(lastQueued(game.player), 'ai.driveInLane("off")')
  mock.scriptLabel('Button', '##Avoid cars', true)
  frame(menu)
  has(lastQueued(game.player), 'ai.setAvoidCars("off")')

  mock.scriptLabel('Button', 'Stop', true)
  frame(menu)
  has(lastQueued(game.player), "ai.setMode('disabled')")
  mock.scriptLabel('Button', 'Drive to map route end', true)
  frame(menu)
  mock.reset()
  frame(menu)
  has(table.concat(texts(), '|'), 'Set a destination on the big map first.')

  mock.scriptLabel('Button', 'Record track', true)
  frame(menu)
  for x = 0, 40, 10 do game.player.pos = { x = x, y = 0, z = 0 } menu.onUpdate(1 / 60, 1 / 60) end
  mock.scriptLabel('Button', 'Stop recording', true)
  frame(menu)
  mock.scriptLabel('SliderFloat', '##Laps (loops only)', mock.setTo(5))
  mock.scriptLabel('Button', 'Others race it', true)
  frame(menu)
  local literal = lastQueued(other):match('^ai%.driveUsingPath%((.*)%)$')
  assert(literal, 'others race it: ' .. lastQueued(other))
  eq(loadstring('return ' .. literal)().noOfLaps, 1, 'open track races once')
  balanced()
end)

case('laps slider sets the lap count of a loop', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Record track', true)
  frame(menu)
  for _, p in ipairs({ { 0, 0 }, { 20, 0 }, { 20, 20 }, { 0, 20 }, { 5, 3 } }) do
    game.player.pos = { x = p[1], y = p[2], z = 0 }
    menu.onUpdate(1 / 60, 1 / 60)
  end
  mock.scriptLabel('Button', 'Stop recording', true)
  frame(menu)
  mock.scriptLabel('SliderFloat', '##Laps (loops only)', mock.setTo(5))
  frame(menu)
  mock.scriptLabel('Button', 'Race track', true)
  frame(menu)
  local literal = lastQueued(game.player):match('^ai%.driveUsingPath%((.-)%) extensions')
  eq(loadstring('return ' .. literal)().noOfLaps, 5, 'laps')
end)

case('laps slider stores whole laps: 2.6 races 3 laps', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Record track', true)
  frame(menu)
  for _, p in ipairs({ { 0, 0 }, { 20, 0 }, { 20, 20 }, { 0, 20 }, { 5, 3 } }) do
    game.player.pos = { x = p[1], y = p[2], z = 0 }
    menu.onUpdate(1 / 60, 1 / 60)
  end
  mock.scriptLabel('Button', 'Stop recording', true)
  frame(menu)
  mock.scriptLabel('SliderFloat', '##Laps (loops only)', mock.setTo(2.6))
  frame(menu)
  mock.scriptLabel('Button', 'Race track', true)
  frame(menu)
  local literal = lastQueued(game.player):match('^ai%.driveUsingPath%((.-)%) extensions')
  eq(loadstring('return ' .. literal)().noOfLaps, 3, 'laps')
end)

case('speed limit slider stores whole km/h: 0.6 applies a 1 km/h limit', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Roam', true)
  mock.scriptLabel('Button', '##Follow posted limits', true)
  frame(menu)
  mock.scriptLabel('SliderFloat', '##Speed cap (km/h, 0 = none)', mock.setTo(0.6))
  mock.script('IsItemDeactivatedAfterEdit', false) -- Aggression
  mock.script('IsItemDeactivatedAfterEdit', true)  -- Speed cap
  frame(menu)
  has(lastQueued(game.player), string.format("ai.setSpeedMode('limit') ai.setSpeed(%f)", 1 / 3.6))
end)

case('new Car controls: Trick points toggles scoring and Reset score clears it', function()
  local menu = openMenu('Car')
  menu.onTrick('Flip', 300, true, true)
  mock.scriptLabel('Button', 'Reset score', true)
  frame(menu)
  mock.reset()
  frame(menu)
  eq(fieldValue('Score'), '0   best jump 0', 'score reset')
  eq(fieldValue('Last'), '-', 'last trick reset')
  mock.scriptLabel('Button', '##Trick points', true)
  frame(menu)
  eq(lastPushedState(game.player).tricks, false, 'tricks off')
  mock.reset()
  frame(menu)
  eq(firstIndex('Button', 1, function(c) return c.args[1] == 'Reset score' end), nil, 'score hidden')
end)

case('new World controls: AI follow, ESP toggle, lines, and range', function()
  local menu = openMenu('World')
  local other = game.addVehicle(2)
  other.pos = { x = 60, y = 0, z = 0 } -- beyond the 50 m minimum range
  mock.scriptLabel('Button', 'AI: follow me', true)
  frame(menu)
  eq(other.queued[1], 'ai.setMode("follow") ai.setTargetObjectID(1)', 'follow command')
  local function edges()
    local n = 0
    for _, e in ipairs(game.log) do if e.name == 'drawLine' then n = n + 1 end end
    table.clear(game.log)
    return n
  end
  frame(menu)
  eq(edges(), 0, 'ESP off by default')
  local function next(label, script)
    if label then mock.scriptLabel(label[1], label[2], script) end
    frame(menu)
    edges()
    frame(menu)
    return edges()
  end
  eq(next({ 'Button', '##ESP: boxes and labels on other vehicles' }, true), 12, 'box edges')
  eq(next({ 'Button', '##Lines' }, true), 13, 'box plus a tracer')
  eq(next({ 'SliderFloat', '##ESP and arrow range (m)' }, mock.setTo(20)), 0, 'range applies without a release, clamped to 50 m')
  eq(next({ 'SliderFloat', '##ESP and arrow range (m)' }, mock.setTo(100)), 13, 'back in range')
  menu.toggleEsp()
  eq(next(), 0, 'toggleEsp turns it off')
end)

case('the Keys page lists the autopilot and ESP bindings', function()
  local menu = openMenu('Keys')
  table.insert(game.keyboard.bindings, { control = 'shift f3', action = 'beamnglfun_autopilot', player = 0 })
  table.insert(game.keyboard.bindings, { control = 'shift f4', action = 'beamnglfun_esp', player = 0 })
  frame(menu)
  eq(keyCaps('Autopilot stop / resume'), 'Shift,F3')
  eq(keyCaps('ESP on / off'), 'Shift,F4')
  assert(firstIndex('Button', 1, function(c) return c.args[1] == 'Change###beamnglfun_esp' end), 'ESP change button')
end)

local function typeCoordinates(text)
  mock.scriptLabel('InputText', '##Latitude, longitude', function(_, buf) ffi.copy(buf, text) return true end)
end

case('the GPS page asks for the BeamNG.Earth level when it is not loaded', function()
  local menu = openMenu('GPS')
  frame(menu)
  has(table.concat(texts(), '|'), 'Load the BeamNG.Earth level to drive to real-world coordinates.')
  eq(firstIndex('Button', 1, function(c) return c.args[1] == 'Drive there' end), nil, 'no GPS buttons')
end)

case('Drive there routes through the stops to the typed coordinates with the menu driving style', function()
  local fake = installFakeEarth()
  local menu = openMenu('GPS')
  typeCoordinates('60.2, 24.9')
  mock.scriptLabel('Button', 'Add stop', true)
  frame(menu)
  typeCoordinates('61.5, 23.8')
  mock.scriptLabel('Button', 'Drive there', true)
  frame(menu)
  eq(#fake.route, 2, 'stop and destination')
  eq(fake.route[1].lat, 60.2, 'stop first')
  eq(fake.route[2].lon, 23.8, 'destination last')
  eq(fake.isAutodriving, true, 'autodrive on')
  has(lastQueued(game.player), 'watchTakeover(true, true)')
  has(fake.gps.aiCommand({ 'a', 'b' }), 'drive(a,b) ai.setAggression(0.500000)')
  mock.reset()
  frame(menu)
  eq(fieldValue('Mode'), 'GPS route', 'mode')
  eq(fieldValue('You'), '60.16952, 24.93545', 'position')
  eq(fieldValue('GPS'), 'planning the route', 'gps')
  eq(fieldValue('Stop 1'), '60.20000, 24.90000', 'stop')
  balanced()
end)

case('the driver taking over, arrival, and BeamNG.Earth ending it all release the GPS autopilot', function()
  local fake = installFakeEarth()
  local menu = openMenu('GPS')
  fake.gpsState = { remaining = 5000, eta = 300 }
  mock.scriptLabel('Button', 'Drive to map GPS', true)
  frame(menu)
  eq(fake.isAutodriving, true, 'on')
  menu.onAutopilotReleased(1, 'driver')
  eq(fake.isAutodriving, false, 'driver input turns the autodrive off')
  mock.reset()
  frame(menu)
  eq(fieldValue('Status'), 'You took control.', 'status')
  menu.toggleAutopilot()
  eq(fake.isAutodriving, true, 'resumed')
  menu.onBeamNGEarthRouteArrived({ lat = 1, lon = 2 })
  has(lastQueued(game.player), 'watchTakeover(false)')
  mock.reset()
  frame(menu)
  has(table.concat(texts(), '|'), 'Arrived.')
  menu.toggleAutopilot()
  fake.isAutodriving = false
  runFor(menu, 0.5)
  mock.reset()
  frame(menu)
  has(table.concat(texts(), '|'), 'BeamNG.Earth ended the autodrive')
  eq(fieldValue('Mode'), 'off', 'released')
end)

case('bad coordinates and teleport show their result on the GPS page', function()
  local fake = installFakeEarth()
  local menu = openMenu('GPS')
  typeCoordinates('Helsinki')
  mock.scriptLabel('Button', 'Drive there', true)
  frame(menu)
  eq(fake.route, nil, 'no route')
  mock.reset()
  frame(menu)
  has(table.concat(texts(), '|'), 'Coordinates: not a latitude, longitude.')
  typeCoordinates('-33.8688, 151.2093')
  mock.scriptLabel('Button', 'Teleport there', true)
  frame(menu)
  eq(fake.teleport[1], -33.8688, 'teleport lat')
  eq(fake.teleport[2], 151.2093, 'teleport lon')
  mock.scriptLabel('Button', 'Drive to map GPS', true)
  frame(menu)
  mock.reset()
  frame(menu)
  has(table.concat(texts(), '|'), 'No GPS destination.')
end)

-- Traffic data with police ids 2 and 3 and the player's pursuit level, as gameplay_traffic keeps it.
local function installTraffic()
  local traffic = { [1] = { roleName = 'standard', pursuit = { mode = 0 } }, [3] = { roleName = 'police' },
    [4] = { roleName = 'standard' } }
  _G.gameplay_traffic = { getTrafficData = function() return traffic end }
  return traffic[1].pursuit
end

local AVOID_COPS = '##Avoid cops (no speeding near, outrun chases)'

case('avoid cops keeps the posted limit near police, flees a pursuit, and resumes after it', function()
  local menu = openMenu('Drive')
  game.player.vel = vec3(15, 0, 0)
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 400, y = 0, z = 0 }
  local trafficCop = game.addVehicle(3)
  trafficCop.pos = { x = 500, y = 0, z = 0 }
  local disguised = game.addVehicle(4)
  disguised.partConfig = 'vehicles/fullsize/police.pc'
  disguised.pos = { x = 30, y = 20, z = 0 } -- off the car's line, so no predicted crash slows it
  local pursuit = installTraffic()
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  runFor(menu, 1)
  has(lastQueued(game.player), 'ai.setAggression(0.500000)') -- the settings resent by the toggle, nothing else
  cop.pos = { x = 100, y = 0, z = 0 }
  runFor(menu, 0.5)
  eq(lastQueued(game.player), "ai.setSpeedMode('legal') ai.setParameters({awarenessForceCoef = 0.900000})", 'no speeding near police, wide berth')
  mock.reset()
  frame(menu)
  eq(fieldValue('Police'), '100 m away, keeping the limit', 'near row')
  assert(not lastQueued(game.player):find('flee', 1, true), 'no flight without a pursuit')
  pursuit.mode = 1
  runFor(menu, 0.5)
  has(lastQueued(game.player), "ai.setMode('flee') ai.setTargetObjectID(2) ai.setAvoidCars('on')")
  trafficCop.pos = { x = 50, y = 0, z = 0 }
  runFor(menu, 0.5)
  eq(lastQueued(game.player), 'ai.setTargetObjectID(3)', 'switches to the nearer traffic police car')
  mock.reset()
  frame(menu)
  eq(fieldValue('Mode'), 'Roam', 'mode while fleeing')
  eq(fieldValue('Police'), 'chase, fleeing, 50 m away', 'fleeing row')
  cop.pos, trafficCop.pos = { x = 1000, y = 0, z = 0 }, { x = 1000, y = 0, z = 0 }
  runFor(menu, 6)
  eq(lastQueued(game.player), 'ai.setTargetObjectID(3)', 'keeps fleeing while the pursuit lasts')
  pursuit.mode = 0
  runFor(menu, 4)
  eq(lastQueued(game.player), 'ai.setTargetObjectID(3)', 'still fleeing before 5 s clear')
  runFor(menu, 1.5)
  has(lastQueued(game.player), "ai.setMode('random')")
  has(lastQueued(game.player), 'watchTakeover(true)')
  pursuit.mode = -1
  runFor(menu, 0.5)
  has(lastQueued(game.player), "ai.setMode('disabled')")
  mock.reset()
  frame(menu)
  eq(fieldValue('Mode'), 'off', 'busted stops the autopilot')
  eq(fieldValue('Status'), 'Busted: the police stopped the car.', 'busted status')
end)

case('avoid cops keeps the GPS autodrive running flat out during a pursuit and restores the style after', function()
  local fake = installFakeEarth()
  fake.gpsState = { remaining = 5000, eta = 300 }
  local menu = openMenu('Drive')
  game.player.vel = vec3(15, 0, 0)
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 60, y = 0, z = 0 }
  local pursuit = installTraffic()
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  selectPage(menu, 'GPS')
  mock.scriptLabel('Button', 'Drive to map GPS', true)
  frame(menu)
  runFor(menu, 0.5)
  eq(game.cameraName, 'chase', 'the chase camera follows the car')
  eq(fake.isAutodriving, true, 'a police car without a pursuit only slows the autodrive')
  has(fake.gps.aiCommand({ 'a' }), "ai.setSpeedMode('legal')")
  pursuit.mode = 2
  runFor(menu, 0.5)
  eq(fake.isAutodriving, true, 'autodrive keeps driving the route')
  has(lastQueued(game.player), "ai.setAggression(1) ai.setAvoidCars('on') ai.driveInLane('off') ai.setRacing(true) ai.setSpeedMode('off')")
  has(fake.gps.aiCommand({ 'a' }), "ai.setSpeedMode('off')")
  assert(not fake.gps.aiCommand({ 'a' }):find('legal', 1, true), 'new path parts are not slowed near the police')
  eq(fieldValue('Police'), 'chase, outrunning, 60 m away', 'outrunning row')
  runFor(menu, 2)
  assert(not lastQueued(game.player):find('flee', 1, true), 'never flee mode with a route')
  pursuit.mode = 0
  cop.pos = { x = 2000, y = 0, z = 0 }
  runFor(menu, 5.5)
  eq(fake.isAutodriving, true, 'autodrive still on')
  has(lastQueued(game.player), 'watchTakeover(true, true)')
  has(fake.gps.aiCommand({ 'a' }), "ai.setAggression(0.5")
end)

case('a chased car slowed by a roadblock drives around it on the side with room, then the route resumes', function()
  local errors = countErrors()
  local fake = installFakeEarth()
  fake.gpsState = { remaining = 5000, eta = 300 }
  local menu = openMenu('Drive')
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 0.5, y = 20, z = 0 } -- across the lane, a little to the right
  local pursuit = installTraffic()
  pursuit.mode = 2
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  selectPage(menu, 'GPS')
  mock.scriptLabel('Button', 'Drive to map GPS', true)
  frame(menu)
  runFor(menu, 1.5)
  eq(errors.n, 0, 'no errors: ' .. tostring(errors.last))
  local command = lastQueued(game.player)
  has(command, "ai.startFollowing({path = {")
  has(command, "}}, 0, 1, 'none')")
  eq(fake.isAutodriving, false, 'Earth paused for the detour')
  local xs = {}
  for x in command:gmatch('x=(%-?[%d.]+)') do xs[#xs + 1] = tonumber(x) end
  local widest = 0
  for _, x in ipairs(xs) do if math.abs(x) > math.abs(widest) then widest = x end end
  near(widest, -2.7, 'passes on the left, the side with more room')
  near(xs[#xs], 0, 'back on its line after the block')
  assert(not game.find('safeTeleport') and not game.find('teleportToLastRoad'), 'never teleported')
  eq(fieldValue('Status'), 'Blocked in a chase, driving around the block.', 'detour status')
  cop.pos = { x = 0.5, y = 400, z = 0 }
  runFor(menu, 9)
  eq(fake.isAutodriving, true, 'route resumes after the detour')
  eq(fieldValue('Status'), 'Got around the block.', 'done status')
end)

case('a static obstacle on the side with more room sends the detour the other way', function()
  local fake = installFakeEarth()
  fake.gpsState = { remaining = 5000, eta = 300 }
  game.rayHit = function(origin, dir, dist) if dir.x < -0.1 then return 1 end end -- a wall on the left
  local menu = openMenu('Drive')
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 0.5, y = 20, z = 0 }
  local pursuit = installTraffic()
  pursuit.mode = 2
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  selectPage(menu, 'GPS')
  mock.scriptLabel('Button', 'Drive to map GPS', true)
  frame(menu)
  runFor(menu, 1.5)
  local widest = 0
  for x in lastQueued(game.player):gmatch('x=(%-?[%d.]+)') do
    if math.abs(tonumber(x)) > math.abs(widest) then widest = tonumber(x) end
  end
  near(widest, 3.7, 'passes on the right')
  game.rayHit = nil
end)

case('a chased car stuck with nothing in front backs up instead of teleporting', function()
  local errors = countErrors()
  local menu = openMenu('Drive')
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 10, y = -30, z = 0 } -- behind, not in the lane ahead
  local pursuit = installTraffic()
  pursuit.mode = 1
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  runFor(menu, 4.5)
  assert(not lastQueued(game.player):find('startFollowing', 1, true), 'no reverse during the 5 s grace period')
  runFor(menu, 0.5)
  eq(errors.n, 0, 'no errors: ' .. tostring(errors.last))
  local command = lastQueued(game.player)
  has(command, 'ai.startFollowing')
  has(command, "}}, 0, 1, 'none')")
  local lastY
  for y in command:gmatch('y=(%-?[%d.]+)') do lastY = tonumber(y) end
  near(lastY, -8, 'backs up 8 m')
  assert(not game.find('teleportToLastRoad') and not game.find('safeTeleport'), 'never teleported')
  eq(fieldValue('Status'), 'Stuck in a chase, backing up.', 'status')
end)

case('a predicted crash slows the car and swerves harder, then the style returns', function()
  local menu = openMenu('Drive')
  game.player.vel = vec3(15, 0, 0)
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  local stopped = game.addVehicle(2)
  stopped.pos = { x = 30, y = 0, z = 0 }
  menu.onUpdate(0.1, 0.1)
  eq(lastQueued(game.player), "ai.setSpeedMode('limit') ai.setSpeed(10.000000) ai.setParameters({awarenessForceCoef = 1.200000})",
    'two thirds of the speed two seconds before the crash')
  local sent = #game.player.queued
  menu.onUpdate(0.1, 0.1)
  eq(#game.player.queued, sent, 'sent once per conflict')
  stopped.pos = { x = 30, y = 40, z = 0 }
  runFor(menu, 0.5)
  eq(#game.player.queued, sent, 'held for a second after the road clears')
  runFor(menu, 1)
  has(lastQueued(game.player), 'ai.setAggression(0.500000)')
  has(lastQueued(game.player), "ai.setSpeedMode('legal')")
end)

case('a resumed drive to camera keeps its destination after the camera moved', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Drive to camera', true)
  frame(menu, 'Drive')
  local function lastCommand() return game.player.queued[#game.player.queued] end
  _G.core_camera.getPosition = function() return vec3(0, 0, 0) end
  menu.toggleAutopilot()
  menu.toggleAutopilot()
  assert(lastCommand():find('ai.setTarget("n2")', 1, true), 'resumed by hand: ' .. lastCommand())
  local sent = #game.player.queued
  for _ = 1, 60 do menu.onUpdate(0.5, 0.5) end
  assert(#game.player.queued > sent, 'the stuck car restarted the AI')
  assert(lastCommand():find('ai.setTarget("n2")', 1, true), 'resumed after being stuck: ' .. lastCommand())

  menu.toggleAutopilot()
  _G.map.getMap = function() return { nodes = { n1 = { pos = vec3(0, 0, 0) } } } end
  menu.toggleAutopilot()
  assert(lastCommand():find("ai.setMode('disabled')", 1, true), 'not resumed on another map: ' .. lastCommand())
  mock.scriptLabel('Button', 'Drive to camera', true)
  frame(menu)
  assert(lastCommand():find('ai.setTarget("n1")', 1, true), 'a new press reads the camera again: ' .. lastCommand())
end)

case('Traffic mode goes back to the posted limit after a predicted crash', function()
  local menu = openMenu('Drive')
  game.player.vel = vec3(15, 0, 0)
  mock.scriptLabel('Button', 'Traffic', true)
  frame(menu)
  local stopped = game.addVehicle(2)
  stopped.pos = { x = 30, y = 0, z = 0 }
  menu.onUpdate(0.1, 0.1)
  has(lastQueued(game.player), "ai.setSpeedMode('limit') ai.setSpeed(10.000000)")
  stopped.pos = { x = 30, y = 40, z = 0 }
  runFor(menu, 1.5)
  has(lastQueued(game.player), "ai.setSpeedMode('legal')")
end)

case('a chased car does not brake for police cars and only eases off for others', function()
  local menu = openMenu('Drive')
  game.player.vel = vec3(20, 0, 0)
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 30, y = 0, z = 0 }
  local pursuit = installTraffic()
  pursuit.mode = 1
  mock.scriptLabel('Button', AVOID_COPS, true)
  frame(menu)
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  runFor(menu, 0.5)
  for _, command in ipairs(game.player.queued) do
    assert(not command:find('ai.setSpeed(', 1, true), 'slowed for a police car: ' .. command)
  end
  local stopped = game.addVehicle(5)
  stopped.pos = { x = 20, y = 0, z = 0 }
  menu.onUpdate(0.1, 0.1)
  has(lastQueued(game.player), 'ai.setSpeed(12.000000)') -- 60 % of 20 m/s, not 30 %
end)

case('a car ramming from the side is not braked for', function()
  local menu = openMenu('Drive')
  game.player.vel = vec3(15, 0, 0)
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  local rammer = game.addVehicle(2)
  rammer.pos = { x = 15, y = 30, z = 0 }
  rammer.vel = vec3(0, -20, 0)
  local sent = #game.player.queued
  runFor(menu, 0.5)
  eq(#game.player.queued, sent, 'braking cannot dodge it')
end)

case('overtaking and crash anticipation can be turned off on the GPS page', function()
  installFakeEarth() -- the Takeover card needs BeamNG.Earth
  local menu = openMenu('GPS')
  game.player.vel = vec3(15, 0, 0)
  mock.scriptLabel('Button', '##Overtake slow cars (routes only)', true)
  mock.scriptLabel('Button', '##Anticipate crashes (slow down, swerve harder)', true)
  frame(menu)
  selectPage(menu, 'Drive')
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  has(game.player.queued[1], 'ai.setRacing(false)')
  local stopped = game.addVehicle(2)
  stopped.pos = { x = 30, y = 0, z = 0 }
  local sent = #game.player.queued
  runFor(menu, 0.5)
  eq(#game.player.queued, sent, 'no slowing with anticipation off')
end)

case('a car stuck before it has driven 50 m only gets its AI restarted, never rewound', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  runFor(menu, 12)
  assert(not lastQueued(game.player):find('recovery', 1, true), 'no rewind to before a teleport')
  mock.reset()
  frame(menu)
  eq(fieldValue('Status'), 'Stuck at the start, restarting the AI.', 'status')
  runFor(menu, 1.5)
  has(lastQueued(game.player), "ai.setMode('random')")
  assert(not game.find('teleportToLastRoad'), 'not moved')
end)

case('a stuck car tries two driven escapes before rewinding, then teleports if stuck again and resumes', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  game.player.vel = vec3(15, 0, 0)
  runFor(menu, 4)
  game.player.vel = vec3(0, 0, 0)
  for _ = 1, 2 do
    runFor(menu, 11.5)
    has(lastQueued(game.player), "ai.setMode('random')")
    runFor(menu, 0.5)
    has(lastQueued(game.player), 'ai.startFollowing')
    runFor(menu, 5.5) -- 3.2 s of reversing plus 2 s of slack, rounded to a check step.
    has(lastQueued(game.player), "ai.setMode('random')")
  end
  runFor(menu, 12)
  has(lastQueued(game.player), 'recovery.startRecovering()')
  has(game.player.queued[#game.player.queued - 1], 'watchTakeover(false)')
  runFor(menu, 3)
  eq(lastQueued(game.player), 'recovery.stopRecovering()', 'rewind ends')
  runFor(menu, 1.5)
  has(lastQueued(game.player), "ai.setMode('random')")
  mock.reset()
  frame(menu)
  eq(fieldValue('Status'), 'Freed a stuck car.', 'status')
  assert(not game.find('teleportToLastRoad') and not game.find('safeTeleport'), 'no teleport through the rewind')
  runFor(menu, 12)
  assert(game.find('teleportToLastRoad'), 'stuck again within a minute of the rewind goes to the last road')
  runFor(menu, 1.5)
  has(lastQueued(game.player), "ai.setMode('random')")
  table.clear(game.log)
  game.player.vel = vec3(10, 0, 0)
  runFor(menu, 20)
  eq(game.find('teleportToLastRoad'), nil, 'a moving car is left alone')
end)

case('a car held off the road tries two driven escapes before rewinding', function()
  local menu = openMenu('Drive')
  map.findClosestRoad = function(pos) return 'n1', 'n2', math.abs(pos.y) end
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  game.player.vel = vec3(15, 0, 0)
  runFor(menu, 4)
  game.player.pos = vec3(60, 12, 0)
  -- Keep reporting speed so only the off-road timer can trigger recovery.
  runFor(menu, 35)
  local escapes = 0
  for _, command in ipairs(game.player.queued) do
    if command:find('ai.startFollowing', 1, true) then escapes = escapes + 1 end
  end
  eq(escapes, 2, 'drive-back attempts')
  has(lastQueued(game.player), 'recovery.startRecovering()')
  runFor(menu, 12)
  assert(game.find('teleportToLastRoad'), 'still off the road after the rewind')
end)

case('paused physics never counts as stuck', function()
  local menu = openMenu('Drive')
  mock.scriptLabel('Button', 'Roam', true)
  frame(menu)
  for _ = 1, 60 do menu.onUpdate(0.5, 0) end
  assert(not lastQueued(game.player):find('recovery', 1, true), lastQueued(game.player))
end)

case('Car actions: Jump hops the car and Flip upright stands it up without a repair', function()
  local menu = openMenu('Car')
  mock.scriptLabel('Button', 'Jump', true)
  frame(menu)
  local jump = game.find('applyClusterVelocityScaleAdd')
  eq(jump.args[1], 1, 'player') eq(jump.args[3], 1, 'keeps velocity') eq(jump.args[6], 7, 'straight up')
  mock.scriptLabel('Button', 'Flip upright', true)
  frame(menu)
  local flip = game.find('safeTeleport')
  eq(flip.args[3].up.z, 1, 'upright') eq(flip.args[8], false, 'no repair')
  table.clear(game.log)
  menu.jump()
  assert(game.find('applyClusterVelocityScaleAdd'), 'jump binding')
end)

case('World page: police chase buttons and the overlay toggles', function()
  local menu = openMenu('World')
  local pursuit
  _G.gameplay_police = {
    setPursuitMode = function(mode, id) pursuit = { mode, id } end,
    evadeVehicle = function(id) pursuit = { 0, id } end,
  }
  mock.scriptLabel('Button', 'Start a police chase', true)
  frame(menu)
  eq(pursuit[1], 1, 'chase level 1') eq(pursuit[2], 1, 'on the player')
  mock.scriptLabel('Button', 'Lose the police', true)
  frame(menu)
  eq(pursuit[1], 0, 'evaded')
  _G.map.getMap = function()
    return { nodes = { n1 = { pos = vec3(0, 0, 0), links = { n2 = { speedLimit = 50 / 3.6 } } }, n2 = { pos = vec3(500, 0, 0), links = {} } } }
  end
  mock.scriptLabel('Button', '##Speed limit sign', true)
  frame(menu)
  mock.reset()
  frame(menu)
  local signs = 0
  for _, c in ipairs(mock.calls) do if c.name == 'ImDrawList_AddText1' and c.args[4] == '50' then signs = signs + 1 end end
  eq(signs, 1, 'sign drawn')
  local behind = game.addVehicle(2)
  behind.pos = vec3(450, -100, 0)
  mock.scriptLabel('Button', '##Arrows to off-screen cars', true)
  frame(menu)
  mock.reset()
  frame(menu)
  eq(mock.counts.ImDrawList_AddTriangleFilled, 1, 'arrow to the car behind the camera')
  balanced()
end)

case('ESP marks police cars in red with a POLICE label', function()
  local menu = openMenu()
  local cop = game.addVehicle(2)
  cop.partConfig = 'vehicles/fullsize/police.pc'
  cop.pos = { x = 30, y = 0, z = 0 }
  menu.toggleEsp()
  menu.onUpdate(1 / 60, 1 / 60)
  local line, label = game.find('drawLine'), game.find('drawText')
  eq(line.args[3].r, 1, 'red box')
  has(label.args[2], 'POLICE  Gavril')
end)

local function sidebarWidth()
  local c = mock.calls[firstIndex('BeginChild1', 1, function(x) return x.args[1] == '##arc_sidebar' end)]
  return c.args[2].x
end

local function sidebarLabels()
  local labels = {}
  for _, c in ipairs(mock.calls) do if c.name == 'ImDrawList_AddText1' then labels[#labels + 1] = c.args[4] end end
  return table.concat(labels, ', ')
end

case('the sidebar collapses to icons, keeps the state across close and open, and expands', function()
  local menu = openMenu()
  frame(menu)
  eq(sidebarWidth(), 200, 'expanded width')
  eq(sidebarLabels(), 'Car, Drive, GPS, World, Fun, Spawn, Keys', 'labels')
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  frame(menu)
  mock.reset()
  frame(menu)
  eq(sidebarWidth(), 44, 'collapsed width')
  eq(sidebarLabels(), '', 'no labels collapsed')
  eq(mock.counts.SetNextWindowScroll, nil, 'collapsing the sidebar preserves scroll')
  eq(mock.counts.ImDrawList_AddCircleFilled > 0, true, 'icons drawn')
  balanced()
  menu.toggle()
  menu.toggle()
  mock.reset()
  frame(menu)
  eq(sidebarWidth(), 44, 'still collapsed after reopening')
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  frame(menu)
  mock.reset()
  frame(menu)
  eq(sidebarWidth(), 200, 'expanded again')
end)

case('page switching works with the sidebar collapsed', function()
  local menu = openMenu()
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  frame(menu)
  for _, page in ipairs(PAGES) do
    selectPage(menu, page)
    frame(menu)
    eq(drawnPage(), page, 'collapsed ' .. page)
    eq(sidebarWidth(), 44, 'collapsed')
    balanced()
  end
end)

local function sizes()
  local beginAt = firstIndex('Begin')
  local sizeAt = firstIndex('SetNextWindowSize')
  local constraintAt = firstIndex('SetNextWindowSizeConstraints')
  assert(sizeAt and sizeAt < beginAt, 'default size before Begin')
  assert(constraintAt and constraintAt < beginAt, 'constraints before Begin')
  eq(mock.calls[sizeAt].args[2], ui_imgui.Cond_FirstUseEver, 'default only on first use')
  local min, max = unpack(mock.calls[constraintAt].args)
  return min, mock.calls[sizeAt].args[1], max
end

case('window size: opens at 880 x 600, min fits the sidebar and minimum content, max caps at 1.6x', function()
  local menu = openMenu()
  frame(menu)
  local min, default, max = sizes()
  eq(default.x, 880, 'default width') eq(default.y, 600, 'default height')
  eq(min.x, 200 + 2 * 12 + 2 + 300, 'min width: sidebar, insets, border, minimum content')
  near(max.x, 880 * 1.6, 'max width')
  near(max.y, 600 * 1.6, 'max height')
  eq(mock.calls[firstIndex('Begin')].args[1], 'beam.ng(l) fun###beamnglfun_menu', 'visible title kept, new ID')
end)

-- Every sized widget drawn this frame, as "name width".
local function widths()
  local list = {}
  for _, c in ipairs(mock.calls) do
    local w
    if c.name == 'Button' or c.name == 'InvisibleButton' then w = c.args[2] and c.args[2].x
    elseif c.name == 'SetNextItemWidth' then w = c.args[1]
    elseif c.name == 'BeginChild1' and c.child then w = c.args[2].x end
    if w then list[#list + 1] = { c.name .. ' ' .. tostring(c.args[1]), w } end
  end
  return list
end

case('every page fits the minimum content width without clipping and uses two columns at the default size', function()
  installFakeEarth()
  local menu = openMenu()
  for _, page in ipairs(PAGES) do
    selectPage(menu, page)
    mock.region.x = 300
    frame(menu)
    balanced()
    for _, w in ipairs(widths()) do
      if w[2] > 300 or w[2] <= 0 then error(page .. ': ' .. w[1] .. ' is ' .. w[2] .. ' wide in a 300 px region') end
    end
    eq(cardTitles(), page == 'GPS' and 'Destination, Position, Takeover' or CARDS[page], page .. ' stacked order')
    mock.reset()
    -- Content child at the default size: 880 - 200 sidebar - 2 border - 2 x 12 insets.
    mock.region.x = 654
    frame(menu)
    balanced()
    -- Spawn splits its Vehicles card, inside the card's 12 px right padding.
    local inner = page == 'Spawn' and 654 - 12 or 654
    local split = firstIndex('SetCursorPosX', 1, function(c) return c.args[1] == math.floor((inner - 9) / 2) + 9 end)
    if page == 'Keys' then eq(split, nil, 'Keys rows use the full width')
    else assert(split, page .. ' draws two columns at the default size') end
  end
end)

case('window size: the minimum is narrower collapsed and every size respects a small display', function()
  local menu = openMenu()
  frame(menu)
  local expanded = sizes()
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  frame(menu)
  mock.reset()
  frame(menu)
  local collapsed, default = sizes()
  eq(expanded.x - collapsed.x, 200 - 44, 'collapsed frees the sidebar width')
  eq(collapsed.y, expanded.y, 'same minimum height')
  eq(default.x, 880, 'default stays the reference width')
  mock.reset()
  mock.script('GetMainViewport', { Size = { x = 500, y = 300 } })
  frame(menu)
  local min, def, max = sizes()
  for _, v in ipairs({ min, def, max }) do
    assert(v.x <= 500 and v.y <= 300, string.format('size %dx%d exceeds the display', v.x, v.y))
  end
  assert(min.x <= def.x and def.x <= max.x and min.y <= def.y and def.y <= max.y, 'min <= default <= max')
  eq(def.x, 500 - 80, 'default capped to display minus margin')
  balanced()
end)

if failures > 0 then os.exit(1) end
