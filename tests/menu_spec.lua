-- Run from the repo root: luajit tests/menu_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local mock = require('tests.mock_imgui')

local logs = {}
_G.log = function(level, tag, msg) logs[#logs + 1] = { level = level, tag = tag, msg = msg } end

local failures = 0
local function case(name, fn)
  mock.install()
  logs = {}
  local ok, err = pcall(fn)
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function balanced() local ok, what = mock.balanced() if not ok then error('unbalanced ' .. what, 2) end end
local function readFile(path) local f = assert(io.open(path, 'rb')) local s = f:read('*a') f:close() return s end
local function sawText(s)
  for _, c in ipairs(mock.calls) do if c.name == 'Text' and c.args[1] == s then return true end end
  return false
end

-- Fresh extension per case so state never leaks between cases.
local function freshExt()
  package.loaded['ballmgTrainer'] = nil
  return dofile('./mod/lua/ge/extensions/ballmgTrainer.lua')
end
local menu = require('ge/extensions/ballmg/menu')

case('extension starts closed and draws nothing', function()
  local ext = freshExt()
  eq(ext.state.open, false)
  ext.onUpdate()
  eq(#mock.calls, 0, 'imgui calls')
end)

case('toggle opens then closes; open/close work', function()
  local ext = freshExt()
  ext.toggle() eq(ext.state.open, true)
  ext.onUpdate()
  assert(mock.counts.Begin == 1, 'window drawn while open')
  ext.toggle() eq(ext.state.open, false)
  ext.open() eq(ext.state.open, true)
  ext.close() eq(ext.state.open, false)
end)

for _, p in ipairs({ { 'vehicle', 'Vehicle' }, { 'world', 'World' }, { 'settings', 'Settings' } }) do
  case('page ' .. p[1] .. ' draws balanced', function()
    local s = menu.defaults()
    s.open, s.page = true, p[1]
    menu.draw(s)
    balanced()
    eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
    assert(sawText(p[2]), 'header ' .. p[2])
  end)
end

case('toggle change lands in state', function()
  local s = menu.defaults()
  s.open = true
  mock.script('Checkbox', mock.flip)
  menu.draw(s)
  eq(s.vehicle.freezeDamage, true)
  eq(s.vehicle.infiniteFuel, false)
end)

case('slider change lands in state', function()
  local s = menu.defaults()
  s.open, s.page = true, 'world'
  mock.script('SliderFloat', mock.setTo(18.5))
  menu.draw(s)
  eq(s.world.timeOfDay, 18.5)
end)

case('Reset to defaults restores values', function()
  local s = menu.defaults()
  s.open, s.page = true, 'settings'
  s.vehicle.enginePower, s.world.weather, s.settings.showOnStartup = 2.5, 'Rain', true
  mock.script('Button', true)
  menu.draw(s)
  local d = menu.defaults()
  eq(s.vehicle.enginePower, d.vehicle.enginePower)
  eq(s.world.weather, d.world.weather)
  eq(s.settings.showOnStartup, d.settings.showOnStartup)
  eq(s.page, 'settings', 'page kept')
  eq(s.open, true, 'still open')
  balanced()
end)

case('draw error is caught, logged once, closes menu', function()
  local ext = freshExt()
  ext.open()
  mock.script('Text', function() error('boom') end)
  ext.onUpdate()
  eq(ext.state.open, false)
  eq(#logs, 1, 'log count')
  eq(logs[1].level, 'E')
  assert(logs[1].msg:find('boom'), 'message names the error')
  balanced()
  local calls = #mock.calls
  ext.onUpdate()
  eq(#logs, 1, 'no log spam')
  eq(#mock.calls, calls, 'no further drawing')
end)

-- Minimal strict JSON decoder (no JSON library ships with plain luajit); errors on malformed input.
local function parse(path)
  local src, i = readFile(path), 1
  local function ws() i = src:find('[^ \t\r\n]', i) or #src + 1 end
  local function fail(m) error(path .. ': ' .. m .. ' at ' .. i, 0) end
  local value
  local function str()
    local j = src:find('"', i + 1, true)
    while j and src:sub(j - 1, j - 1) == '\\' do j = src:find('"', j + 1, true) end
    if not j then fail('unterminated string') end
    local s = src:sub(i + 1, j - 1):gsub('\\(.)', '%1')
    i = j + 1
    return s
  end
  local function seq(close, item)
    i = i + 1 ws()
    if src:sub(i, i) == close then i = i + 1 return end
    while true do
      item() ws()
      local c = src:sub(i, i) i = i + 1
      if c == close then return end
      if c ~= ',' then fail('expected , or ' .. close) end
      ws()
    end
  end
  function value()
    ws()
    local c = src:sub(i, i)
    if c == '{' then
      local t = {}
      seq('}', function()
        if src:sub(i, i) ~= '"' then fail('expected key') end
        local k = str() ws()
        if src:sub(i, i) ~= ':' then fail('expected :') end
        i = i + 1
        t[k] = value()
      end)
      return t
    elseif c == '[' then
      local t = {}
      seq(']', function() t[#t + 1] = value() end)
      return t
    elseif c == '"' then return str()
    else
      local lit = src:match('^[%w%.%-+]+', i)
      if not lit then fail('unexpected character') end
      i = i + #lit
      if lit == 'true' then return true elseif lit == 'false' then return false elseif lit == 'null' then return nil end
      return tonumber(lit) or fail('bad literal ' .. lit)
    end
  end
  local v = value() ws()
  if i <= #src then fail('trailing data') end
  return v
end

case('action and binding JSON parse; onDown names a real export', function()
  local action = parse('mod/lua/ge/extensions/core/input/actions/ballmgTrainer.json').ballmgTrainer_toggle
  assert(action, 'ballmgTrainer_toggle action')
  eq(action.ctx, 'tlua')
  assert(action.title ~= '' and action.desc ~= '', 'title and desc')
  local fn = action.onDown:match('^extensions%.ballmgTrainer%.(%w+)%(%)$')
  assert(fn, 'onDown shape: ' .. action.onDown)
  eq(type(freshExt()[fn]), 'function', 'extension exports ' .. fn)
  local map = parse('mod/settings/inputmaps/keyboard_ballmgTrainer.json')
  eq(map.bindings[1].action, 'ballmgTrainer_toggle')
  eq(map.bindings[1].control, 'f6')
end)

case('modScript sets manual unload then loads ballmgTrainer', function()
  local order = {}
  _G.setExtensionUnloadMode = function(...) order[#order + 1] = { 'mode', ... } end
  _G.extensions = { load = function(...) order[#order + 1] = { 'load', ... } end }
  dofile('./mod/scripts/ballmg_trainer/modScript.lua')
  eq(#order, 2)
  eq(order[1][1], 'mode') eq(order[1][2], 'ballmgTrainer') eq(order[1][3], 'manual')
  eq(order[2][1], 'load') eq(order[2][2], 'ballmgTrainer')
end)

if failures > 0 then print(failures .. ' failed') os.exit(1) end
print('all passed')
