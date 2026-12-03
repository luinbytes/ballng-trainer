-- Arc-styled widget layer over BeamNG's ImGui binding (ui_imgui).
-- Port of the look of the Arc UI egui library (compact rose dark theme); no Lua version exists.
--
-- In-game require string (package.path has 'lua/?.lua'; stock code requires extensions this way):
--   local arc = require('ge/extensions/beamnglfun/arc')
--
-- State: widgets take the caller's ui_imgui pointers (BoolPtr, FloatPtr, ArrayChar) and edit them in
-- place, so menu code that already writes ptr[0] keeps working unchanged. `ui_imgui` is read lazily
-- so this file loads under plain luajit with a mock.
--
-- Widget IDs derive from labels: row widgets use '##' .. label, so labels in one card must be unique.
-- Both '##id' and '###id' hide the suffix. The ID is independent of the visible text with '###id'.
--
-- arc.sidebar(items, page, collapsedPtr) returns `page, visible, nextPage`. `visible` is false when the content
-- child is clipped, so callers may skip drawing the page; the child is still opened and arc.window closes it.
-- Items are {id, label, icon}; `icon` names an arc.icons glyph. With a `collapsedPtr` (BoolPtr) a toggle row at
-- the top switches between the labeled sidebar and an icon bar; the click takes effect next frame.
--
-- arc.window(title, openPtr, layout, bodyFn, ...) sizes the window from `layout` = {pages, collapsed}: the
-- minimum fits the widest row any page declares (page.rows) with the current sidebar width, the first-use
-- default also fits the tallest page (page.lines, page.fixed), the maximum is theme.maxScale times the default,
-- and all three stay inside the display. Specs check the declared rows and lines against arc._measure().
--
-- arc.window unwinds open scopes and styles in reverse order before re-raising draw or cleanup errors.

local arc = {}

-- Lazy proxy: resolves the global at call time, never at require time.
local im = setmetatable({}, { __index = function(_, k) return ui_imgui[k] end })

-- Unwind stack: parallel arrays of closer function and its single argument (no per-call closures).
local uFn, uArg, uN = {}, {}, 0

local function opened(fn, arg) uN = uN + 1 uFn[uN], uArg[uN] = fn, arg end
local function closed() uFn[uN], uArg[uN] = nil, nil uN = uN - 1 end

function arc._depth() return uN end

-- Run closers newest-first until `depth` remain. A failing closer must not hide the others.
local function unwind(depth)
  local clean, firstError = true, nil
  while uN > depth do
    local fn, arg = uFn[uN], uArg[uN]
    closed()
    local ok, err = pcall(fn, arg)
    if not ok then
      if clean then clean, firstError = false, err end
      -- A Lua error before the binding closes its scope leaves it open for one retry.
      pcall(fn, arg)
    end
  end
  return clean, firstError
end

local function endWindow() im.End() end
local function endChild() im.EndChild() end
local function endGroup() im.EndGroup() end
local function popID() im.PopID() end
local function popColor() im.PopStyleColor(1) end
local function popVar() im.PopStyleVar(1) end
local function popTextWrap() im.PopTextWrapPos() end
local function endTooltip() im.EndTooltip() end
local function mergeChannels(dl) im.ImDrawList_ChannelsMerge(dl) end

local function rgb(r, g, b, a) return { r / 255, g / 255, b / 255, a or 1 } end

-- Colors are arrays {r, g, b, a} in 0..1. Values come from arc/src/theme/colors.rs (dark) with
-- the compact_rose overrides from theme/mod.rs.
arc.theme = {
  colors = {
    backdrop = rgb(7, 7, 9),
    background = rgb(13, 13, 15),
    surface = rgb(19, 19, 22),
    surfaceHover = rgb(29, 29, 33),
    header = rgb(16, 16, 19),
    border = rgb(38, 38, 43),
    accent = rgb(190, 137, 154),
    accentHover = rgb(208, 160, 176),
    overlayIdle = { 1, 1, 1, 10 / 255 },
    overlayActive = rgb(46, 34, 40),
    text = rgb(232, 232, 236),
    muted = rgb(138, 138, 148),
    success = rgb(109, 157, 127),
    warning = rgb(198, 157, 94),
    danger = rgb(201, 105, 122),
    clear = { 0, 0, 0, 0 },
  },
  sidebarWidth = 200,
  iconBarWidth = 44,    -- collapsed sidebar; grows with the font so icons keep their inset
  iconInset = 6,        -- collapsed sidebar row inset
  headerHeight = 52,
  rounding = 8,         -- surfaces (window, child, card)
  controlRounding = 6,  -- 0.75 * rounding
  padding = 12,         -- surface/content padding
  spacing = 6,
  fieldWidth = 150,     -- right-aligned control width in a card row
  rowHeight = 28,       -- sidebar row
  framePadding = { 10, 5 },
  itemGap = 8,          -- horizontal item spacing
  scrollbarSize = 10,
  displayMargin = 40,   -- the window never grows closer than this to the display edges
  maxScale = 1.6,       -- maximum size relative to the default size
}

local function v4(c) return im.ImVec4(c[1], c[2], c[3], c[4]) end

local function pushColor(index, color)
  im.PushStyleColor2(index, v4(color))
  opened(popColor)
end

local function pushVar(index, value)
  if type(value) == 'table' then im.PushStyleVar2(index, im.ImVec2(value[1], value[2]))
  else im.PushStyleVar1(index, value) end
  opened(popVar)
end

local function buildColors()
  local c = arc.theme.colors
  return {
    { im.Col_Text, c.text }, { im.Col_TextDisabled, c.muted },
    { im.Col_WindowBg, c.background }, { im.Col_ChildBg, c.background },
    { im.Col_PopupBg, c.surface }, { im.Col_Border, c.border },
    { im.Col_FrameBg, c.overlayIdle }, { im.Col_FrameBgHovered, c.surfaceHover },
    { im.Col_FrameBgActive, c.overlayActive },
    { im.Col_TitleBg, c.header }, { im.Col_TitleBgActive, c.header },
    { im.Col_TitleBgCollapsed, c.header },
    { im.Col_Button, c.surface }, { im.Col_ButtonHovered, c.surfaceHover },
    { im.Col_ButtonActive, c.overlayActive },
    { im.Col_Header, c.overlayActive }, { im.Col_HeaderHovered, c.surfaceHover },
    { im.Col_HeaderActive, c.overlayActive },
    { im.Col_CheckMark, c.accent }, { im.Col_SliderGrab, c.accent },
    { im.Col_SliderGrabActive, c.accentHover },
    { im.Col_Separator, c.border },
    { im.Col_ScrollbarBg, c.clear }, { im.Col_ScrollbarGrab, c.border },
    { im.Col_ScrollbarGrabHovered, c.muted }, { im.Col_ScrollbarGrabActive, c.accent },
  }
end

local function buildVars()
  local t = arc.theme
  return {
    { im.StyleVar_WindowRounding, t.rounding }, { im.StyleVar_ChildRounding, t.rounding },
    { im.StyleVar_PopupRounding, t.controlRounding }, { im.StyleVar_FrameRounding, t.controlRounding },
    { im.StyleVar_GrabRounding, t.controlRounding }, { im.StyleVar_ScrollbarRounding, t.controlRounding },
    { im.StyleVar_WindowBorderSize, 1 }, { im.StyleVar_ChildBorderSize, 0 },
    { im.StyleVar_FrameBorderSize, 0 },
    { im.StyleVar_WindowPadding, { t.padding, t.padding } },
    { im.StyleVar_FramePadding, t.framePadding },
    { im.StyleVar_ItemSpacing, { t.itemGap, t.spacing } },
    { im.StyleVar_ScrollbarSize, t.scrollbarSize },
  }
end

-- Built on first use (ui_imgui enums only exist at call time) and reused every frame, so the theme
-- is read once. Pushes and pops use the stored list lengths.
local colorList, varList

local function styleLists()
  if not colorList then colorList, varList = buildColors(), buildVars() end
  return colorList, varList
end

function arc.pushStyle()
  local colors, vars = styleLists()
  for _, e in ipairs(colors) do pushColor(e[1], e[2]) end
  for _, e in ipairs(vars) do pushVar(e[1], e[2]) end
end

function arc.popStyle()
  local colors, vars = styleLists()
  im.PopStyleVar(#vars)
  for _ = 1, #vars do closed() end
  im.PopStyleColor(#colors)
  for _ = 1, #colors do closed() end
end

local function shown(label)
  local suffix = label:find('##', 1, true)
  return suffix and label:sub(1, suffix - 1) or label
end

local function textWidth(text) return im.CalcTextSize(text).x end

local function buttonWidth(label) return textWidth(shown(label)) + 2 * arc.theme.framePadding[1] end

-- Width a label + control row needs; `ctrlW` nil is a slider or input field.
local function rowNeed(label, ctrlW)
  return textWidth(shown(label)) + arc.theme.itemGap + (ctrlW or arc.theme.fieldWidth)
end

-- Layout measured while a page draws: lines started, list heights, and the widest row.
-- Wrapped text and filling lists count as zero width.
local lines, fixed, rowW, widest, onSameLine, measuring = 0, 0, 0, 0, false, true

local function item(width, count, px)
  if not measuring then return end
  if onSameLine then
    rowW = rowW + arc.theme.itemGap + width
  else
    lines, fixed, rowW = lines + (count or 1), fixed + (px or 0), width
  end
  onSameLine = false
  if rowW > widest then widest = rowW end
end

-- Widest row, lines, and fixed list height drawn in the last window frame.
function arc._measure() return widest, lines, fixed end

local function sidebarWidth(collapsed)
  local t = arc.theme
  return collapsed and math.max(t.iconBarWidth, im.GetFontSize() + 4 * t.iconInset + 4) or t.sidebarWidth
end

local function lineHeight() return im.GetFrameHeight() + arc.theme.spacing end

-- Widest declared row of any page. A row is an array of button labels (a plain or arc.buttons row),
-- {slider = label} or {toggle = label}.
local function contentWidth(pages)
  local w = 0
  for _, page in ipairs(pages) do
    for _, r in ipairs(page.rows or {}) do
      local need
      if r.slider then need = rowNeed(r.slider)
      elseif r.toggle then need = rowNeed(r.toggle, im.GetFrameHeight())
      else
        need = (#r - 1) * arc.theme.itemGap
        for _, label in ipairs(r) do need = need + buttonWidth(label) end
      end
      w = math.max(w, need)
    end
  end
  return w
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- Returns min, default, and max window sizes as {x, y}; see the header comment.
local function windowSizes(layout)
  local t = arc.theme
  local p = t.padding
  local pages = layout.pages
  local collapsed = layout.collapsed and layout.collapsed[0]
  local titleH = im.GetFrameHeight()
  -- Content insets and card insets (both sides each), scrollbar, window border (2 x 1 px).
  local chromeW = 4 * p + t.scrollbarSize + 2
  local chromeH = titleH + 2 * p + 2
  local rowsW = contentWidth(pages)
  local headerH = t.headerHeight + 2 * t.spacing
  local pageH = 0
  for _, page in ipairs(pages) do
    pageH = math.max(pageH, (page.lines or 0) * lineHeight() + (page.fixed or 0))
  end
  local sidebarH = (#pages + 1) * (t.rowHeight + t.spacing) + t.spacing
  local display = im.GetMainViewport().Size
  local capW = math.max(1, display.x - 2 * t.displayMargin)
  local capH = math.max(1, display.y - 2 * t.displayMargin)
  local minW = math.min(sidebarWidth(collapsed) + chromeW + rowsW, capW)
  local minH = math.min(chromeH + math.max(sidebarH, headerH + lineHeight()), capH)
  local defW = clamp(sidebarWidth(false) + chromeW + rowsW, minW, capW)
  local defH = clamp(chromeH + headerH + pageH, minH, capH)
  local maxW = clamp(defW * t.maxScale, defW, display.x)
  local maxH = clamp(defH * t.maxScale, defH, display.y)
  return { minW, minH }, { defW, defH }, { maxW, maxH }
end

local function drawWindow(title, openPtr, layout, bodyFn, ...)
  arc.pushStyle()
  local min, default, max = windowSizes(layout)
  im.SetNextWindowSize(im.ImVec2(default[1], default[2]), im.Cond_FirstUseEver)
  -- Also clamps a size saved by an older menu under the same title.
  im.SetNextWindowSizeConstraints(im.ImVec2(min[1], min[2]), im.ImVec2(max[1], max[2]))
  local flags = bit.bor(im.WindowFlags_NoCollapse, im.WindowFlags_NoScrollbar,
    im.WindowFlags_NoScrollWithMouse, im.WindowFlags_NoFocusOnAppearing)
  -- Apply zero padding only for Begin so children can use the theme padding.
  pushVar(im.StyleVar_WindowPadding, { 0, 0 })
  local paddingDepth = uN
  local beginWindow = im.Begin
  opened(endWindow)
  local visible = beginWindow(title, openPtr, flags)
  popVar()
  -- End takes the padding entry now that Begin has consumed the temporary padding.
  uFn[paddingDepth] = endWindow
  closed()
  lines, fixed, rowW, widest, onSameLine, measuring = 0, 0, 0, 0, false, true
  if visible then bodyFn(...) end
end

function arc.window(title, openPtr, layout, bodyFn, ...)
  if not openPtr[0] then return end
  local depth = uN
  local ok, err = pcall(drawWindow, title, openPtr, layout, bodyFn, ...)
  local clean, cleanupError = unwind(depth)
  if not ok then error(err, 0) end
  if not clean then error(cleanupError, 0) end
end

local function P(x, y) return im.ImVec2(x, y) end
local function line(dl, x1, y1, x2, y2, col, th) im.ImDrawList_AddLine(dl, P(x1, y1), P(x2, y2), col, th) end

-- Vector glyphs drawn into the s x s box at (x, y); stroke width follows the font size.
arc.icons = {
  menu = function(dl, x, y, s, col, th)
    for i = 1, 3 do line(dl, x + s * 0.1, y + s * 0.25 * i, x + s * 0.9, y + s * 0.25 * i, col, th) end
  end,
  car = function(dl, x, y, s, col, th)
    im.ImDrawList_AddRect(dl, P(x + s * 0.05, y + s * 0.45), P(x + s * 0.95, y + s * 0.72), col, s * 0.08, 0, th)
    line(dl, x + s * 0.22, y + s * 0.45, x + s * 0.34, y + s * 0.22, col, th)
    line(dl, x + s * 0.34, y + s * 0.22, x + s * 0.66, y + s * 0.22, col, th)
    line(dl, x + s * 0.66, y + s * 0.22, x + s * 0.78, y + s * 0.45, col, th)
    im.ImDrawList_AddCircleFilled(dl, P(x + s * 0.28, y + s * 0.76), s * 0.12, col, 0)
    im.ImDrawList_AddCircleFilled(dl, P(x + s * 0.72, y + s * 0.76), s * 0.12, col, 0)
  end,
  drive = function(dl, x, y, s, col, th)
    local cx, cy, r = x + s * 0.5, y + s * 0.5, s * 0.45
    im.ImDrawList_AddCircle(dl, P(cx, cy), r, col, 0, th)
    im.ImDrawList_AddCircleFilled(dl, P(cx, cy), s * 0.12, col, 0)
    line(dl, cx - r, cy, cx + r, cy, col, th)
    line(dl, cx, cy, cx, cy + r, col, th)
  end,
  gps = function(dl, x, y, s, col, th)
    local cx, cy, r = x + s * 0.5, y + s * 0.38, s * 0.28
    im.ImDrawList_AddCircle(dl, P(cx, cy), r, col, 0, th)
    im.ImDrawList_AddCircleFilled(dl, P(cx, cy), s * 0.1, col, 0)
    line(dl, cx - r * 0.8, cy + r * 0.6, cx, y + s * 0.95, col, th)
    line(dl, cx + r * 0.8, cy + r * 0.6, cx, y + s * 0.95, col, th)
  end,
  world = function(dl, x, y, s, col, th)
    local cx, cy, r = x + s * 0.5, y + s * 0.5, s * 0.45
    im.ImDrawList_AddCircle(dl, P(cx, cy), r, col, 0, th)
    line(dl, cx - r, cy, cx + r, cy, col, th)
    -- A meridian as two cubic half-ellipses (control offset 4/3 of the half width).
    for _, side in ipairs({ -1, 1 }) do
      local k = side * r * 0.6
      im.ImDrawList_AddBezierCubic(dl, P(cx, cy - r), P(cx + k, cy - r), P(cx + k, cy + r), P(cx, cy + r), col, th, 0)
    end
  end,
  spawn = function(dl, x, y, s, col, th)
    line(dl, x + s * 0.1, y + s * 0.5, x + s * 0.9, y + s * 0.5, col, th * 1.5)
    line(dl, x + s * 0.5, y + s * 0.1, x + s * 0.5, y + s * 0.9, col, th * 1.5)
  end,
  fun = function(dl, x, y, s, col, th)
    -- A lightning bolt as one zigzag polyline.
    local points = {{0.6, 0.05}, {0.28, 0.55}, {0.55, 0.55}, {0.4, 0.95}, {0.75, 0.42}, {0.48, 0.42}, {0.6, 0.05}}
    for i = 1, #points - 1 do
      line(dl, x + s * points[i][1], y + s * points[i][2], x + s * points[i + 1][1], y + s * points[i + 1][2], col, th)
    end
  end,
  keys = function(dl, x, y, s, col, th)
    im.ImDrawList_AddCircle(dl, P(x + s * 0.27, y + s * 0.5), s * 0.2, col, 0, th)
    line(dl, x + s * 0.47, y + s * 0.5, x + s * 0.95, y + s * 0.5, col, th)
    line(dl, x + s * 0.78, y + s * 0.5, x + s * 0.78, y + s * 0.7, col, th)
    line(dl, x + s * 0.92, y + s * 0.5, x + s * 0.92, y + s * 0.66, col, th)
  end,
}

-- Unformatted tooltip for the last item, only while the mouse is over it.
local function tooltip(text)
  -- Without NoNavOverride, keyboard/gamepad nav makes IsItemHovered report the nav-focused item
  -- (the toggle row) and places the tooltip there, whatever the mouse hovers.
  if not im.IsItemHovered(im.HoveredFlags_NoNavOverride) then return end
  local mouse = im.GetMousePos()
  im.SetNextWindowPos(P(mouse.x + 16, mouse.y + 10))
  -- Older bindings return nothing from BeginTooltip; only an explicit false means it did not open.
  if im.BeginTooltip() == false then return end
  opened(endTooltip)
  im.TextUnformatted(text)
  im.EndTooltip()
  closed()
end

-- One sidebar row: a selectable with an icon, the `text` when given, and a `tip` on hover. Returns clicked.
local function sidebarRow(id, icon, text, tip, selected, width, collapsed)
  local t = arc.theme
  local clicked = im.Selectable1(id, selected, 0, P(width, t.rowHeight))
  local origin = im.GetItemRectMin()
  local s = im.GetFontSize()
  local dl = im.GetWindowDrawList()
  local col = im.GetColorU322(v4(selected and t.colors.accent or t.colors.text))
  local x = collapsed and origin.x + (width - s) / 2 or origin.x + t.iconInset + 2
  local drawIcon = arc.icons[icon]
  if drawIcon then drawIcon(dl, x, origin.y + (t.rowHeight - s) / 2, s, col, math.max(1, s / 10)) end
  if text then
    im.ImDrawList_AddText1(dl, P(x + s + 10, origin.y + (t.rowHeight - im.GetTextLineHeight()) / 2), col, text)
  end
  if tip then tooltip(tip) end
  return clicked and true or false
end

function arc.sidebar(items, page, collapsedPtr)
  local t = arc.theme
  local found = false
  for _, it in ipairs(items) do if it.id == page then found = true break end end
  if not found then page = items[1] and items[1].id end

  local nextPage = page
  local collapsed = collapsedPtr and collapsedPtr[0] or false
  local inset = collapsed and t.iconInset or t.padding
  pushColor(im.Col_ChildBg, t.colors.header)
  -- Padding is applied by hand: ImGui gives a child zero padding when ChildBorderSize is 0.
  local sidebarVisible = im.BeginChild1('##arc_sidebar', P(sidebarWidth(collapsed), 0), true)
  opened(endChild)
  if sidebarVisible then
    im.SetCursorPosY(t.padding)
    im.Indent(inset)
    local width = im.GetContentRegionAvail().x - inset
    if collapsedPtr then
      local tip = collapsed and 'Expand sidebar' or 'Collapse sidebar'
      if sidebarRow('##arc_sidebar_toggle', 'menu', nil, tip, false, width, collapsed) then
        collapsedPtr[0] = not collapsed
      end
      im.Spacing()
    end
    for _, it in ipairs(items) do
      local text = not collapsed and it.label or nil
      local tip = collapsed and it.label or nil
      if sidebarRow('##' .. it.id, it.icon, text, tip, it.id == page, width, collapsed) then nextPage = it.id end
    end
  end
  im.EndChild()
  closed()
  popColor()
  closed()

  im.SameLine(0, 0)
  local contentVisible = im.BeginChild1('##arc_content', P(0, 0), true)
  opened(endChild)
  -- Inner child inset by the theme padding (left, top, right, bottom) holds the page content.
  local p = t.padding
  im.SetCursorPos(P(p, p))
  local avail = im.GetContentRegionAvail()
  local innerVisible = im.BeginChild1('##arc_content_inner', P(avail.x - p, avail.y - p), false)
  opened(endChild)
  -- Both children stay open for arc.window to close.
  return page, (contentVisible and innerVisible) and true or false, nextPage
end

function arc.header(title)
  local h = arc.theme.headerHeight
  local y = im.GetCursorPosY()
  im.SetCursorPosY(y + (h - im.GetTextLineHeight()) / 2)
  im.TextUnformatted(title)
  im.SetCursorPosY(y + h)
  im.Separator()
  im.Spacing()
end

function arc.card(title, bodyFn, ...)
  local t = arc.theme
  local dl = im.GetWindowDrawList()
  local p0 = im.GetCursorScreenPos()
  local width = im.GetContentRegionAvail().x
  item(0, 2) -- title line plus the card's padding and spacing
  -- Two channels so the background is painted behind content whose height is unknown yet.
  im.ImDrawList_ChannelsSplit(dl, 2)
  opened(mergeChannels, dl)
  im.ImDrawList_ChannelsSetCurrent(dl, 1)
  im.BeginGroup()
  opened(endGroup)
  im.PushID1(title)
  opened(popID)
  im.Indent(t.padding)
  im.Dummy(im.ImVec2(1, t.padding / 2))
  im.TextColored(v4(t.colors.accent), '%s', title)
  im.Separator()
  im.Spacing()
  bodyFn(...)
  im.Dummy(im.ImVec2(1, t.padding / 2))
  im.Unindent(t.padding)
  im.PopID()
  closed()
  im.EndGroup()
  closed()
  local p1 = im.ImVec2(p0.x + width, im.GetItemRectMax().y)
  im.ImDrawList_ChannelsSetCurrent(dl, 0)
  im.ImDrawList_AddRectFilled(dl, p0, p1, im.GetColorU322(v4(t.colors.surface)), t.rounding)
  im.ImDrawList_AddRect(dl, p0, p1, im.GetColorU322(v4(t.colors.border)), t.rounding)
  im.ImDrawList_ChannelsMerge(dl)
  closed()
  im.Spacing()
end

-- Width left in the current row up to the card's right padding.
function arc.availWidth()
  return im.GetContentRegionAvail().x - arc.theme.padding
end

-- Label on the left, control pinned to the right edge of the row. `ctrlW` nil fills the space
-- after the label. The control's ID is '##' .. label.
local function row(label, ctrlW, drawControl, clickableLabel)
  local x0 = im.GetCursorPosX()
  local right = x0 + arc.availWidth()
  local text = shown(label)
  local id = '##' .. label
  item(rowNeed(label, ctrlW))
  local labelEnd = x0 + textWidth(text) + arc.theme.itemGap
  ctrlW = ctrlW or math.max(1, right - labelEnd)
  im.AlignTextToFramePadding()
  im.TextUnformatted(text)
  local labelClicked = false
  local hitSize = clickableLabel and im.GetItemRectSize()
  if hitSize and hitSize.x > 0 and hitSize.y > 0 then
    -- Keep the text and button on the same layout line while overlaying the hit box.
    im.SameLine(0, 0)
    im.SetCursorScreenPos(im.GetItemRectMin())
    im.PushID1('arc_toggle_labels')
    opened(popID)
    labelClicked = im.InvisibleButton(id .. ':label', hitSize)
    im.PopID()
    closed()
  end
  im.SameLine(math.max(right - ctrlW, labelEnd), 0)
  return drawControl(id, ctrlW), labelClicked
end

function arc.toggle(label, ptr)
  local changed, labelClicked = row(label, im.GetFrameHeight(), function(id) return im.Checkbox(id, ptr) end, true)
  if changed then return true end
  if labelClicked then ptr[0] = not ptr[0] end
  return labelClicked and true or false
end

-- Rounds v to the precision of fmt's first conversion spec, as ImGui's RoundScalarWithFormat does.
local function roundToFormat(fmt, v)
  local spec = fmt:gsub('%%%%', ''):match('%%[-+ #0]*%d*%.?%d*[eEfFgG]')
  return spec and tonumber(spec:format(v)) or v
end

-- Returns changed (value moved this frame) and released (edit finished this frame).
-- The value is drawn right-aligned left of an unlabeled slider so the grab never covers it.
-- The empty in-frame format hides ImGui's text and rounding, so arc rounds to fmt and clamps; ctrl+click input still works.
function arc.slider(label, ptr, min, max, fmt)
  fmt = fmt or '%.2f'
  local changed, released = false, false
  row(label, arc.theme.fieldWidth, function(id, w)
    local value = fmt:format(ptr[0])
    local valueW = math.max(textWidth(fmt:format(min)), textWidth(fmt:format(max)), textWidth(value))
    local gap = arc.theme.itemGap
    im.SetCursorPosX(im.GetCursorPosX() + valueW - textWidth(value))
    im.TextUnformatted(value)
    im.SameLine(0, gap)
    im.SetNextItemWidth(math.max(1, w - valueW - gap))
    changed = im.SliderFloat(id, ptr, min, max, '') and true or false
    if changed then ptr[0] = math.min(max, math.max(min, roundToFormat(fmt, ptr[0]))) end
    released = im.IsItemDeactivatedAfterEdit() and true or false
  end)
  return changed, released
end

function arc.input(label, buf, size)
  return row(label, nil, function(id, w)
    im.SetNextItemWidth(w)
    return im.InputText(id, buf, size)
  end) and true or false
end

-- Button sized to its label. Use a '###id' suffix to keep the ID stable while the label changes.
function arc.button(label)
  item(buttonWidth(label))
  return im.Button(label) and true or false
end

-- A row of buttons that fills the card with equal widths when every label fits that width, and
-- falls back to label-sized buttons in a narrow window, so it needs no more width than a plain row.
-- Returns the index of the clicked button, or nil.
function arc.buttons(labels)
  local gap = arc.theme.itemGap
  local count = #labels
  local need, widest = (count - 1) * gap, 0
  for _, label in ipairs(labels) do
    local w = buttonWidth(label)
    need, widest = need + w, math.max(widest, w)
  end
  item(need)
  local equal = math.floor((arc.availWidth() - (count - 1) * gap) / count)
  local size = im.ImVec2(equal >= widest and equal or 0, 0)
  local clicked
  for i, label in ipairs(labels) do
    if i > 1 then im.SameLine(0, gap) end
    if im.Button(label, size) then clicked = i end
  end
  return clicked
end

-- Read-only row: a muted label on the left and the value right-aligned in the theme color named
-- by `tone` (default text). A value too long for the row wraps onto the next line.
function arc.field(label, value, tone)
  local t = arc.theme
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  item(0)
  pushColor(im.Col_Text, t.colors.muted)
  im.TextUnformatted(label)
  popColor()
  closed()
  local valueW = textWidth(value)
  if textWidth(label) + t.itemGap + valueW <= avail then im.SameLine(x0 + avail - valueW, 0) end
  pushColor(im.Col_Text, t.colors[tone or 'text'])
  im.PushTextWrapPos(x0 + avail)
  opened(popTextWrap)
  im.TextUnformatted(value)
  im.PopTextWrapPos()
  closed()
  popColor()
  closed()
end

-- Puts the next widget on the current row (button rows, a text after a button).
function arc.sameLine()
  onSameLine = true
  im.SameLine()
end

-- Unformatted text wrapped at the card's right padding; `muted` draws it in the muted color.
function arc.text(str, muted)
  item(0)
  if muted then pushColor(im.Col_Text, arc.theme.colors.muted) end
  im.PushTextWrapPos(im.GetCursorPosX() + arc.availWidth())
  opened(popTextWrap)
  im.TextUnformatted(str)
  im.PopTextWrapPos()
  closed()
  if muted then popColor() closed() end
end

-- Scrollable bordered list region. `width` nil fills the row up to the card's right padding.
function arc.list(id, width, height, bodyFn)
  item(0, 0, height + arc.theme.spacing)
  pushVar(im.StyleVar_ChildBorderSize, 1)
  local visible = im.BeginChild1(id, im.ImVec2(width or arc.availWidth(), height), true)
  opened(endChild)
  -- Rows inside the list are not page rows; arc.window resets the flag if bodyFn raises.
  measuring = false
  if visible then bodyFn() end
  measuring = true
  im.EndChild()
  closed()
  popVar()
  closed()
end

-- One row of an arc.list; returns true when clicked.
function arc.selectable(label, selected)
  return im.Selectable1(label, selected) and true or false
end

return arc
