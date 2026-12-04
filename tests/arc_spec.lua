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

case('window opens at the reference size and never narrower than the sidebar plus the minimum content', function()
  local t = arc.theme
  window(function() end)
  local min, default, max = windowSizes()
  eq(default.x, 880, 'default width') eq(default.y, 600, 'default height')
  -- Mock metrics: frame height 22. Sidebar, content insets and border, minimum content.
  eq(min.x, t.sidebarWidth + 2 * t.padding + 2 + t.minContentWidth, 'min width')
  eq(min.y, 22 + 2 + t.headerHeight + 2 * t.padding + 3 * (22 + t.rowGap), 'min height: header and three rows')
  eq(max.x, 880 * 1.6) eq(max.y, 600 * 1.6)
  balanced()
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
  eq(default.x, 880, 'default ignores the sidebar state')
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
  for _, fn in ipairs({ 'Button', 'IsItemDeactivatedAfterEdit', 'InputText' }) do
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
  mock.script('Button', function(id) eq(id, '##On') return true end)
  eq(arc.toggle('On', p), true)
  eq(p[0], true)
  eq(arc.toggle('On', p), false, 'unchanged')
  eq(p[0], true)
  balanced()
end)

case('toggle is one focusable button over the label, gap and switch, and no checkbox', function()
  local p = ptr(false)
  local textMin, textSize = { x = 20, y = 35 }, { x = 14, y = 14 }
  mock.script('GetItemRectMin', textMin) -- label text
  mock.script('GetItemRectSize', textSize)
  mock.script('GetItemRectMin', { x = 20, y = 30 }) -- button
  mock.script('Button', true)
  eq(arc.toggle('On', p), true, 'a click anywhere on the row reports changed')
  eq(p[0], true, 'and flips the pointer once')
  eq(mock.counts.Button, 1, 'one button') eq(mock.counts.Checkbox, nil, 'no checkbox')
  eq(mock.counts.InvisibleButton, nil, 'no second, unfocusable hit box')
  local start = mock.calls[firstIndex('SetCursorScreenPos')].args[1]
  eq(start.x, 20, 'button starts at the label') eq(start.y, 0, 'button starts at the row top')
  -- The button spans the whole row, down to the label's bottom (35 + 14), at least one frame high.
  local button = mock.calls[firstIndex('Button')].args[2]
  eq(button.x, 400, 'button width is the row') eq(button.y, 49, 'button height')
  -- Every painted part of the pill lies inside the button rect (x 20..420, y 30..79).
  local pill = mock.calls[firstIndex('ImDrawList_AddRectFilled', firstIndex('Button'))].args
  local switchH = math.floor(14 * 1.25 + 0.5)
  eq(pill[3].x, 20 + 400, 'pill ends at the row edge') eq(pill[2].x, 420 - math.floor(switchH * 1.8 + 0.5), 'pill width')
  assert(pill[2].x >= 20 and pill[2].y >= 30 and pill[3].y <= 30 + 49, 'pill inside the button')
  local hidden = {}
  for i = 1, firstIndex('Button') do
    local c = mock.calls[i]
    if c.name == 'PushStyleColor2' and c.args[2].w == 0 then hidden[c.args[1]] = true end
  end
  assert(hidden[ui_imgui.Col_Button] and hidden[ui_imgui.Col_ButtonHovered] and hidden[ui_imgui.Col_ButtonActive],
    'button frame transparent in every state')
  eq(arc.toggle('On', p), false, 'next frame is unchanged')
  eq(p[0], true)
  balanced()
end)

case('toggle IDs are stable across frames and distinct per label', function()
  local function draw()
    window(function()
      arc.toggle('On', ptr(false))
      arc.toggle('Off', ptr(false))
    end)
  end
  draw()
  local first = firstIndex('Button')
  local id = mock.calls[first].args[1]
  eq(id, '##On')
  assert(id ~= mock.calls[firstIndex('Button', first + 1)].args[1], 'different labels have distinct IDs')
  balanced()
  mock.reset()
  draw()
  eq(mock.calls[firstIndex('Button')].args[1], id, 'ID is stable across frames')
  balanced()
end)

case('unwind: error inside a toggle button', function()
  mock.script('Button', boom)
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

case('slider puts the label and value above a full-width slim track', function()
  local p = ptr(-9.81)
  window(function() arc.slider('Gravity', p, -20, 20, 'x%.2f') end)
  local slider = firstIndex('SliderFloat')
  eq(mock.calls[slider].args[5], 'x%.2f', 'ImGui gets the format for its steps and rounding')
  local textHidden = firstIndex('PushStyleColor2', 1, function(c) return c.args[1] == ui_imgui.Col_Text and c.args[2].w == 0 end)
  assert(textHidden and textHidden < slider, 'no second value inside the track')
  local label = firstIndex('TextUnformatted', 1, function(c) return c.args[1] == 'Gravity' end)
  local value = firstIndex('TextUnformatted', 1, function(c) return c.args[1] == 'x-9.81' end)
  assert(label and value and label < value and value < slider, 'label, then value, then the track')
  eq(mock.calls[firstIndex('SetCursorPosX', label)].args[1], 400 - 6 * 7, 'value right-aligned')
  local valueColor = mock.calls[value - 1]
  eq(valueColor.name, 'PushStyleColor2') eq(valueColor.args[2].x, arc.theme.colors.muted[1], 'value muted')
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], 400, 'track fills the row')
  local grab = firstIndex('PushStyleVar1', 1, function(c) return c.args[1] == ui_imgui.StyleVar_GrabMinSize end)
  assert(grab and grab < slider, 'grab size set for the slider')
  local track = firstIndex('ImDrawList_AddRectFilled', value)
  local knob = firstIndex('ImDrawList_AddCircleFilled', value)
  assert(track and knob and track < slider and knob < slider, 'track and grab drawn under the slider')
  -- Grab at 27% of the usable length between 2 px padding and half a grab on each side.
  local x1, x2 = 2 + 6, 400 - 2 - 6
  local expected = x1 + (-9.81 + 20) / 40 * (x2 - x1)
  assert(math.abs(mock.calls[knob].args[2].x - expected) < 1e-9, 'grab position ' .. mock.calls[knob].args[2].x)
  balanced()
  mock.reset()
  p[0] = 1
  arc.slider('Gravity', p, 0, 5)
  assert(firstIndex('TextUnformatted', 1, function(c) return c.args[1] == '1.00' end), 'default format %.2f')
end)

case('slider grab lights up on the frame after it is hovered', function()
  -- The grab color is the third GetColorU322 of the slider (track, fill, grab).
  local function colors()
    local list = {}
    for _, c in ipairs(mock.calls) do if c.name == 'GetColorU322' then list[#list + 1] = c.args[1].x end end
    return list
  end
  window(function() arc.slider('Hot', ptr(1), 0, 2) end)
  eq(colors()[3], arc.theme.colors.accent[1], 'idle grab')
  mock.reset()
  mock.script('IsItemHovered', true)
  window(function() arc.slider('Hot', ptr(1), 0, 2) end)
  mock.reset()
  window(function() arc.slider('Hot', ptr(1), 0, 2) end)
  eq(colors()[3], arc.theme.colors.accentHover[1], 'hovered grab')
  balanced()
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

-- One keyboard/gamepad step of ImGui 1.92.8's slider (imgui_widgets.cpp:3175-3185 SliderBehaviorT, then
-- RoundScalarWithFormatT): whole steps for a format without decimals over a range up to 100, else 1% of
-- the range, rounded to the format.
local function navStep(fmt, min, max)
  return function(_, q, _, _, format)
    local precision = format:gsub('%%%%', ''):match('%%[-+ #0]*%d*%.(%d+)[fFeEgG]')
    precision = precision and tonumber(precision) or (format:gsub('%%%%', ''):find('%%[-+ #0]*%d*[fFeEgG]') and 6 or 3)
    local range = max - min
    local delta = (precision == 0 and range <= 100) and 1 or range / 100
    local v = math.min(max, q[0] + delta)
    local spec = format:gsub('%%%%', ''):match('%%[-+ #0]*%d*%.?%d*[eEfFgG]')
    q[0] = spec and tonumber(spec:format(v)) or v
    return true
  end
end

case('slider keyboard and gamepad steps move short whole-number ranges one unit at a time', function()
  for _, row in ipairs({
    { 'Laps (loops only)', 1, 20, '%.0f', 1, 2 },
    { 'Traffic', 0, 30, '%.0f', 0, 1 },
    { 'Speed cap (km/h, 0 = none)', 0, 300, '%.0f', 0, 3 },
    { 'Power', 0.25, 10, 'x%.2f', 1, 1.1 },
    { 'Speed (% of posted limit)', 100, 300, '%.0f%%', 100, 102 },
  }) do
    local label, min, max, fmt, from, to = unpack(row)
    local p = ptr(from)
    mock.reset()
    mock.script('SliderFloat', navStep(fmt, min, max))
    eq(arc.slider(label, p, min, max, fmt), true, label .. ' changed')
    eq(p[0], to, label .. ' one step')
    balanced()
  end
end)

-- Slider frames for text entry: hidden colors pushed before SliderFloat and whether the track was drawn.
local function sliderFrame(script)
  mock.reset()
  if script then script() end
  window(function() arc.slider('Laps', ptr(3), 1, 20, '%.0f') end)
  balanced()
  local slider = firstIndex('SliderFloat')
  local cleared = {}
  for i = 1, slider do
    local c = mock.calls[i]
    if c.name == 'PushStyleColor2' and c.args[2].w == 0 then cleared[c.args[1]] = true end
  end
  local value = firstIndex('TextUnformatted', 1, function(c) return c.args[1] == '3' end)
  local track = firstIndex('ImDrawList_AddRectFilled', value)
  return { text = not cleared[ui_imgui.Col_Text], frame = not cleared[ui_imgui.Col_FrameBg],
    track = track ~= nil and track < slider }
end

local function hovered(mouse, nav)
  return function(flags)
    if flags and bit.band(flags, ui_imgui.HoveredFlags_NoNavOverride) ~= 0 then return mouse end
    return mouse or nav
  end
end

case('slider text entry shows legible digits on a themed field with no track behind them', function()
  local idle = sliderFrame()
  eq(idle.track, true, 'idle: track') eq(idle.text, false, 'idle: no in-track value') eq(idle.frame, false, 'idle: no frame')
  -- Ctrl+click: the mouse was over the slider last frame.
  sliderFrame(function() for _ = 1, 2 do mock.script('IsItemHovered', hovered(true)) end end)
  local entry = sliderFrame(function()
    mock.script('GetIO', { KeyCtrl = true })
    mock.script('IsMouseClicked', true)
    mock.script('IsItemActive', true)
  end)
  eq(entry.track, false, 'ctrl+click frame: no track') eq(entry.text, true, 'text visible') eq(entry.frame, true, 'field frame')
  local held = sliderFrame(function() mock.script('IsItemActive', true) end)
  eq(held.track, false, 'still typing: no track') eq(held.text, true, 'still typing: text')
  local done = sliderFrame()
  eq(done.track, false, 'the frame that confirms still draws the field')
  local back = sliderFrame()
  eq(back.track, true, 'after the entry ends the track is back') eq(back.text, false)
  -- A plain click (no Ctrl) drags: the track stays.
  sliderFrame(function() for _ = 1, 2 do mock.script('IsItemHovered', hovered(true)) end end)
  local drag = sliderFrame(function() mock.script('IsMouseClicked', true) mock.script('IsItemActive', true) end)
  eq(drag.track, true, 'drag keeps the track') eq(drag.text, false, 'drag hides the value text')
  sliderFrame()
  sliderFrame()
end)

case('slider text entry from Enter on the focused slider and from Tab shows the field', function()
  sliderFrame(function() mock.script('IsItemFocused', true) end)
  local enter = sliderFrame(function()
    mock.press('Key_Enter')
    mock.script('IsItemActive', true)
  end)
  eq(enter.track, false, 'Enter: field on the same frame') eq(enter.text, true)
  sliderFrame()
  sliderFrame()
  -- Enter without nav focus on this slider goes elsewhere.
  local other = sliderFrame(function() mock.press('Key_Enter') end)
  eq(other.track, true, 'Enter for another item leaves the track')
  -- Tab or a long gamepad press: active, then ImGui reports its text field through io.WantTextInput.
  sliderFrame(function() mock.script('IsItemActive', true) end)
  sliderFrame(function() mock.script('GetIO', { WantTextInput = true }) mock.script('IsItemActive', true) end)
  local tab = sliderFrame(function() mock.script('IsItemActive', true) end)
  eq(tab.track, false, 'picked up one frame later') eq(tab.text, true)
  sliderFrame()
  -- A text field elsewhere does not turn a slider that just became active into an entry.
  sliderFrame()
  sliderFrame(function() mock.script('GetIO', { WantTextInput = true }) mock.script('IsItemActive', true) end)
  local fresh = sliderFrame(function() mock.script('IsItemActive', true) end)
  eq(fresh.track, true, 'newly active slider keeps its track')
end)

case('input edits the caller buffer and fills the row, or drops below a wide label', function()
  local buf = ffi.new('char[16]')
  mock.script('InputText', function(id, b, size) eq(id, '##Filter') eq(size, 16) ffi.copy(b, 'etk') return true end)
  eq(arc.input('Filter', buf, 16), true)
  eq(ffi.string(buf), 'etk')
  -- Label 'Filter' is 42 px + 8 gap.
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], 400 - (6 * 7 + 8), 'input width')
  eq(mock.counts.SameLine, 1, 'field beside the label')
  eq(arc.input('Filter', buf, 16), false)
  mock.reset()
  mock.region.x = 150
  arc.input('Filter', buf, 16)
  eq(mock.calls[firstIndex('SetNextItemWidth')].args[1], 150, 'field on its own line')
  eq(mock.counts.SameLine, nil, 'no SameLine when stacked')
  balanced()
end)

case('row hides the ID suffix and keys the control by the full label', function()
  for _, label in ipairs({ 'Shown##key', 'Shown###key' }) do
    mock.reset()
    arc.toggle(label, ptr(false))
    eq(mock.calls[firstIndex('TextUnformatted')].args[1], 'Shown')
    eq(mock.calls[firstIndex('Button')].args[1], '##' .. label)
  end
end)

case('list pushes a 1 px border and compact padding for its child and pops them', function()
  window(function() arc.list('models', 120, 300, function() end) end)
  local beginAt = firstIndex('BeginChild1')
  local pushAt = firstIndex('PushStyleVar1', 1, function(c)
    return c.args[1] == ui_imgui.StyleVar_ChildBorderSize and c.args[2] == 1
  end)
  assert(pushAt and pushAt < beginAt, 'pushes a 1 px border before BeginChild1')
  local padAt = firstIndex('PushStyleVar2', pushAt, function(c) return c.args[1] == ui_imgui.StyleVar_WindowPadding end)
  assert(padAt and padAt < beginAt, 'compact padding')
  eq(mock.calls[padAt].args[2].x, arc.theme.spacing)
  balanced()
end)

case('buttons fill the row with equal widths and return the clicked index', function()
  local labels = { 'Go', 'Stop', 'Wait' }
  mock.scriptLabel('Button', 'Stop', true)
  eq(arc.buttons(labels), 2, 'clicked index')
  local width = math.floor((400 - 2 * arc.theme.itemGap) / 3)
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

case('buttons wrap into an even grid that never exceeds the row', function()
  local function layout(labels, width)
    mock.reset()
    mock.region.x = width
    arc.buttons(labels)
    local sizes, sameLines = {}, 0
    for _, c in ipairs(mock.calls) do
      if c.name == 'Button' then sizes[#sizes + 1] = c.args[2].x end
      if c.name == 'SameLine' then sameLines = sameLines + 1 end
    end
    for _, w in ipairs(sizes) do assert(w <= width, 'button ' .. w .. ' wider than the row ' .. width) end
    return sizes, sameLines
  end
  local labels = { 'Teleport all to me', 'Explode', 'Fling', 'Delete' } -- widest 18 * 7 + 20 = 146
  local sizes, sameLines = layout(labels, 300)
  eq(sameLines, 2, 'two rows of two') eq(sizes[1], math.floor((300 - 8) / 2), '2 x 2 widths')
  sizes, sameLines = layout(labels, 120)
  eq(sameLines, 0, 'one per row when even one label does not fit') eq(sizes[1], 120, 'full row')
  sizes, sameLines = layout(labels, 700)
  eq(sameLines, 3, 'one row when all fit')
  sizes, sameLines = layout({ 'A', 'B', 'C', 'D', 'E' }, 700)
  eq(sameLines, 4, 'short labels stay on one row')
end)

case('field draws a muted label and a right-aligned value in its tone, wrapping a long value', function()
  arc.field('Mode', 'Roam', 'accent')
  local label, value = firstIndex('TextUnformatted'), firstIndex('TextUnformatted', firstIndex('TextUnformatted') + 1)
  eq(mock.calls[label].args[1], 'Mode') eq(mock.calls[value].args[1], 'Roam')
  local colors = {}
  for _, c in ipairs(mock.calls) do if c.name == 'PushStyleColor2' then colors[#colors + 1] = c.args[2].x end end
  eq(colors[1], arc.theme.colors.muted[1], 'muted label')
  eq(colors[2], arc.theme.colors.accent[1], 'value tone')
  eq(mock.calls[firstIndex('SetCursorPosX')].args[1], 400 - #'Roam' * 7, 'value pinned to the right edge')
  balanced()
  mock.reset()
  arc.field('Status', string.rep('long ', 20))
  eq(mock.counts.SameLine, nil, 'a long value wraps onto its own line')
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 400, 'wraps at the row edge')
  eq(mock.calls[firstIndex('PushStyleColor2', firstIndex('TextUnformatted'))].args[2].x, arc.theme.colors.text[1], 'default tone')
  balanced()
end)

case('text is drawn unformatted, wrapped, and optionally muted', function()
  arc.text('100% done %s')
  eq(mock.counts.Text, nil, 'no printf text call')
  eq(mock.calls[firstIndex('TextUnformatted')].args[1], '100% done %s')
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 400, 'wraps at the row edge')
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
    400, 'nil width fills the row')
  eq(mock.counts.EndChild, 2)
  balanced()
end)

case('selectable returns clicked', function()
  eq(arc.selectable('a##1', false), false)
  mock.scriptLabel('Selectable1', 'b##2', true)
  eq(arc.selectable('b##2', true), true)
  local row = mock.calls[firstIndex('Selectable1', 1, function(c) return c.args[1] == 'b##2' end)]
  eq(row.args[2], true, 'selected flag passed')
  eq(row.args[4], nil, 'a label that fits keeps the plain one-line row')
end)

case('a long selectable label wraps inside its row and keeps its ID', function()
  mock.region.x = 100
  local label = 'Gavril D-Series - D10 Raptor Long Bed###d10' -- 35 shown characters, 245 px
  mock.scriptLabel('Selectable1', label, true)
  eq(arc.selectable(label, true), true, 'clicked')
  local rowAt = firstIndex('Selectable1')
  local row = mock.calls[rowAt]
  eq(row.args[1], label, 'stable ID suffix reaches ImGui')
  eq(row.args[2], true, 'selected')
  eq(row.args[4].x, mock.region.x, 'hit box stays within the list width')
  eq(row.args[4].y, 14 * 3, 'covers all three wrapped lines')
  local hidden = firstIndex('PushStyleColor2', 1, function(c) return c.args[1] == ui_imgui.Col_Text and c.args[2].w == 0 end)
  assert(hidden and hidden < rowAt and firstIndex('PopStyleColor', hidden) > rowAt, 'its own one-line text is hidden')
  local text = firstIndex('TextUnformatted', rowAt)
  eq(mock.calls[text].args[1], 'Gavril D-Series - D10 Raptor Long Bed', 'whole name drawn')
  eq(mock.calls[firstIndex('PushTextWrapPos', rowAt)].args[1], 100, 'wrapped at the row edge')
  local back = firstIndex('SetCursorScreenPos', rowAt)
  assert(back and back < text, 'text drawn over the row it belongs to')
  balanced()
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

case('columns split the width 9 apart and stack below the minimum column width', function()
  local t = arc.theme
  local function draw(width)
    mock.reset()
    mock.region.x = width
    local order = {}
    window(function()
      arc.columns(function(tag) order[#order + 1] = 'L' .. tag arc.card('A', function() end) end,
        function(tag) order[#order + 1] = 'R' .. tag arc.card('B', function() end) end, 1)
    end)
    balanced()
    return table.concat(order, ',')
  end
  eq(draw(700), 'L1,R1', 'both columns get the arguments')
  local w = math.floor((700 - t.cardGap) / 2)
  eq(mock.counts.BeginGroup, 4, 'two column groups and two card groups')
  eq(mock.calls[firstIndex('SetCursorPosX')].args[1], w + t.cardGap, 'right column starts one gap after the left')
  -- The left card is exactly one column wide (mock cursor x is 0).
  local fill = mock.calls[firstIndex('ImDrawList_AddRectFilled')]
  eq(fill.args[3].x - fill.args[2].x, w, 'card width is the column width')
  eq(draw(2 * t.columnMin + t.cardGap - 1), 'L1,R1', 'narrow still draws both')
  eq(mock.counts.BeginGroup, 2, 'stacked: only the card groups')
  eq(mock.counts.SetCursorPosX, nil, 'stacked: no column offset')
end)

case('card has a text-colored title strip, a divider, and compact body rows', function()
  local t = arc.theme
  window(function() arc.card('Card', function() arc.toggle('A', ptr(true)) end) end)
  local title = mock.calls[firstIndex('TextColored')]
  eq(title.args[1].x, t.colors.text[1], 'title in the text color, not the accent') eq(title.args[3], 'Card')
  local body = firstIndex('PushStyleVar2', 1, function(c)
    return c.args[1] == ui_imgui.StyleVar_ItemSpacing and c.args[2].y == t.rowGap
  end)
  assert(body and body < firstIndex('Button'), 'body rows use the compact row gap')
  local headerH = 22 + 2 * t.cardHeaderPadding
  local divider = firstIndex('ImDrawList_AddLine', 1, function(c) return c.args[2].y == headerH and c.args[3].y == headerH end)
  assert(divider, 'divider under the title strip')
  eq(mock.calls[divider].args[3].x - mock.calls[divider].args[2].x, 400, 'divider spans the card')
  balanced()
end)

case('toggle draws an accent switch on its row button and wraps a long label', function()
  local t = arc.theme
  local function fills()
    local list = {}
    for i, c in ipairs(mock.calls) do
      if c.name == 'ImDrawList_AddRectFilled' then list[#list + 1] = mock.calls[i - 1].args[1].x end
    end
    return list
  end
  arc.toggle('On', ptr(true))
  eq(fills()[1], t.colors.accent[1], 'on: accent pill')
  mock.reset()
  mock.script('IsItemHovered', true)
  arc.toggle('On', ptr(true))
  eq(fills()[1], t.colors.accentHover[1], 'hovered or focused: lighter pill')
  mock.reset()
  arc.toggle('Off', ptr(false))
  eq(fills()[1], t.colors.surfaceHover[1], 'off: neutral pill')
  mock.reset()
  arc.toggle(string.rep('long ', 30), ptr(false))
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 400 - 32 - t.itemGap, 'label wraps before the switch')
  balanced()
end)

case('key binding row shows key caps and a fixed-width button, and stacks when narrow', function()
  local t = arc.theme
  local function caps()
    local list = {}
    for _, c in ipairs(mock.calls) do if c.name == 'ImDrawList_AddText1' then list[#list + 1] = c.args[4] end end
    return table.concat(list, ',')
  end
  mock.scriptLabel('Button', 'Change###act', true)
  eq(arc.keybind('Toggle menu', 'shift f1', false, 'act'), true, 'clicked')
  eq(caps(), 'Shift,F1', 'one cap per key')
  local idleW = mock.calls[firstIndex('Button')].args[2].x
  eq(mock.counts.SameLine, 2, 'label, caps, and button on one row')
  balanced()
  mock.reset()
  eq(arc.keybind('Toggle menu', nil, true, 'act'), false)
  eq(caps(), 'unbound')
  local button = mock.calls[firstIndex('Button')]
  eq(button.args[1], 'Press a key...###act') eq(button.args[2].x, idleW, 'same width while capturing')
  local accent = firstIndex('PushStyleColor2', 1, function(c) return c.args[2].x == t.colors.accent[1] end)
  assert(accent and accent < firstIndex('Button'), 'capturing label in the accent color')
  balanced()
  mock.reset()
  -- Caps 114 + gap 8 + button 118 = 240: fits 260 below the label, not beside it.
  mock.region.x = 260
  arc.keybind('Autopilot stop / resume', 'ctrl shift f12', false, 'act')
  eq(mock.calls[firstIndex('PushTextWrapPos')].args[1], 260, 'stacked label uses the row')
  eq(mock.counts.SameLine, 1, 'caps and button share the line below the label')
  balanced()
end)

-- Draws one key row in a `width` region and returns the cap rects (x offset by the caps block position), the
-- button's x and width, and whether the button shares the caps line.
local function keyRow(width, control)
  mock.reset()
  mock.region.x = width
  arc.keybind('Toggle menu', control, true, 'act')
  balanced()
  local blockX, caps = nil, {}
  local dummy = firstIndex('Dummy')
  for i = dummy - 1, 1, -1 do
    if mock.calls[i].name == 'SetCursorPosX' then blockX = mock.calls[i].args[1] break end
  end
  for _, c in ipairs(mock.calls) do
    if c.name == 'ImDrawList_AddRect' then
      caps[#caps + 1] = { x1 = blockX + c.args[2].x, x2 = blockX + c.args[3].x, y = c.args[2].y }
    end
  end
  local buttonAt = firstIndex('Button')
  local before
  for i = buttonAt - 1, dummy, -1 do
    local name = mock.calls[i].name
    if name == 'SameLine' or name == 'SetCursorPosX' then before = mock.calls[i] break end
  end
  local buttonX = before.name == 'SetCursorPosX' and before.args[1] or nil
  return caps, buttonX, mock.calls[buttonAt].args[2].x, before.name == 'SameLine', mock.calls[dummy].args[1]
end

case('a long chord wraps its caps and moves the button below them instead of clipping', function()
  local chord = 'ctrl alt shift numpaddecimal' -- caps 36 + 29 + 43 + 99 and 3 gaps: 216 px
  -- One line fits: caps 216 + gap 8 + button 118 = 342.
  local caps, _, _, sameLine = keyRow(360, chord)
  eq(#caps, 4) eq(sameLine, true, 'button beside the caps when both fit')
  for _, width in ipairs({ 276, 240, 150, 110 }) do
    local buttonX, buttonW, size
    caps, buttonX, buttonW, sameLine, size = keyRow(width, chord)
    eq(#caps, 4, width .. ': every cap drawn')
    eq(sameLine, false, width .. ': button on its own line')
    assert(buttonX and buttonX >= 0 and buttonX + buttonW <= width, width .. ': button inside the row')
    eq(buttonX + buttonW, width, width .. ': button right-aligned')
    local rows = {}
    for _, cap in ipairs(caps) do
      assert(cap.x1 >= 0 and cap.x2 <= width, string.format('%d: cap %d..%d outside the row', width, cap.x1, cap.x2))
      rows[cap.y] = true
    end
    local n = 0 for _ in pairs(rows) do n = n + 1 end
    eq(size.y, n * 22, width .. ': the caps block reserves every row')
  end
  caps = keyRow(150, chord)
  eq(caps[4].y > caps[1].y, true, '150: the wide cap wraps to a second row')
  caps = keyRow(240, chord)
  eq(caps[4].y, caps[1].y, '240: caps on one row, button below')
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

case('content region is inset by the theme padding below the fixed header', function()
  local t = arc.theme
  local pad = t.padding
  sidebar({ { id = 'a', label = 'A' } })
  local outer = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_content' end)
  local inner = firstIndex('BeginChild1', outer + 1, function(c) return c.args[1] == '##arc_content_inner' end)
  local pos = firstIndex('SetCursorPos', outer, function(c) return c.args[1].y == t.headerHeight + pad end)
  assert(pos and inner and pos < inner, 'inner child opens after cursor offset')
  eq(mock.calls[pos].args[1].x, pad, 'left padding')
  local size = mock.calls[inner].args[2]
  eq(size.x, 400 - pad, 'right padding (avail.x - pad)')
  eq(size.y, 300 - pad, 'bottom padding (avail.y - pad)')
  local gap = firstIndex('PushStyleVar2', outer, function(c) return c.args[1] == ui_imgui.StyleVar_ItemSpacing end)
  assert(gap and gap < inner, 'card gap set for the content')
  eq(mock.calls[gap].args[2].y, t.cardGap, 'cards 9 apart')
end)

case('window closes sidebar content children', function()
  arc.window('T', ptr(true), LAYOUT, function() arc.sidebar({ { id = 'a', label = 'A' } }) end)
  eq(mock.counts.BeginChild1, 3, 'sidebar + content + inner')
  balanced()
end)

case('sidebar draws the shown page title and icon in a fixed header outside the scrolling child', function()
  local items = { { id = 'a', label = '50% Page', icon = 'car' }, { id = 'b', label = 'B', icon = 'keys' } }
  sidebar(items, 'a')
  local inner = firstIndex('BeginChild1', 1, function(c) return c.args[1] == '##arc_content_inner' end)
  local title = firstIndex('TextUnformatted', 1, function(c) return c.child == '##arc_content' end)
  assert(title and title < inner, 'title drawn before the scrolling child')
  eq(mock.calls[title].args[1], '50% Page', 'title unformatted')
  local rule = firstIndex('ImDrawList_AddLine', 1, function(c)
    return c.child == '##arc_content' and c.args[2].y == arc.theme.headerHeight
  end)
  assert(rule and rule < inner, 'rule under the header')
  mock.reset()
  sidebar(items, 'gone')
  eq(mock.calls[firstIndex('TextUnformatted', 1, function(c) return c.child == '##arc_content' end)].args[1], '50% Page',
    'unknown page shows the first title')
  local got
  mock.reset()
  arc.card('Card', function(v) got = v end, 7)
  eq(got, 7, 'card passes its arguments')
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
  mock.region.x = 800
  arc.window('T', ptr(true), LAYOUT, function()
    arc.sidebar(ITEMS, 'car', ptr(true))
    arc.sidebar(ITEMS, 'car', ptr(false))
    arc.columns(function()
      arc.card('C', function()
        arc.toggle('t', ptr(true))
        arc.slider('s', ptr(0), 0, 1)
        arc.input('i', ffi.new('char[8]'), 8)
        arc.buttons({ 'b' })
        arc.field('f', 'v')
        arc.keybind('k', 'ctrl a', true, 'k')
        arc.text('x')
        arc.text('y', true)
        arc.list('l', nil, 50, function() arc.selectable('r', true) end)
      end)
    end, function() end)
  end)
  balanced()
  eq(arc._depth(), 0, 'unwind depth')
end)

if failures > 0 then print(failures .. ' failed, ' .. skipped .. ' skipped') os.exit(1) end
print('all passed, ' .. skipped .. ' skipped')
