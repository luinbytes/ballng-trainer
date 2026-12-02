-- Run from the repo root: luajit tests/arc_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local ffi = require('ffi')
local mock = require('tests.mock_imgui')
local arc = require('ge/extensions/beamnglfun/arc')

local ARC_PATH = './mod/lua/ge/extensions/beamnglfun/arc.lua'
local MENU_PATH = './mod/lua/ge/extensions/beamnglfun/menu.lua'
local GAME_LUA = (os.getenv('HOME') or '') .. '/.local/share/Steam/steamapps/common/BeamNG.drive/lua/common/extensions/ui/'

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
local function ptr(v) return { [0] = v } end
local function boom() error('boom') end

local function firstIndex(name, from, pred)
  for i = from or 1, #mock.calls do
    local c = mock.calls[i]
    if c.name == name and (not pred or pred(c)) then return i end
  end
end

-- Runs bodyFn inside arc.window, expects the error to be re-raised and imgui to be balanced.
local function expectUnwind(bodyFn)
  local ok, err = pcall(arc.window, 'T', ptr(true), bodyFn)
  eq(ok, false, 'window re-raises')
  assert(tostring(err):find('boom'), 'original error is re-raised: ' .. tostring(err))
  balanced()
  eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
end

case('push/pop style balance', function()
  arc.pushStyle()
  assert(mock.counts.PushStyleColor2 > 0 and (mock.counts.PushStyleVar1 + mock.counts.PushStyleVar2) > 0)
  arc.popStyle()
  eq(mock.counts.PopStyleColor, mock.counts.PushStyleColor2, 'colors')
  eq(mock.counts.PopStyleVar, mock.counts.PushStyleVar1 + mock.counts.PushStyleVar2, 'vars')
  balanced()
end)

case('window draws nothing when closed', function()
  local called = false
  arc.window('T', ptr(false), function() called = true end)
  eq(called, false)
  eq(#mock.calls, 0, 'imgui calls')
end)

case('window runs body with its arguments and stays open', function()
  local open, got = ptr(true), nil
  arc.window('T', open, function(a, b) got = a + b end, 2, 3)
  eq(got, 5)
  eq(open[0], true)
  eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
  eq(mock.calls[firstIndex('Begin')].args[2], open, 'Begin gets the caller pointer')
  local size = mock.calls[firstIndex('SetNextWindowSize')].args[1]
  eq(size.x, 880) eq(size.y, 600)
  balanced()
end)

case('window close button clears the caller pointer', function()
  mock.script('Begin', function(_, p) p[0] = false return true end)
  local open = ptr(true)
  arc.window('T', open, function() end)
  eq(open[0], false)
  balanced()
end)

case('window skips body when Begin returns false but still ends', function()
  mock.script('Begin', false)
  local called = false
  arc.window('T', ptr(true), function() called = true end)
  eq(called, false)
  eq(mock.counts.End, 1)
  balanced()
end)

case('unwind: error in the window body', function()
  expectUnwind(boom)
end)

case('unwind: error with sidebar content children open', function()
  expectUnwind(function() arc.sidebar({ { id = 'a', label = 'A' } }) boom() end)
  eq(mock.counts.EndChild, 3, 'sidebar + content + inner closed')
end)

case('unwind: error inside a sidebar row (id and style color)', function()
  mock.script('Selectable1', boom)
  expectUnwind(function() arc.sidebar({ { id = 'a', label = 'A' } }, 'a') end)
end)

case('unwind: error inside a card (channels, group, id)', function()
  expectUnwind(function() arc.card('C', boom) end)
  eq(mock.counts.ImDrawList_ChannelsMerge, 1)
  eq(mock.counts.EndGroup, 1)
end)

case('unwind: error inside a list child nested in a card', function()
  expectUnwind(function()
    arc.sidebar({ { id = 'a', label = 'A' } })
    arc.card('C', function() arc.list('l', 100, 50, boom) end)
  end)
  eq(mock.counts.EndChild, 4, 'sidebar, content, inner, list')
end)

case('unwind: error inside muted text (style color and text wrap)', function()
  mock.script('TextUnformatted', boom)
  expectUnwind(function() arc.card('C', function() arc.text('x', true) end) end)
  eq(mock.counts.PopTextWrapPos, 1)
end)

case('unwind: error inside toggle, slider, and input rows', function()
  for _, fn in ipairs({ 'Checkbox', 'IsItemDeactivatedAfterEdit', 'InputText' }) do
    mock.reset()
    mock.script(fn, boom)
    expectUnwind(function()
      arc.card('C', function()
        arc.toggle('t', ptr(false))
        arc.slider('s', ptr(0), 0, 1)
        arc.input('i', ffi.new('char[8]'), 8)
      end)
    end)
  end
end)

case('mock reports out-of-order and unmatched closes as unbalanced', function()
  ui_imgui.End()
  local ok, why = mock.balanced()
  eq(ok, false) assert(why:find('End'), 'reason names End: ' .. tostring(why))
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.EndChild() ui_imgui.End()
  ok, why = mock.balanced()
  eq(ok, false) assert(why:find('EndChild'), 'reason names EndChild: ' .. tostring(why))
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.PushID1('a') ui_imgui.End() ui_imgui.PopID()
  eq((mock.balanced()), false, 'wrong nesting order')
  mock.reset()
  ui_imgui.PushTextWrapPos(0) ui_imgui.BeginGroup() ui_imgui.PopTextWrapPos() ui_imgui.EndGroup()
  eq((mock.balanced()), false, 'text wrap crossing a group')
  mock.reset()
  ui_imgui.PopStyleColor(1)
  eq((mock.balanced()), false, 'pop without push')
  mock.reset()
  ui_imgui.PushStyleVar1(1, 1)
  eq((mock.balanced()), false, 'style var left pushed')
  mock.reset()
  ui_imgui.Begin('x')
  eq((mock.balanced()), false, 'left open')
  mock.reset()
  ui_imgui.Begin('x') ui_imgui.BeginCombo('c', '') ui_imgui.PushStyleColor2(1, {}) ui_imgui.PopStyleColor(1) ui_imgui.End()
  eq((mock.balanced()), true, 'closed combo needs no EndCombo')
  mock.reset()
  mock.script('BeginCombo', true)
  ui_imgui.Begin('x') ui_imgui.BeginCombo('c', '') ui_imgui.EndCombo() ui_imgui.End()
  eq((mock.balanced()), true, 'nested properly')
end)

case('toggle edits the caller pointer and returns changed', function()
  local p = ptr(false)
  mock.script('Checkbox', function(id, q) eq(id, '##On') eq(q, p) return mock.flip(id, q) end)
  eq(arc.toggle('On', p), true)
  eq(p[0], true)
  eq(arc.toggle('On', p), false, 'unchanged')
  eq(p[0], true)
  balanced()
end)

case('slider reports changed and released separately', function()
  local p = ptr(1)
  mock.script('SliderFloat', function(id, q, min, max, fmt)
    eq(id, '##V') eq(q, p) eq(min, 0) eq(max, 5) eq(fmt, 'x%.2f')
    q[0] = 2.5 return true
  end)
  local changed, released = arc.slider('V', p, 0, 5, 'x%.2f')
  eq(changed, true) eq(released, false)
  eq(p[0], 2.5)
  mock.script('IsItemDeactivatedAfterEdit', true)
  changed, released = arc.slider('V', p, 0, 5)
  eq(changed, false) eq(released, true)
  eq(mock.calls[firstIndex('SliderFloat', firstIndex('IsItemDeactivatedAfterEdit') + 1)].args[5], '%.2f', 'default format')
  eq(mock.counts.SetNextItemWidth, 2)
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], arc.theme.fieldWidth)
  balanced()
end)

case('input edits the caller buffer and fills the row', function()
  local buf = ffi.new('char[16]')
  mock.script('InputText', function(id, b, size) eq(id, '##Filter') eq(size, 16) ffi.copy(b, 'etk') return true end)
  eq(arc.input('Filter', buf, 16), true)
  eq(ffi.string(buf), 'etk')
  -- avail 400 - padding = right edge 388; label 'Filter' is 42 px + 8 gap.
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], 400 - arc.theme.padding - (6 * 7 + 8), 'input width')
  eq(arc.input('Filter', buf, 16), false)
  balanced()
end)

case('row shows the label before ##id and keys the control by the full label', function()
  arc.toggle('Shown##key', ptr(false))
  eq(mock.calls[firstIndex('TextUnformatted')].args[1], 'Shown')
  eq(mock.calls[firstIndex('Checkbox')].args[1], '##Shown##key')
end)

case('button returns clicked and keeps the label as given', function()
  eq(arc.button('Go'), false)
  mock.script('Button', true)
  eq(arc.button('Press a key...##act'), true)
  eq(mock.calls[2].args[1], 'Press a key...##act')
  eq(mock.calls[2].args[2], nil, 'sized to the label')
end)

case('sameLine puts the next widget on the current row', function()
  arc.button('a') arc.sameLine() arc.button('b')
  eq(mock.calls[2].name, 'SameLine')
end)

case('text is drawn unformatted, wrapped, and optionally muted', function()
  arc.text('100% done %s')
  eq(mock.counts.Text, nil, 'no printf text call')
  eq(mock.calls[firstIndex('TextUnformatted')].args[1], '100% done %s')
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 400 - arc.theme.padding, 'wraps at the right padding')
  eq(mock.counts.PushStyleColor2, nil, 'plain text keeps the color')
  arc.text('m', true)
  eq(mock.counts.PushStyleColor2, 1)
  local color = mock.calls[firstIndex('PushStyleColor2')].args[2]
  eq(color.x, arc.theme.colors.muted[1], 'muted color')
  balanced()
end)

case('list opens a bordered child and draws rows only when visible', function()
  local drawn = 0
  arc.list('models', 120, 300, function() drawn = drawn + 1 end)
  local c = mock.calls[firstIndex('BeginChild1')]
  eq(c.args[1], 'models') eq(c.args[2].x, 120) eq(c.args[2].y, 300) eq(c.args[3], true)
  mock.script('BeginChild1', false)
  arc.list('configs', nil, 300, function() drawn = drawn + 1 end)
  eq(drawn, 1, 'clipped list skips rows')
  eq(mock.calls[firstIndex('BeginChild1', 3, function(x) return x.args[1] == 'configs' end)].args[2].x,
    400 - arc.theme.padding, 'nil width fills to the padding')
  eq(mock.counts.EndChild, 2)
  balanced()
end)

case('selectable returns clicked', function()
  eq(arc.selectable('a##1', false), false)
  mock.scriptLabel('Selectable1', 'b##2', true)
  eq(arc.selectable('b##2', true), true)
  eq(mock.calls[2].args[2], true, 'selected flag passed')
end)

case('sidebar defaults to first item', function()
  local items = { { id = 'a', label = 'A' }, { id = 'b', label = 'B' } }
  eq(arc.sidebar(items), 'a')
  eq(arc.sidebar(items, 'gone'), 'a', 'unknown page falls back')
  eq(mock.counts.BeginChild1, 6, 'sidebar + content + inner child, twice')
end)

case('sidebar returns visible=false when the content child is clipped', function()
  local items = { { id = 'a', label = 'A' } }
  local _, visible = arc.sidebar(items)
  eq(visible, true)
  mock.script('BeginChild1', true)   -- sidebar
  mock.script('BeginChild1', true)   -- content
  mock.script('BeginChild1', false)  -- inner
  local page
  page, visible = arc.sidebar(items)
  eq(page, 'a') eq(visible, false)
end)

case('sidebar keeps a valid page and selects the clicked row', function()
  local items = { { id = 'a', label = 'A' }, { id = 'b', label = 'B' } }
  eq(arc.sidebar(items, 'b'), 'b')
  mock.scriptLabel('Selectable1', 'B', true)
  eq(arc.sidebar(items, 'a'), 'b')
  -- Only the row of the page drawn this frame is highlighted.
  local accents = 0
  for _, c in ipairs(mock.calls) do if c.name == 'PushStyleColor2' and c.args[1] == ui_imgui.Col_Text then accents = accents + 1 end end
  eq(accents, 2, 'one highlighted row per frame')
end)

case('sidebar rows are inset by the theme padding', function()
  local pad = arc.theme.padding
  arc.sidebar({ { id = 'a', label = 'A' }, { id = 'b', label = 'B' } })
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
  eq(mock.calls[child].args[2].x, arc.theme.sidebarWidth, 'sidebar width')
end)

case('content region is inset by the theme padding', function()
  local pad = arc.theme.padding
  arc.sidebar({ { id = 'a', label = 'A' } })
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
  arc.window('T', ptr(true), function() arc.sidebar({ { id = 'a', label = 'A' } }) end)
  eq(mock.counts.BeginChild1, 3, 'sidebar + content + inner')
  balanced()
end)

case('header draws the title unformatted; card passes its arguments', function()
  arc.header('50% Page')
  eq(mock.calls[firstIndex('TextUnformatted')].args[1], '50% Page')
  local got
  arc.card('Card', function(v) got = v end, 7)
  eq(got, 7)
  balanced()
end)

local function readFile(path) local f = io.open(path, 'rb') if not f then return nil end local s = f:read('*a') f:close() return s end

case('every ui_imgui name arc.lua and menu.lua use exists in the game binding', function()
  local a = readFile(GAME_LUA .. 'imgui_luaintf.lua')
  local b = readFile(GAME_LUA .. 'imgui_custom_luaintf.lua')
  if not (a and b) then skip('game imgui binding not found at ' .. GAME_LUA) end
  local real = {}
  for _, src in ipairs({ a, b }) do
    for n in src:gmatch('function%s+M%.([%w_]+)') do real[n] = true end
    for n in src:gmatch('\n%s*M%.([%w_]+)%s*=') do real[n] = true end
  end
  local used, missing = {}, {}
  for _, path in ipairs({ ARC_PATH, MENU_PATH }) do
    for n in readFile(path):gmatch('%f[%w_]im%.([%w_]+)') do used[n] = true end
  end
  for n in pairs(used) do if not real[n] then missing[#missing + 1] = n end end
  table.sort(missing)
  if #missing > 0 then error('missing from game binding: ' .. table.concat(missing, ', ')) end
  local count = 0 for _ in pairs(used) do count = count + 1 end
  assert(count > 20, 'sanity: found ' .. count .. ' names')
end)

case('mock defines every name arc.lua uses', function()
  -- Exercise the full surface so an undefined mock name errors.
  arc.window('T', ptr(true), function()
    arc.sidebar({ { id = 'a', label = 'A' } })
    arc.header('H')
    arc.card('C', function()
      arc.toggle('t', ptr(true))
      arc.slider('s', ptr(0), 0, 1)
      arc.input('i', ffi.new('char[8]'), 8)
      arc.button('b')
      arc.sameLine()
      arc.text('x')
      arc.text('y', true)
      arc.list('l', nil, 50, function() arc.selectable('r', true) end)
    end)
  end)
  balanced()
end)

if failures > 0 then print(failures .. ' failed, ' .. skipped .. ' skipped') os.exit(1) end
print('all passed, ' .. skipped .. ' skipped')
