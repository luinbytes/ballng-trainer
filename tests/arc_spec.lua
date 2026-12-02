-- Run from the repo root: luajit tests/arc_spec.lua
package.path = './?.lua;./mod/lua/ge/extensions/?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local arc = require('ballmg.arc')

local ARC_PATH = './mod/lua/ge/extensions/ballmg/arc.lua'
local GAME_LUA = '/home/lu/.local/share/Steam/steamapps/common/BeamNG.drive/lua/common/extensions/ui/'

local failures, skipped = 0, 0
-- A case that cannot run here raises skip(reason): it prints one SKIP line and no PASS line.
local function skip(reason) error({ skip = reason }, 0) end
local function case(name, fn)
  mock.install()
  local ok, err = pcall(fn)
  if ok then print('PASS ' .. name)
  elseif type(err) == 'table' and err.skip then skipped = skipped + 1 print('SKIP ' .. name .. ': ' .. err.skip)
  else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function balanced() local ok, what = mock.balanced() if not ok then error('unbalanced ' .. what, 2) end end

case('push/pop style balance', function()
  arc.pushStyle()
  assert(mock.counts.PushStyleColor2 > 0 and (mock.counts.PushStyleVar1 + mock.counts.PushStyleVar2) > 0)
  arc.popStyle()
  eq(mock.counts.PopStyleColor, mock.counts.PushStyleColor2, 'colors')
  eq(mock.counts.PopStyleVar, mock.counts.PushStyleVar1 + mock.counts.PushStyleVar2, 'vars')
end)

case('window draws nothing when closed', function()
  local called = false
  arc.window('T', { open = false }, function() called = true end)
  eq(called, false)
  eq(#mock.calls, 0, 'imgui calls')
end)

case('window runs body and stays open', function()
  local state, called = { open = true }, false
  arc.window('T', state, function() called = true end)
  eq(called, true)
  eq(state.open, true)
  eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
  balanced()
end)

case('window sets open=false when user closes it', function()
  mock.script('Begin', function(_, ptr) ptr[0] = false return true end)
  local state = { open = true }
  arc.window('T', state, function() end)
  eq(state.open, false)
  balanced()
end)

case('window stays balanced when bodyFn errors', function()
  local ok, err = pcall(arc.window, 'T', { open = true }, function()
    arc.sidebar({ { id = 'a', label = 'A' } }, {})
    error('boom')
  end)
  eq(ok, false)
  assert(tostring(err):find('boom'), 'original error is re-raised')
  balanced()
  eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
end)

case('card stays balanced when bodyFn errors', function()
  local ok, err = pcall(arc.window, 'T', { open = true }, function()
    arc.card('C', function() error('boom') end)
  end)
  eq(ok, false)
  assert(tostring(err):find('boom'), 'original error is re-raised')
  balanced()
end)

case('window unwinds widget scopes left open by an error', function()
  local ok = pcall(arc.window, 'T', { open = true }, function()
    arc.sidebar({ { id = 'a', label = 'A' } }, {})
    arc.card('C', function()
      mock.script('BeginCombo', true)
      mock.script('Selectable1', function() error('boom') end)
      arc.dropdown('d', { d = 'a' }, 'd', { 'a' })
    end)
  end)
  eq(ok, false)
  balanced()
  eq(mock.counts.EndCombo, 1)
  eq(mock.counts.ImDrawList_ChannelsMerge, 1)
end)

case('mock reports out-of-order and unmatched closes as unbalanced', function()
  ui_imgui.End()
  local ok, why = mock.balanced()
  eq(ok, false) assert(why:find('End'), 'reason names End: ' .. tostring(why))
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.EndCombo() ui_imgui.End()
  ok, why = mock.balanced()
  eq(ok, false) assert(why:find('EndCombo'), 'reason names EndCombo: ' .. tostring(why))
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.PushID1('a') ui_imgui.End() ui_imgui.PopID()
  eq((mock.balanced()), false, 'wrong nesting order')
  mock.reset()
  ui_imgui.PopStyleColor(1)
  eq((mock.balanced()), false, 'pop without push')
  mock.reset()
  ui_imgui.Begin('x')
  eq((mock.balanced()), false, 'left open')
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.BeginCombo('c', '') ui_imgui.PushStyleColor2(1, {}) ui_imgui.PopStyleColor(1) ui_imgui.End()
  eq((mock.balanced()), true, 'closed-combo needs no EndCombo')
  mock.reset()
  mock.script('BeginCombo', true)
  ui_imgui.Begin('x') ui_imgui.BeginCombo('c', '') ui_imgui.EndCombo() ui_imgui.End()
  eq((mock.balanced()), true, 'nested properly')
end)

case('window skips body when Begin returns false but still ends', function()
  mock.script('Begin', false)
  local called = false
  arc.window('T', { open = true }, function() called = true end)
  eq(called, false)
  balanced()
end)

case('toggle writes back and returns changed', function()
  local t = { on = false }
  mock.script('Checkbox', mock.flip)
  eq(arc.toggle('On', t, 'on'), true)
  eq(t.on, true)
  eq(arc.toggle('On', t, 'on'), false, 'unchanged')
  eq(t.on, true)
  balanced()
end)

case('slider writes back and returns changed', function()
  local t = { v = 1 }
  mock.script('SliderFloat', function(_, ptr, min, max, fmt) ptr[0] = 2.5 eq(fmt, '%.2f') return true end)
  eq(arc.slider('V', t, 'v', 0, 5), true)
  eq(t.v, 2.5)
  eq(arc.slider('V', t, 'v', 0, 5, '%.0f'), false)
  eq(t.v, 2.5)
end)

case('dropdown writes back and returns changed', function()
  local t = { m = 'a' }
  local opts = { 'a', 'b', 'c' }
  mock.script('BeginCombo', function(_, preview) eq(preview, 'a') return true end)
  mock.script('Selectable1', false)  -- a
  mock.script('Selectable1', true)   -- b
  eq(arc.dropdown('M', t, 'm', opts), true)
  eq(t.m, 'b')
  eq(mock.counts.EndCombo, 1)
  eq(arc.dropdown('M', t, 'm', opts), false, 'closed combo')
  eq(t.m, 'b')
  eq(mock.counts.EndCombo, 1, 'EndCombo only after open combo')
end)

case('button returns clicked', function()
  eq(arc.button('Go'), false)
  mock.script('Button', true)
  eq(arc.button('Go'), true)
end)

case('sidebar defaults to first item', function()
  local items = { { id = 'a', label = 'A' }, { id = 'b', label = 'B' } }
  local s = {}
  eq(arc.sidebar(items, s), 'a')
  eq(s.page, 'a')
  eq(mock.counts.BeginChild1, 3, 'sidebar + content + inner child')
end)

case('sidebar returns visible=false when the content child is clipped', function()
  local items = { { id = 'a', label = 'A' } }
  local _, visible = arc.sidebar(items, {})
  eq(visible, true)
  mock.script('BeginChild1', true)   -- sidebar
  mock.script('BeginChild1', true)   -- content
  mock.script('BeginChild1', false)  -- inner
  local page
  page, visible = arc.sidebar(items, {})
  eq(page, 'a') eq(visible, false)
end)

case('sidebar keeps a valid page and selects clicked row', function()
  local items = { { id = 'a', label = 'A' }, { id = 'b', label = 'B' } }
  eq(arc.sidebar(items, { page = 'b' }), 'b')
  mock.script('Selectable1', false)
  mock.script('Selectable1', true)
  local s = { page = 'a' }
  eq(arc.sidebar(items, s), 'b')
  eq(s.page, 'b')
  eq(arc.sidebar(items, { page = 'gone' }), 'a', 'unknown page falls back')
end)

local function firstIndex(name, from, pred)
  for i = from or 1, #mock.calls do
    local c = mock.calls[i]
    if c.name == name and (not pred or pred(c)) then return i end
  end
end

case('sidebar rows are inset by the theme padding', function()
  local pad = arc.theme.padding
  arc.sidebar({ { id = 'a', label = 'A' }, { id = 'b', label = 'B' } }, {})
  local child = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_sidebar' end)
  local row = firstIndex('Selectable1', child)
  local top = firstIndex('SetCursorPosY', child)
  local indent = firstIndex('Indent', child)
  assert(top and top < row, 'top offset before first row')
  eq(mock.calls[top].args[1], pad, 'top padding')
  assert(indent and indent < row, 'left indent before first row')
  eq(mock.calls[indent].args[1], pad, 'left padding')
  -- Row width leaves the right padding free: avail.x (400) - pad.
  eq(mock.calls[row].args[4].x, 400 - pad, 'row width')
end)

case('content region is inset by the theme padding', function()
  local pad = arc.theme.padding
  arc.sidebar({ { id = 'a', label = 'A' } }, {})
  local outer = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_content' end)
  local pos = firstIndex('SetCursorPos', outer)
  local inner = firstIndex('BeginChild1', outer + 1, function(c) return c.args[1] == '##arc_content_inner' end)
  assert(pos and inner and pos < inner, 'inner child opens after cursor offset')
  eq(mock.calls[pos].args[1].x, pad, 'left padding')
  eq(mock.calls[pos].args[1].y, pad, 'top padding')
  local size = mock.calls[inner].args[2]
  eq(size.x, 400 - pad, 'right padding (avail.x - pad)')
  eq(size.y, 300 - pad, 'bottom padding (avail.y - pad)')
end)

case('window closes sidebar content children', function()
  arc.window('T', { open = true }, function() arc.sidebar({ { id = 'a', label = 'A' } }, {}) end)
  eq(mock.counts.BeginChild1, 3, 'sidebar + content + inner')
  balanced()
end)

case('header and card call through without error', function()
  arc.header('Page')
  local inner = false
  arc.card('Card', function() inner = true end)
  eq(inner, true)
  balanced()
end)

local function readFile(path) local f = io.open(path, 'rb') if not f then return nil end local s = f:read('*a') f:close() return s end

case('every ui_imgui name arc.lua uses exists in the game binding', function()
  local a = readFile(GAME_LUA .. 'imgui_luaintf.lua')
  local b = readFile(GAME_LUA .. 'imgui_custom_luaintf.lua')
  if not (a and b) then skip('game imgui binding not found at ' .. GAME_LUA) end
  local real = {}
  for _, src in ipairs({ a, b }) do
    for n in src:gmatch('function%s+M%.([%w_]+)') do real[n] = true end
    for n in src:gmatch('\n%s*M%.([%w_]+)%s*=') do real[n] = true end
  end
  local used, missing = {}, {}
  for n in readFile(ARC_PATH):gmatch('%f[%w_]im%.([%w_]+)') do used[n] = true end
  for n in pairs(used) do if not real[n] then missing[#missing + 1] = n end end
  table.sort(missing)
  if #missing > 0 then error('missing from game binding: ' .. table.concat(missing, ', ')) end
  local count = 0 for _ in pairs(used) do count = count + 1 end
  assert(count > 20, 'sanity: found ' .. count .. ' names')
end)

case('mock defines every name arc.lua uses', function()
  -- Exercise the full surface so an undefined mock name errors.
  arc.window('T', { open = true }, function()
    arc.sidebar({ { id = 'a', label = 'A' } }, {})
    arc.header('H')
    arc.card('C', function()
      arc.toggle('t', { x = true }, 'x')
      arc.slider('s', {}, 'v', 0, 1)
      arc.dropdown('d', { d = 'a' }, 'd', { 'a' })
      arc.button('b')
    end)
  end)
  balanced()
end)

if failures > 0 then print(failures .. ' failed, ' .. skipped .. ' skipped') os.exit(1) end
print('all passed, ' .. skipped .. ' skipped')
