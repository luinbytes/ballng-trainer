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
  if arc._depth then
    local depth = arc._depth()
    if depth ~= 0 then ok, err = false, tostring(err or '') .. ' unwind depth: ' .. depth end
  end
  if ok then print('PASS ' .. name)
  elseif type(err) == 'table' and err.skip then skipped = skipped + 1 print('SKIP ' .. name .. ': ' .. err.skip)
  else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function balanced() local ok, what = mock.balanced() if not ok then error('unbalanced ' .. what, 2) end end
local function ptr(v) return { [0] = v } end
local function boom() error('boom') end

-- One page whose widest row is two buttons; lines and fixed give its height.
local PAGE = { id = 'a', label = 'A', icon = 'car', lines = 10, fixed = 100, rows = { { 'Go', 'Stop' } } }
local LAYOUT = { pages = { PAGE } }

local function window(bodyFn, layout)
  arc.window('T', ptr(true), layout or LAYOUT, bodyFn)
end

local function sidebar(items, selected, collapsedPtr)
  local page, visible, nextPage
  window(function() page, visible, nextPage = arc.sidebar(items, selected, collapsedPtr) end)
  return page, visible, nextPage
end

local function firstIndex(name, from, pred)
  for i = from or 1, #mock.calls do
    local c = mock.calls[i]
    if c.name == name and (not pred or pred(c)) then return i end
  end
end

-- Runs bodyFn inside arc.window, expects the error to be re-raised and imgui to be balanced.
local function expectUnwind(bodyFn)
  local ok, err = pcall(arc.window, 'T', ptr(true), LAYOUT, bodyFn)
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
  arc.window('T', ptr(false), LAYOUT, function() called = true end)
  eq(called, false)
  eq(#mock.calls, 0, 'imgui calls')
end)

case('window runs body with its arguments and stays open', function()
  local open, got = ptr(true), nil
  arc.window('T', open, LAYOUT, function(a, b) got = a + b end, 2, 3)
  eq(got, 5)
  eq(open[0], true)
  eq(mock.counts.Begin, 1) eq(mock.counts.End, 1)
  eq(mock.calls[firstIndex('Begin')].args[2], open, 'Begin gets the caller pointer')
  balanced()
end)

-- Returns min, default, max of the last window frame and checks they were set before Begin.
local function windowSizes()
  local beginAt = firstIndex('Begin')
  local sizeAt, constraintAt = firstIndex('SetNextWindowSize'), firstIndex('SetNextWindowSizeConstraints')
  assert(sizeAt and sizeAt < beginAt, 'default size before Begin')
  assert(constraintAt and constraintAt < beginAt, 'constraints before Begin')
  eq(mock.calls[sizeAt].args[2], ui_imgui.Cond_FirstUseEver, 'default on first use only')
  local min, max = unpack(mock.calls[constraintAt].args)
  return min, mock.calls[sizeAt].args[1], max
end

case('window sizes come from the widest declared row and the tallest page', function()
  local t = arc.theme
  -- Mock metrics: 7 px per character, frame height 22, font 14. Row: 'Go' + 'Stop' buttons and a gap.
  local rowW = (2 * 7 + 20) + t.itemGap + (4 * 7 + 20)
  local chromeW = 4 * t.padding + t.scrollbarSize + 2
  local chromeH = 22 + 2 * t.padding + 2
  window(function() end)
  local min, default, max = windowSizes()
  eq(min.x, t.sidebarWidth + chromeW + rowW, 'min width')
  eq(min.y, chromeH + t.headerHeight + 2 * t.spacing + 22 + t.spacing, 'min height: header and one row')
  eq(default.x, min.x, 'default width')
  eq(default.y, chromeH + t.headerHeight + 2 * t.spacing + 10 * (22 + t.spacing) + 100, 'default height')
  eq(max.x, default.x * 1.6) eq(max.y, default.y * 1.6)
  local slider = { id = 'b', rows = { { slider = 'Longer slider label' } } }
  local toggle = { id = 'c', rows = { { toggle = string.rep('x', 50) } } }
  mock.reset()
  window(function() end, { pages = { PAGE, slider, toggle } })
  min = windowSizes()
  eq(min.x, t.sidebarWidth + chromeW + 50 * 7 + t.itemGap + 22, 'widest is the toggle row')
  mock.reset()
  window(function() end, { pages = { PAGE, slider } })
  min = windowSizes()
  eq(min.x, t.sidebarWidth + chromeW + 19 * 7 + t.itemGap + t.fieldWidth, 'slider row')
end)

case('window sizes follow the sidebar state and stay inside a small display', function()
  local collapsed = ptr(false)
  window(function() end, { pages = { PAGE }, collapsed = collapsed })
  local expanded = windowSizes()
  collapsed[0] = true
  mock.reset()
  window(function() end, { pages = { PAGE }, collapsed = collapsed })
  local narrow, default = windowSizes()
  eq(expanded.x - narrow.x, arc.theme.sidebarWidth - arc.theme.iconBarWidth, 'collapsed minimum')
  eq(default.x, expanded.x, 'default uses the expanded sidebar')
  mock.reset()
  mock.script('GetMainViewport', { Size = { x = 300, y = 200 } })
  window(function() end, { pages = { PAGE } })
  local min, def, max = windowSizes()
  eq(min.x, 300 - 80, 'min capped to display minus margin') eq(min.y, 200 - 80)
  eq(def.x, 220) eq(def.y, 120)
  eq(max.x, 300, 'max capped to the display') eq(max.y, 192)
  balanced()
end)

case('window opens without taking focus', function()
  window(function() end)
  local beginAt = firstIndex('Begin')
  local flags = mock.calls[beginAt].args[3]
  eq(bit.band(flags, ui_imgui.WindowFlags_NoFocusOnAppearing), ui_imgui.WindowFlags_NoFocusOnAppearing)
  eq(bit.band(flags, ui_imgui.WindowFlags_NoCollapse), ui_imgui.WindowFlags_NoCollapse)
end)

case('window close button clears the caller pointer', function()
  mock.script('Begin', function(_, p) p[0] = false return true end)
  local open = ptr(true)
  arc.window('T', open, LAYOUT, function() end)
  eq(open[0], false)
  balanced()
end)

case('window skips body when Begin returns false but still ends', function()
  mock.script('Begin', false)
  local called = false
  arc.window('T', ptr(true), LAYOUT, function() called = true end)
  eq(called, false)
  eq(mock.counts.End, 1)
  balanced()
end)

case('unwind: error in the window body', function()
  expectUnwind(boom)
end)

case('unwind: error before Begin releases partial theme without calling End', function()
  mock.script('PushStyleVar1', boom)
  local ok, err = pcall(window, function() end)
  eq(ok, false)
  assert(err:find('boom'))
  eq(mock.counts.Begin, nil) eq(mock.counts.End, nil)
  balanced()
end)

case('unwind: body error takes precedence over a cleanup error', function()
  mock.script('EndChild', function() end) -- sidebar
  mock.script('EndChild', function() error('cleanup error') end)
  expectUnwind(function()
    arc.sidebar({ { id = 'a', label = 'A' } })
    boom()
  end)
end)

case('unwind: error after a public theme push inside the body', function()
  expectUnwind(function()
    arc.pushStyle()
    boom()
  end)
end)

case('unwind: a content EndChild error is re-raised after cleanup', function()
  mock.script('EndChild', function() end) -- sidebar
  mock.script('EndChild', boom)
  expectUnwind(function() arc.sidebar({ { id = 'a', label = 'A' } }) end)
  eq(mock.counts.EndChild, 4, 'failed close is retried and outer content is closed')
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

case('mock rejects a color crossing its child and a merge on a different draw list', function()
  ui_imgui.Begin('w') ui_imgui.BeginChild1('c')
  ui_imgui.PushStyleColor2(ui_imgui.Col_Text, {})
  ui_imgui.EndChild() ui_imgui.PopStyleColor(1) ui_imgui.End()
  local ok, why = mock.balanced()
  eq(ok, false)
  assert(why:find('style color', 1, true), why)
  mock.reset()
  local dl = ui_imgui.GetWindowDrawList()
  ui_imgui.ImDrawList_ChannelsSplit(dl, 2)
  ui_imgui.ImDrawList_ChannelsMerge(ui_imgui.GetWindowDrawList())
  ok, why = mock.balanced()
  eq(ok, false)
  assert(why:find('different draw list', 1, true), why)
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

case('releasing a toggle label changes the pointer once', function()
  local p = ptr(false)
  local origin, size = { x = 20, y = 35 }, { x = 14, y = 14 }
  mock.script('GetItemRectMin', origin)
  mock.script('GetItemRectSize', size)
  mock.script('InvisibleButton', true)
  eq(arc.toggle('On', p), true, 'label release reports changed')
  eq(p[0], true, 'label click flips the pointer')
  eq(mock.calls[firstIndex('SetCursorScreenPos')].args[1], origin, 'hit box starts at the label')
  eq(mock.calls[firstIndex('InvisibleButton')].args[2], size, 'hit box matches the label size')
  eq(arc.toggle('On', p), false, 'next frame is unchanged')
  eq(p[0], true)
  balanced()
end)

case('pressing a toggle label leaves the pointer unchanged without a button click', function()
  local p = ptr(false)
  mock.script('IsItemClicked', true)
  mock.script('InvisibleButton', false)
  eq(arc.toggle('On', p), false, 'mouse-down reports no change')
  eq(p[0], false, 'mouse-down leaves the pointer unchanged')
  eq(arc.toggle('On', p), false, 'release outside the label reports no change')
  eq(p[0], false)
  balanced()
end)

case('checkbox change wins when the toggle label also fires', function()
  local p = ptr(false)
  mock.script('InvisibleButton', true)
  mock.script('Checkbox', mock.flip)
  eq(arc.toggle('On', p), true, 'both signals report one change')
  eq(p[0], true, 'both signals flip the pointer once')
  eq(mock.counts.InvisibleButton, 1, 'both controls were submitted')
  balanced()
end)

case('toggle labels have stable IDs distinct from their checkboxes and other labels', function()
  local function draw()
    window(function()
      arc.toggle('On', ptr(false))
      arc.toggle('Off', ptr(false))
    end)
  end
  draw()
  local first = firstIndex('InvisibleButton')
  assert(first, 'toggle label has its own button')
  local second = firstIndex('InvisibleButton', first + 1)
  local checkbox = firstIndex('Checkbox')
  local id = mock.calls[first].args[1]
  assert(id ~= mock.calls[checkbox].args[1], 'label and checkbox have distinct IDs')
  assert(id ~= mock.calls[second].args[1], 'different labels have distinct IDs')
  balanced()
  mock.reset()
  draw()
  eq(mock.calls[firstIndex('InvisibleButton')].args[1], id, 'label ID is stable across frames')
  balanced()
end)

case('unwind: error inside a toggle label button', function()
  mock.script('InvisibleButton', boom)
  expectUnwind(function() arc.card('C', function() arc.toggle('On', ptr(false)) end) end)
end)

case('slider reports changed and released separately', function()
  local p = ptr(1)
  mock.script('SliderFloat', function(id, q, min, max)
    eq(id, '##V') eq(q, p) eq(min, 0) eq(max, 5)
    q[0] = 2.5 return true
  end)
  local changed, released = arc.slider('V', p, 0, 5, 'x%.2f')
  eq(changed, true) eq(released, false)
  eq(p[0], 2.5)
  mock.script('IsItemDeactivatedAfterEdit', true)
  changed, released = arc.slider('V', p, 0, 5)
  eq(changed, false) eq(released, true)
  eq(mock.counts.SetNextItemWidth, 2)
  balanced()
end)

case('slider draws its value beside the grab, not under it', function()
  local p = ptr(-9.81)
  window(function() arc.card('C', function()
    arc.slider('Gravity', p, -20, 20, 'x%.2f')
  end) end)
  local slider = firstIndex('SliderFloat')
  eq(mock.calls[slider].args[5], '', 'slider frame shows no value text')
  local text = firstIndex('TextUnformatted', 1, function(c) return c.args[1] == 'x-9.81' end)
  assert(text and text < slider, 'value text drawn with the caller format before the slider')
  -- Value column fits the widest of min, max, current ('x-20.00' = 7 chars * 7 px); the slider gets the rest.
  local valueW, gap = 7 * 7, arc.theme.itemGap
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], arc.theme.fieldWidth - valueW - gap, 'slider width')
  local setX = firstIndex('SetCursorPosX')
  assert(setX and setX < text, 'value text positioned before drawing')
  eq(mock.calls[setX].args[1], valueW - 6 * 7, 'value text right-aligned in its column')
  local widest = arc._measure()
  eq(widest, 7 * 7 + arc.theme.itemGap + arc.theme.fieldWidth, 'row width unchanged by the value column')
  balanced()
  mock.reset()
  p[0] = 1
  arc.slider('Gravity', p, 0, 5)
  assert(firstIndex('TextUnformatted', 1, function(c) return c.args[1] == '1.00' end), 'default format %.2f')
end)

case('slider rounds the stored value to the format precision and clamps it', function()
  local function slide(v, fmt, min, max)
    local p = ptr(0)
    mock.script('SliderFloat', mock.setTo(v))
    local changed = arc.slider('R', p, min or -10, max or 10, fmt)
    eq(changed, true, 'changed')
    return p[0]
  end
  eq(slide(2.6, '%.0f'), 3, '%.0f up')
  eq(slide(0.4, '%.0f'), 0, '%.0f down')
  eq(slide(1.236, 'x%.2f'), 1.24, 'prefix')
  eq(slide(1.236, '%.2fx'), 1.24, 'suffix')
  eq(slide(1.26, 'speed %.1f km/h'), 1.3, 'prefix and suffix text')
  eq(slide(1.26, '100%% %.1f'), 1.3, 'literal %% skipped')
  eq(slide(1.1234567, '%f'), 1.123457, 'no precision means 6')
  eq(slide(1.236, nil), 1.24, 'default %.2f')
  eq(slide(4.96, '%.1f', 0, 4.95), 4.95, 'rounded above max is clamped')
  eq(slide(-0.04, '%.1f', 0, 1), 0, 'rounded below min is clamped')
  -- ctrl+click text entry reports the typed value as a change on the same frame, so it is rounded too
  local p = ptr(1)
  mock.script('SliderFloat', mock.setTo(7.77))
  arc.slider('R', p, 0, 10, '%.0f')
  eq(p[0], 8, 'typed value rounded')
  -- no change leaves the value alone
  p[0] = 1.234
  arc.slider('R', p, 0, 10, '%.0f')
  eq(p[0], 1.234, 'untouched without a change')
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

case('row hides the ID suffix and keys the control by the full label', function()
  for _, label in ipairs({ 'Shown##key', 'Shown###key' }) do
    mock.reset()
    arc.toggle(label, ptr(false))
    eq(mock.calls[firstIndex('TextUnformatted')].args[1], 'Shown')
    eq(mock.calls[firstIndex('Checkbox')].args[1], '##' .. label)
  end
end)

case('button returns clicked and keeps the label as given', function()
  eq(arc.button('Go'), false)
  mock.script('Button', true)
  eq(arc.button('Press a key...###act'), true)
  local second = mock.calls[firstIndex('Button', firstIndex('Button') + 1)]
  eq(second.args[1], 'Press a key...###act')
  eq(second.args[2], nil, 'sized to the label')
end)

case('list pushes a 1 px border for its child and pops it', function()
  window(function() arc.list('models', 120, 300, function() end) end)
  local beginAt = firstIndex('BeginChild1')
  local pushAt = firstIndex('PushStyleVar1', 1, function(c)
    return c.args[1] == ui_imgui.StyleVar_ChildBorderSize and c.args[2] == 1
  end)
  assert(pushAt and pushAt < beginAt, 'pushes a 1 px border before BeginChild1')
  local endAt = firstIndex('EndChild', beginAt)
  eq(mock.calls[endAt + 1].name, 'PopStyleVar')
  eq(mock.calls[endAt + 1].args[1], 1)
  balanced()
end)

case('sameLine puts the next widget on the current row', function()
  arc.button('a') arc.sameLine() arc.button('b')
  eq(mock.calls[firstIndex('Button') + 1].name, 'SameLine')
end)

case('buttons fill the row with equal widths and return the clicked index', function()
  local labels = { 'Go', 'Stop', 'Wait' }
  mock.scriptLabel('Button', 'Stop', true)
  eq(arc.buttons(labels), 2, 'clicked index')
  local width = math.floor((400 - arc.theme.padding - 2 * arc.theme.itemGap) / 3)
  local sizes, sameLines = {}, 0
  for _, c in ipairs(mock.calls) do
    if c.name == 'Button' then sizes[#sizes + 1] = c.args[2].x end
    if c.name == 'SameLine' then sameLines = sameLines + 1 eq(c.args[2], arc.theme.itemGap, 'gap') end
  end
  eq(#sizes, 3, 'buttons') eq(sameLines, 2, 'one row')
  for i = 1, 3 do eq(sizes[i], width, 'equal width ' .. i) end
  mock.reset()
  eq(arc.buttons(labels), nil, 'nothing clicked')
end)

case('buttons fall back to label widths when equal widths would cut a label', function()
  arc.buttons({ 'A', string.rep('x', 40) })
  for _, c in ipairs(mock.calls) do
    if c.name == 'Button' then eq(c.args[2].x, 0, 'sized to the label') end
  end
end)

case('field draws a muted label and a right-aligned value in its tone, wrapping a long value', function()
  arc.field('Mode', 'Roam', 'accent')
  local label, value = firstIndex('TextUnformatted'), firstIndex('TextUnformatted', firstIndex('TextUnformatted') + 1)
  eq(mock.calls[label].args[1], 'Mode') eq(mock.calls[value].args[1], 'Roam')
  local colors = {}
  for _, c in ipairs(mock.calls) do if c.name == 'PushStyleColor2' then colors[#colors + 1] = c.args[2].x end end
  eq(colors[1], arc.theme.colors.muted[1], 'muted label')
  eq(colors[2], arc.theme.colors.accent[1], 'value tone')
  local sameLine = mock.calls[firstIndex('SameLine')]
  eq(sameLine.args[1], 400 - arc.theme.padding - #'Roam' * 7, 'value pinned to the right edge')
  balanced()
  mock.reset()
  arc.field('Status', string.rep('long ', 20))
  eq(mock.counts.SameLine, nil, 'a long value wraps onto its own line')
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 400 - arc.theme.padding, 'wraps at the right padding')
  eq(mock.calls[firstIndex('PushStyleColor2', firstIndex('TextUnformatted'))].args[2].x, arc.theme.colors.text[1], 'default tone')
  balanced()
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
  eq(sidebar(items), 'a')
  eq(sidebar(items, 'gone'), 'a', 'unknown page falls back')
  eq(mock.counts.BeginChild1, 6, 'sidebar + content + inner child, twice')
end)

case('sidebar returns visible=false when the content child is clipped', function()
  local items = { { id = 'a', label = 'A' } }
  local _, visible = sidebar(items)
  eq(visible, true)
  mock.script('BeginChild1', true)   -- sidebar
  mock.script('BeginChild1', true)   -- content
  mock.script('BeginChild1', false)  -- inner
  local page
  page, visible = sidebar(items)
  eq(page, 'a') eq(visible, false)
end)

case('sidebar accent and returned page agree on the click frame', function()
  local items = { { id = 'a', label = 'A', icon = 'car' }, { id = 'b', label = 'B', icon = 'keys' } }
  local accent = arc.theme.colors.accent
  local function checkFrame(selected)
    local page, _, nextPage = sidebar(items, selected)
    -- The row color is the first GetColorU322 after each Selectable1 in the sidebar.
    local accents, row = {}, nil
    for _, c in ipairs(mock.calls) do
      if c.child == '##arc_sidebar' then
        if c.name == 'Selectable1' then row = c
        elseif c.name == 'GetColorU322' and row then
          local isAccent = c.args[1].x == accent[1] and c.args[1].y == accent[2]
          eq(row.args[2], isAccent, 'selection and accent agree')
          if isAccent then accents[#accents + 1] = row.args[1] end
          row = nil
        end
      end
    end
    eq(#accents, 1, 'one highlighted row')
    eq(accents[1], '##' .. page, 'highlight matches the returned page')
    mock.reset()
    return page, nextPage
  end
  eq(checkFrame('b'), 'b', 'keeps a valid page')
  mock.scriptLabel('Selectable1', '##b', true)
  local _, nextPage = checkFrame('a')
  eq(checkFrame(nextPage), 'b', 'click selects the page by the next frame')
end)

local ITEMS = {
  { id = 'car', label = 'Car', icon = 'car' }, { id = 'drive', label = 'Drive', icon = 'drive' },
  { id = 'world', label = 'World', icon = 'world' }, { id = 'spawn', label = 'Spawn', icon = 'spawn' },
  { id = 'keys', label = 'Keys', icon = 'keys' },
}

local function drawCalls(from, to)
  local n = 0
  for i = from, to do if mock.calls[i].name:match('^ImDrawList_Add') then n = n + 1 end end
  return n
end

case('sidebar toggle row collapses to an icon bar and back', function()
  local collapsed = ptr(false)
  sidebar(ITEMS, 'car', collapsed)
  local child = mock.calls[firstIndex('BeginChild1')]
  eq(child.args[2].x, arc.theme.sidebarWidth, 'expanded width')
  local toggle = firstIndex('Selectable1')
  eq(mock.calls[toggle].args[1], '##arc_sidebar_toggle', 'toggle is the first row')
  local labels = {}
  for _, c in ipairs(mock.calls) do if c.name == 'ImDrawList_AddText1' then labels[#labels + 1] = c.args[4] end end
  eq(table.concat(labels, ','), 'Car,Drive,World,Spawn,Keys', 'expanded rows show labels')
  mock.reset()
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  sidebar(ITEMS, 'car', collapsed)
  eq(collapsed[0], true, 'click collapses')
  eq(mock.calls[firstIndex('BeginChild1')].args[2].x, arc.theme.sidebarWidth, 'width changes next frame')
  mock.reset()
  local page, _, nextPage = nil, nil, nil
  mock.scriptLabel('Selectable1', '##keys', true)
  page, _, nextPage = sidebar(ITEMS, 'car', collapsed)
  eq(mock.calls[firstIndex('BeginChild1')].args[2].x, arc.theme.iconBarWidth, 'icon bar width')
  eq(mock.counts.ImDrawList_AddText1, nil, 'no labels collapsed')
  eq(page, 'car') eq(nextPage, 'keys', 'page switching works collapsed')
  -- Collapsed rows: avail 400 (mock) - inset; every row draws an icon.
  local rows = {}
  for i, c in ipairs(mock.calls) do if c.name == 'Selectable1' then rows[#rows + 1] = i end end
  eq(#rows, 6, 'toggle + 5 pages')
  eq(mock.calls[rows[1]].args[4].x, 400 - arc.theme.iconInset, 'row width leaves the inset')
  rows[#rows + 1] = #mock.calls
  for i = 1, #rows - 1 do
    assert(drawCalls(rows[i], rows[i + 1]) >= 2, 'row ' .. i .. ' draws an icon')
  end
  mock.reset()
  mock.scriptLabel('Selectable1', '##arc_sidebar_toggle', true)
  sidebar(ITEMS, 'car', collapsed)
  eq(collapsed[0], false, 'click expands')
  balanced()
end)

case('icon bar tooltips show only for the hovered row', function()
  local collapsed = ptr(true)
  sidebar(ITEMS, 'car', collapsed)
  eq(mock.counts.BeginTooltip, nil, 'no tooltip without hover')
  mock.reset()
  mock.script('IsItemHovered', false) -- toggle
  mock.script('IsItemHovered', false) -- Car
  mock.script('IsItemHovered', true)  -- Drive
  sidebar(ITEMS, 'car', collapsed)
  eq(mock.counts.BeginTooltip, 1) eq(mock.counts.EndTooltip, 1)
  local tip = firstIndex('BeginTooltip')
  eq(mock.calls[tip + 1].name, 'TextUnformatted') eq(mock.calls[tip + 1].args[1], 'Drive')
  balanced()
  mock.reset()
  mock.script('IsItemHovered', true)
  sidebar(ITEMS, 'car', collapsed)
  eq(mock.calls[firstIndex('BeginTooltip') + 1].args[1], 'Expand sidebar', 'toggle tooltip')
  mock.reset()
  mock.script('IsItemHovered', true)
  mock.script('BeginTooltip', false)
  sidebar(ITEMS, 'car', collapsed)
  eq(mock.counts.EndTooltip, nil, 'no EndTooltip when BeginTooltip returns false')
  balanced()
  mock.reset()
  collapsed[0] = false
  mock.script('IsItemHovered', false) -- toggle
  sidebar(ITEMS, 'car', collapsed)
  eq(mock.counts.BeginTooltip, nil, 'expanded page rows have no tooltip')
end)

-- ImGui hover model: the mouse is over row `mouseId`; keyboard/gamepad nav focuses row `navId`. Without
-- HoveredFlags_NoNavOverride, IsItemHovered answers for the nav-focused item while nav is highlighted.
local function hoverModel(mouseId, navId)
  for _ = 1, 6 do
    mock.script('IsItemHovered', function(flags)
      local last
      for i = #mock.calls, 1, -1 do
        if mock.calls[i].name == 'Selectable1' then last = mock.calls[i].args[1] break end
      end
      if flags and bit.band(flags, ui_imgui.HoveredFlags_NoNavOverride) ~= 0 then return last == mouseId end
      return last == (navId or mouseId)
    end)
  end
end

local function tooltips()
  local texts = {}
  for i, c in ipairs(mock.calls) do
    if c.name == 'BeginTooltip' then texts[#texts + 1] = mock.calls[i + 1].args[1] end
  end
  return texts
end

case('icon bar tooltip follows the mouse, not the nav-focused toggle', function()
  local collapsed = ptr(true)
  for _, it in ipairs(ITEMS) do
    mock.reset()
    hoverModel('##' .. it.id, '##arc_sidebar_toggle')
    mock.script('GetMousePos', { x = 20, y = 90 })
    sidebar(ITEMS, 'car', collapsed)
    local texts = tooltips()
    eq(#texts, 1, it.label .. ': one tooltip per frame')
    eq(texts[1], it.label, 'tooltip text is the hovered page')
    local pos = mock.calls[firstIndex('SetNextWindowPos')].args[1]
    assert(firstIndex('SetNextWindowPos') < firstIndex('BeginTooltip'), 'positioned before BeginTooltip')
    eq(pos.x, 36, 'tooltip x at the mouse') eq(pos.y, 100, 'tooltip y at the mouse')
    balanced()
  end
  mock.reset()
  hoverModel('##arc_sidebar_toggle', '##drive')
  sidebar(ITEMS, 'car', collapsed)
  local texts = tooltips()
  eq(#texts, 1, 'toggle: one tooltip') eq(texts[1], 'Expand sidebar', 'toggle tooltip only')
  balanced()
  mock.reset()
  hoverModel('##drive')
  sidebar(ITEMS, 'car', ptr(false))
  eq(#tooltips(), 0, 'expanded page rows have no tooltip')
  balanced()
end)

case('unwind: error inside an icon bar tooltip and inside an icon', function()
  mock.script('IsItemHovered', true)
  mock.script('TextUnformatted', boom)
  expectUnwind(function() arc.sidebar(ITEMS, 'car', ptr(true)) end)
  eq(mock.counts.EndTooltip, 1, 'tooltip closed')
  mock.reset()
  mock.script('ImDrawList_AddBezierCubic', boom)
  expectUnwind(function() arc.sidebar(ITEMS, 'car', ptr(true)) end)
end)

case('measure counts rows, lines, and list heights but not list rows', function()
  window(function()
    arc.card('C', function()
      arc.button('Go') arc.sameLine() arc.button('Stop')
      arc.toggle('Toggle', ptr(false))
      arc.list('l', nil, 50, function() arc.selectable('a very long list row label', false) end)
      arc.text('x')
    end)
  end)
  local widest, lines, fixed = arc._measure()
  eq(widest, (2 * 7 + 20) + arc.theme.itemGap + (4 * 7 + 20), 'button row is widest')
  eq(lines, 2 + 1 + 1 + 1, 'card, button row, toggle, text')
  eq(fixed, 50 + arc.theme.spacing, 'list height')
end)

case('sidebar rows are inset by the theme padding', function()
  local pad = arc.theme.padding
  sidebar({ { id = 'a', label = 'A' }, { id = 'b', label = 'B' } })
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
  sidebar({ { id = 'a', label = 'A' } })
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
  arc.window('T', ptr(true), LAYOUT, function() arc.sidebar({ { id = 'a', label = 'A' } }) end)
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
  -- Run the menu's own key name builder with a recording ImGui proxy.
  require('tests.game_stub').install()
  local api = ui_imgui
  ui_imgui = setmetatable({}, { __index = function(_, name)
    if name:match('^Key_') then used[name] = true return 0 end
    return api[name]
  end })
  local menu = dofile(MENU_PATH)
  menu.toggle()
  mock.scriptLabel('Selectable1', '##keys', true)
  mock.script('IsItemHovered', true)
  menu.onUpdate(1 / 60, 1 / 60)
  mock.script('Button', function(label) return label:match('^Change##+beamnglfun_toggleMenu$') ~= nil end)
  menu.onUpdate(1 / 60, 1 / 60)
  menu.onUpdate(1 / 60, 1 / 60)
  assert((mock.counts.IsKeyPressed or 0) > 50, 'menu built and scanned the key list')
  balanced()
  for n in pairs(used) do if not real[n] then missing[#missing + 1] = n end end
  table.sort(missing)
  if #missing > 0 then error('missing from game binding: ' .. table.concat(missing, ', ')) end
  local count = 0 for _ in pairs(used) do count = count + 1 end
  assert(count > 20, 'sanity: found ' .. count .. ' names')
end)

case('mock defines every name arc.lua uses', function()
  -- Exercise the full surface so an undefined mock name errors.
  mock.script('IsItemHovered', true)
  arc.window('T', ptr(true), LAYOUT, function()
    arc.sidebar(ITEMS, 'car', ptr(true))
    arc.sidebar(ITEMS, 'car', ptr(false))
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
  eq(arc._depth(), 0, 'unwind depth')
end)

if failures > 0 then print(failures .. ' failed, ' .. skipped .. ' skipped') os.exit(1) end
print('all passed, ' .. skipped .. ' skipped')
