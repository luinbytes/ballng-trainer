-- Arc-styled widget layer over BeamNG's ImGui binding (ui_imgui).
-- Port of the Arc UI egui library's compact composition (arc/examples/fidelity.rs) with the rose dark
-- theme; no Lua version exists.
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
-- Layout: arc.sidebar draws the fixed page header (icon and title of the shown page, 52 high) above a
-- scrolling content child inset 12. Cards sit 9 apart. arc.columns splits the width into two equal
-- columns 9 apart and stacks them when a column would be narrower than theme.columnMin. Every row
-- widget fits the width it is given: labels wrap, button rows become a grid, inputs and key rows drop
-- below their label, so nothing clips or scrolls sideways.
--
-- arc.sidebar(items, page, collapsedPtr, resetScroll) returns `page, visible, nextPage`. `visible` is false when the content
-- child is clipped, so callers may skip drawing the page; the children stay open and arc.window closes them.
-- Set `resetScroll` to start the scrollable content at the top on this frame.
-- Items are {id, label, icon}; `icon` names an arc.icons glyph. With a `collapsedPtr` (BoolPtr) a toggle row at
-- the top switches between the labeled sidebar and an icon bar; the click takes effect next frame.
--
-- arc.window(title, openPtr, layout, bodyFn, ...) opens at theme.windowSize on first use, never smaller than
-- the sidebar plus theme.minContentWidth, never larger than theme.maxScale times the default, and always
-- inside the display. `layout` = {pages, collapsed}: the sidebar items and the collapsed pointer.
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
-- the compact_rose overrides from theme/mod.rs. Metrics follow the compact density in
-- arc/src/theme/metrics.rs and the fidelity example's shell.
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
  windowSize = { 880, 600 }, -- first-use size
  minContentWidth = 300, -- narrowest content child; widgets reflow down to it
  sidebarWidth = 200,
  iconBarWidth = 44,    -- collapsed sidebar; grows with the font so icons keep their inset
  iconInset = 6,        -- collapsed sidebar row inset
  headerHeight = 52,
  rounding = 8,         -- surfaces (window, child, card)
  controlRounding = 6,  -- 0.75 * rounding
  padding = 12,         -- surface/content padding
  spacing = 6,
  cardGap = 9,          -- between cards and columns (1.5 x spacing)
  rowGap = 4,           -- between rows inside a card
  cardHeaderPadding = 6, -- vertical padding around a card title
  columnMin = 260,      -- arc.columns stacks below this column width
  labelMin = 80,        -- a key row moves its controls below a label narrower than this
  inputMin = 120,       -- an input row moves its field below a label that leaves less than this
  keyGap = 3,           -- between key caps
  grabSize = 12,        -- slider grab diameter
  trackHeight = 4,      -- slider track thickness
  framePadding = { 10, 5 },
  itemGap = 8,          -- horizontal item spacing
  scrollbarSize = 10,
  rowHeight = 28,       -- sidebar row
  displayMargin = 40,   -- the window never opens closer than this to the display edges
  maxScale = 1.6,       -- maximum size relative to the default size
}

local function v4(c) return im.ImVec4(c[1], c[2], c[3], c[4]) end
local function u32(c) return im.GetColorU322(v4(c)) end

local function pushColor(index, color)
  im.PushStyleColor2(index, v4(color))
  opened(popColor)
end

local function pushVar(index, value)
  if type(value) == 'table' then im.PushStyleVar2(index, im.ImVec2(value[1], value[2]))
  else im.PushStyleVar1(index, value) end
  opened(popVar)
end

local function popColors(n) for _ = 1, n do popColor() closed() end end
local function popVars(n) for _ = 1, n do popVar() closed() end end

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
    { im.Col_Button, c.surfaceHover }, { im.Col_ButtonHovered, c.border },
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

-- Window-local x of the right edge rows fill up to: a card's inner edge or a column's edge. nil is the
-- content region's edge. arc.window resets it every frame.
local edge

-- Width from the cursor to the current right edge.
function arc.availWidth()
  if edge then return edge - im.GetCursorPosX() end
  return im.GetContentRegionAvail().x
end

-- Unformatted text wrapped at window-local x `wrapX`.
local function wrapped(text, wrapX)
  im.PushTextWrapPos(wrapX)
  opened(popTextWrap)
  im.TextUnformatted(text)
  im.PopTextWrapPos()
  closed()
end

local function sidebarWidth(collapsed)
  local t = arc.theme
  return collapsed and math.max(t.iconBarWidth, im.GetFontSize() + 4 * t.iconInset + 4) or t.sidebarWidth
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- Returns min, default, and max window sizes as {x, y}; see the header comment.
local function windowSizes(layout)
  local t = arc.theme
  local p = t.padding
  local collapsed = layout.collapsed and layout.collapsed[0]
  local frameH = im.GetFrameHeight()
  local display = im.GetMainViewport().Size
  local capW = math.max(1, display.x - 2 * t.displayMargin)
  local capH = math.max(1, display.y - 2 * t.displayMargin)
  -- Title bar and window border (2 x 1 px) around the header, content insets, and three rows.
  local contentH = frameH + 2 + t.headerHeight + 2 * p + 3 * (frameH + t.rowGap)
  local sidebarH = frameH + 2 + 2 * p + (#(layout.pages or {}) + 1) * (t.rowHeight + t.spacing)
  local minW = math.min(sidebarWidth(collapsed) + 2 * p + 2 + t.minContentWidth, capW)
  local minH = math.min(math.max(contentH, sidebarH), capH)
  local defW = clamp(t.windowSize[1], minW, capW)
  local defH = clamp(t.windowSize[2], minH, capH)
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
  edge = nil
  if visible then bodyFn(...) end
end

function arc.window(title, openPtr, layout, bodyFn, ...)
  if not openPtr[0] then return end
  local depth = uN
  local ok, err = pcall(drawWindow, title, openPtr, layout, bodyFn, ...)
  local clean, cleanupError = unwind(depth)
  edge = nil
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

local function drawIcon(dl, icon, x, y, s, col)
  local fn = arc.icons[icon]
  if fn then fn(dl, x, y, s, col, math.max(1, s / 10)) end
end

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
  local col = u32(selected and t.colors.accent or t.colors.text)
  local x = collapsed and origin.x + (width - s) / 2 or origin.x + t.iconInset + 2
  drawIcon(dl, icon, x, origin.y + (t.rowHeight - s) / 2, s, col)
  if text then
    im.ImDrawList_AddText1(dl, P(x + s + 10, origin.y + (t.rowHeight - im.GetTextLineHeight()) / 2), col, text)
  end
  if tip then tooltip(tip) end
  return clicked and true or false
end

-- Fixed page header at the top of the content child: icon and title, then a full-width rule.
local function header(item)
  local t = arc.theme
  local p, h = t.padding, t.headerHeight
  im.SetCursorPos(P(0, 0))
  local origin = im.GetCursorScreenPos()
  local width = im.GetContentRegionAvail().x
  local dl = im.GetWindowDrawList()
  local s = im.GetFontSize()
  local textX = p
  if item.icon and arc.icons[item.icon] then
    drawIcon(dl, item.icon, origin.x + p, origin.y + (h - s) / 2, s, u32(t.colors.text))
    textX = p + s + t.itemGap
  end
  im.SetCursorPos(P(textX, (h - im.GetTextLineHeight()) / 2))
  im.TextUnformatted(item.label)
  line(dl, origin.x, origin.y + h, origin.x + width, origin.y + h, u32(t.colors.border), 1)
end

function arc.sidebar(items, page, collapsedPtr, resetScroll)
  local t = arc.theme
  local shownItem
  for _, it in ipairs(items) do if it.id == page then shownItem = it break end end
  shownItem = shownItem or items[1]
  page = shownItem and shownItem.id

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
  if contentVisible and shownItem then header(shownItem) end
  -- The scrolling child below the header is inset by the theme padding on every side.
  local p = t.padding
  im.SetCursorPos(P(p, t.headerHeight + p))
  local avail = im.GetContentRegionAvail()
  -- Top-level items in the content are cards and column groups, so this spacing is the card gap.
  pushVar(im.StyleVar_ItemSpacing, { t.itemGap, t.cardGap })
  if resetScroll then im.SetNextWindowScroll(P(0, 0)) end
  local innerVisible = im.BeginChild1('##arc_content_inner', P(math.max(1, avail.x - p), math.max(1, avail.y - p)), false)
  opened(endChild)
  -- Both children and the spacing stay open for arc.window to close.
  return page, (contentVisible and innerVisible) and true or false, nextPage
end

-- Titled card: a compact header strip (title left), a divider, and the body padded by theme.padding.
-- Rows inside fill up to the card's inner right edge.
function arc.card(title, bodyFn, ...)
  local t = arc.theme
  local dl = im.GetWindowDrawList()
  local p0 = im.GetCursorScreenPos()
  local x0 = im.GetCursorPosX()
  local width = arc.availWidth()
  local headerH = im.GetFrameHeight() + 2 * t.cardHeaderPadding
  local outerEdge = edge
  -- Two channels so the background is painted behind content whose height is unknown yet.
  im.ImDrawList_ChannelsSplit(dl, 2)
  opened(mergeChannels, dl)
  im.ImDrawList_ChannelsSetCurrent(dl, 1)
  im.BeginGroup()
  opened(endGroup)
  im.PushID1(title)
  opened(popID)
  im.Indent(t.padding)
  edge = x0 + width - t.padding
  pushVar(im.StyleVar_ItemSpacing, { t.itemGap, 0 })
  im.Dummy(P(1, t.cardHeaderPadding))
  im.AlignTextToFramePadding()
  im.TextColored(v4(t.colors.text), '%s', title)
  im.Dummy(P(1, t.cardHeaderPadding + t.padding))
  popVar()
  closed()
  pushVar(im.StyleVar_ItemSpacing, { t.itemGap, t.rowGap })
  bodyFn(...)
  im.Dummy(P(1, t.padding - t.rowGap))
  popVar()
  closed()
  edge = outerEdge
  im.Unindent(t.padding)
  im.PopID()
  closed()
  im.EndGroup()
  closed()
  local p1 = P(p0.x + width, im.GetItemRectMax().y)
  im.ImDrawList_ChannelsSetCurrent(dl, 0)
  im.ImDrawList_AddRectFilled(dl, p0, p1, u32(t.colors.surface), t.rounding)
  line(dl, p0.x, p0.y + headerH, p0.x + width, p0.y + headerH, u32(t.colors.border), 1)
  im.ImDrawList_AddRect(dl, p0, p1, u32(t.colors.border), t.rounding)
  im.ImDrawList_ChannelsMerge(dl)
  closed()
end

local function column(x, width, fn, ...)
  edge = x + width
  im.BeginGroup()
  opened(endGroup)
  fn(...)
  im.EndGroup()
  closed()
end

-- Two equal columns theme.cardGap apart; `left(...)` then `right(...)` stacked in one column when a
-- column would be narrower than theme.columnMin.
function arc.columns(left, right, ...)
  local t = arc.theme
  local x0 = im.GetCursorPosX()
  local width = math.floor((arc.availWidth() - t.cardGap) / 2)
  if width < t.columnMin then
    left(...)
    right(...)
    return
  end
  local outerEdge = edge
  column(x0, width, left, ...)
  im.SameLine(0, 0)
  im.SetCursorPosX(x0 + width + t.cardGap)
  column(x0 + width + t.cardGap, width, right, ...)
  edge = outerEdge
end

-- Label text wrapped to `width` and aligned with frame-height controls on its first line.
local function label(text, x0, width)
  im.AlignTextToFramePadding()
  wrapped(text, x0 + math.max(1, width))
end

-- Arc switch: one transparent button over the whole row (label, gap, and switch) takes mouse, keyboard
-- and gamepad input and draws ImGui's own focus frame; the pill is painted over it. Returns changed.
-- A hidden Checkbox would not do: its square is narrower than the pill and, checked, paints
-- Col_CheckboxSelectedBg, which the game binding does not export.
function arc.toggle(text, ptr)
  local t = arc.theme
  local c = t.colors
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  local frameH = im.GetFrameHeight()
  local switchH = math.floor(im.GetFontSize() * 1.25 + 0.5)
  local switchW = math.floor(switchH * 1.8 + 0.5)
  local top = im.GetCursorScreenPos().y
  label(shown(text), x0, math.max(1, avail - switchW - t.itemGap))
  -- The text rect starts below the row top by the frame padding; the button covers it from the row top.
  local textMin, size = im.GetItemRectMin(), im.GetItemRectSize()
  im.SameLine(0, 0)
  im.SetCursorScreenPos(P(textMin.x, top))
  pushColor(im.Col_Button, c.clear)
  pushColor(im.Col_ButtonHovered, c.clear)
  pushColor(im.Col_ButtonActive, c.clear)
  local changed = im.Button('##' .. text, P(math.max(1, avail), math.max(frameH, textMin.y + size.y - top))) and true or false
  popColors(3)
  if changed then ptr[0] = not ptr[0] end
  local hovered = im.IsItemHovered()
  local row = im.GetItemRectMin()
  local x2 = row.x + avail
  local x1, cy = x2 - switchW, row.y + frameH / 2
  local on = ptr[0] and true or false
  local fill = on and (hovered and c.accentHover or c.accent) or (hovered and c.border or c.surfaceHover)
  local dl = im.GetWindowDrawList()
  im.ImDrawList_AddRectFilled(dl, P(x1, cy - switchH / 2), P(x2, cy + switchH / 2), u32(fill), switchH / 2)
  local knobR = switchH / 2 - 3
  local knobX = on and x2 - switchH / 2 or x1 + switchH / 2
  im.ImDrawList_AddCircleFilled(dl, P(knobX, cy), knobR, u32(on and c.backdrop or c.muted), 0)
  return changed
end

-- Rounds v to the precision of fmt's first conversion spec, as ImGui's RoundScalarWithFormat does.
local function roundToFormat(fmt, v)
  local spec = fmt:gsub('%%%%', ''):match('%%[-+ #0]*%d*%.?%d*[eEfFgG]')
  return spec and tonumber(spec:format(v)) or v
end

-- Per slider ID, last frame: hot (hovered, nav-focused or held), hovered by the mouse, nav-focused, active,
-- and editing (ImGui's Ctrl+click / Enter text entry replaced the slider).
local sliders = {}

-- Colors cleared over the slider: everything while the track shows, only the grab during text entry.
-- Built on first use (ui_imgui enums only exist at call time).
local sliderHidden, editorHidden

-- Labeled slider: the label left and the formatted value right above a full-width slim track.
-- Returns changed (value moved this frame) and released (edit finished this frame). The ImGui slider
-- under the track gets `fmt`, so keyboard and gamepad steps follow its precision (whole steps for a
-- %.0f range up to 100); its frame, grab and value text are transparent while the track shows.
-- During text entry the track is not drawn and the field keeps its themed frame and text, so the
-- typed digits stay legible. arc rounds typed values to fmt and clamps them.
function arc.slider(text, ptr, min, max, fmt)
  fmt = fmt or '%.2f'
  local t = arc.theme
  local c = t.colors
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  local id = '##' .. text
  local value = fmt:format(ptr[0])
  local valueW = textWidth(value)
  wrapped(shown(text), x0 + math.max(1, avail - valueW - t.itemGap))
  im.SameLine(0, 0)
  im.SetCursorPosX(x0 + math.max(0, avail - valueW))
  pushColor(im.Col_Text, c.muted)
  im.TextUnformatted(value)
  popColor()
  closed()

  local last = sliders[id]
  if not last then last = {} sliders[id] = last end
  -- Text entry starts on Ctrl+click over the slider or Enter on the focused slider; ImGui draws the field
  -- in the same call, so this frame must already show it. Other ways in (Tab, a long gamepad press) are
  -- picked up after one frame through io.WantTextInput.
  local io = im.GetIO()
  local entering = (last.hovered and io.KeyCtrl and im.IsMouseClicked(im.MouseButton_Left))
    or (last.focused and (im.IsKeyPressed(im.Key_Enter, false) or im.IsKeyPressed(im.Key_KeypadEnter, false)))
  local editing = (last.editing or entering) and true or false
  pushVar(im.StyleVar_FramePadding, { t.framePadding[1], 1 })
  pushVar(im.StyleVar_GrabMinSize, t.grabSize)
  if not sliderHidden then
    editorHidden = { im.Col_SliderGrab, im.Col_SliderGrabActive }
    sliderHidden = { im.Col_FrameBg, im.Col_FrameBgHovered, im.Col_FrameBgActive, im.Col_SliderGrab,
      im.Col_SliderGrabActive, im.Col_Text }
  end
  local hidden = editing and editorHidden or sliderHidden
  for _, index in ipairs(hidden) do pushColor(index, c.clear) end
  local origin = im.GetCursorScreenPos()
  local width = math.max(1, avail)
  if not editing then
    local h = im.GetFrameHeight()
    -- ImGui keeps 2 px of grab padding and centers the grab on the usable length.
    local x1, x2 = origin.x + 2 + t.grabSize / 2, origin.x + width - 2 - t.grabSize / 2
    local span = max - min
    local frac = span > 0 and clamp((ptr[0] - min) / span, 0, 1) or 0
    local gx, cy = x1 + frac * math.max(0, x2 - x1), origin.y + h / 2
    local half = t.trackHeight / 2
    local dl = im.GetWindowDrawList()
    im.ImDrawList_AddRectFilled(dl, P(x1, cy - half), P(x2, cy + half), u32(c.border), half)
    im.ImDrawList_AddRectFilled(dl, P(x1, cy - half), P(gx, cy + half), u32(c.accent), half)
    im.ImDrawList_AddCircleFilled(dl, P(gx, cy), t.grabSize / 2, u32(last.hot and c.accentHover or c.accent), 0)
    im.ImDrawList_AddCircleFilled(dl, P(gx, cy), t.grabSize / 5, u32(c.text), 0)
  end

  im.SetNextItemWidth(width)
  local changed = im.SliderFloat(id, ptr, min, max, fmt) and true or false
  if changed then ptr[0] = math.min(max, math.max(min, roundToFormat(fmt, ptr[0]))) end
  local released = im.IsItemDeactivatedAfterEdit() and true or false
  local active = im.IsItemActive() and true or false
  last.hot = active or im.IsItemHovered() and true or false
  last.hovered = im.IsItemHovered(im.HoveredFlags_NoNavOverride) and true or false
  last.focused = im.IsItemFocused() and true or false
  -- WantTextInput reports last frame's text field; only a slider already active then can own it.
  last.editing = active and (editing or (last.active and io.WantTextInput)) and true or false
  last.active = active
  popColors(#hidden)
  popVars(2)
  return changed, released
end

-- Label and a text field filling the rest of the row, or the whole next line when the label leaves
-- less than theme.inputMin.
function arc.input(text, buf, size)
  local t = arc.theme
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  local labelText = shown(text)
  local labelW = math.min(textWidth(labelText), avail)
  local fieldW = avail - labelW - t.itemGap
  label(labelText, x0, labelW)
  if fieldW >= t.inputMin then
    im.SameLine(0, 0)
    im.SetCursorPosX(x0 + labelW + t.itemGap)
  else
    fieldW = avail
  end
  im.SetNextItemWidth(math.max(1, fieldW))
  return im.InputText('##' .. text, buf, size) and true or false
end

-- Buttons in a grid that fills the row: as many equal-width buttons per row as the widest label allows,
-- spread evenly over the rows. Returns the index of the clicked button, or nil.
function arc.buttons(labels)
  local gap = arc.theme.itemGap
  local count = #labels
  local widest = 0
  for _, l in ipairs(labels) do widest = math.max(widest, buttonWidth(l)) end
  local avail = arc.availWidth()
  local perRow = clamp(math.floor((avail + gap) / (widest + gap)), 1, count)
  perRow = math.ceil(count / math.ceil(count / perRow))
  local size = P(math.max(1, math.floor((avail - (perRow - 1) * gap) / perRow)), 0)
  local clicked
  for i, l in ipairs(labels) do
    if (i - 1) % perRow ~= 0 then im.SameLine(0, gap) end
    if im.Button(l, size) then clicked = i end
  end
  return clicked
end

-- Read-only row: a muted label on the left and the value right-aligned in the theme color named
-- by `tone` (default text). A value too long for the row wraps onto the next line.
function arc.field(labelText, value, tone)
  local t = arc.theme
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  pushColor(im.Col_Text, t.colors.muted)
  wrapped(labelText, x0 + avail)
  popColor()
  closed()
  local valueW = textWidth(value)
  if textWidth(labelText) + t.itemGap + valueW <= avail then
    im.SameLine(0, 0)
    im.SetCursorPosX(x0 + avail - valueW)
  end
  pushColor(im.Col_Text, t.colors[tone or 'text'])
  wrapped(value, x0 + avail)
  popColor()
  closed()
end

-- Unformatted text wrapped at the row's right edge; `muted` draws it in the muted color.
function arc.text(str, muted)
  if muted then pushColor(im.Col_Text, arc.theme.colors.muted) end
  wrapped(str, im.GetCursorPosX() + arc.availWidth())
  if muted then popColor() closed() end
end

-- Key caps for a BeamNG control name ('ctrl shift f1'), or a muted 'unbound', flowing into rows no wider
-- than maxW (a cap wider than maxW gets a row of its own). Rows are `h` apart. Returns the width of the
-- widest row and the total height. Draws at (x, y) when `dl` is given, else only measures.
local function keyCaps(control, x, y, h, maxW, dl)
  local t = arc.theme
  if not control then
    if dl then
      im.ImDrawList_AddText1(dl, P(x, y + (h - im.GetTextLineHeight()) / 2), u32(t.colors.muted), 'unbound')
    end
    return textWidth('unbound'), h
  end
  local capH = im.GetFontSize() + 4
  local rowW, widest, top = 0, 0, y
  for part in control:gmatch('%S+') do
    local name = part:sub(1, 1):upper() .. part:sub(2)
    local capW = math.max(textWidth(name) + 8, capH)
    if rowW > 0 and rowW + t.keyGap + capW > maxW then
      rowW, top = 0, top + h
    end
    local cx = x + rowW + (rowW > 0 and t.keyGap or 0)
    if dl then
      local capTop = top + (h - capH) / 2
      im.ImDrawList_AddRectFilled(dl, P(cx, capTop), P(cx + capW, capTop + capH), u32(t.colors.overlayIdle), 4)
      im.ImDrawList_AddRect(dl, P(cx, capTop), P(cx + capW, capTop + capH), u32(t.colors.border), 4)
      im.ImDrawList_AddText1(dl, P(cx + (capW - textWidth(name)) / 2, capTop + (capH - im.GetTextLineHeight()) / 2),
        u32(t.colors.text), name)
    end
    rowW = cx + capW - x
    widest = math.max(widest, rowW)
  end
  return widest, top - y + h
end

local KEY_IDLE, KEY_CAPTURING = 'Change', 'Press a key...'

-- Key binding row: the action label left, its key caps and a Change button right. The button reads
-- 'Press a key...' in the accent color while `capturing`; its ID is '###' .. id either way. The controls
-- move below a label narrower than theme.labelMin; when caps and button do not fit one line, the caps
-- wrap and the button goes on the line below them, right-aligned. Returns true when the button is clicked.
function arc.keybind(text, control, capturing, id)
  local t = arc.theme
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  local frameH = im.GetFrameHeight()
  local buttonW = math.max(buttonWidth(KEY_IDLE), buttonWidth(KEY_CAPTURING))
  local capsW = keyCaps(control, 0, 0, frameH, math.huge)
  local controlsW = capsW + t.itemGap + buttonW
  local labelW = avail - controlsW - t.itemGap
  local stacked = labelW < t.labelMin
  local split = controlsW > avail
  label(text, x0, stacked and avail or labelW)
  if not stacked then im.SameLine(0, 0) end
  local capsH
  capsW, capsH = keyCaps(control, 0, 0, frameH, avail)
  im.SetCursorPosX(x0 + math.max(0, avail - (split and capsW or controlsW)))
  local origin = im.GetCursorScreenPos()
  im.Dummy(P(math.max(1, capsW), capsH))
  keyCaps(control, origin.x, origin.y, frameH, avail, im.GetWindowDrawList())
  buttonW = math.max(1, math.min(buttonW, avail))
  if split then im.SetCursorPosX(x0 + avail - buttonW) else im.SameLine(0, t.itemGap) end
  if capturing then pushColor(im.Col_Text, t.colors.accent) end
  local clicked = im.Button((capturing and KEY_CAPTURING or KEY_IDLE) .. '###' .. id, P(buttonW, 0))
  if capturing then popColor() closed() end
  return clicked and true or false
end

-- Scrollable bordered list region. `width` nil fills the row.
function arc.list(id, width, height, bodyFn)
  local t = arc.theme
  pushVar(im.StyleVar_ChildBorderSize, 1)
  pushVar(im.StyleVar_WindowPadding, { t.spacing, t.spacing })
  pushColor(im.Col_ChildBg, t.colors.background)
  local visible = im.BeginChild1(id, P(math.max(1, width or arc.availWidth()), height), true)
  opened(endChild)
  -- Rows fill the list, not the card around it.
  local outerEdge = edge
  edge = nil
  if visible then bodyFn() end
  edge = outerEdge
  im.EndChild()
  closed()
  popColor()
  closed()
  popVars(2)
end

-- One row of an arc.list; returns true when clicked. A label wider than the row wraps: the selectable
-- uses the original label for its ImGui ID, covers the whole wrapped text, and its own one-line text is hidden
-- under the wrapped copy drawn on top.
function arc.selectable(text, selected)
  local x0 = im.GetCursorPosX()
  local avail = arc.availWidth()
  local labelText = shown(text)
  if textWidth(labelText) <= avail then return im.Selectable1(text, selected) and true or false end
  local origin = im.GetCursorScreenPos()
  pushColor(im.Col_Text, arc.theme.colors.clear)
  local clicked = im.Selectable1(text, selected, 0, P(avail, im.CalcTextSize(labelText, nil, false, avail).y))
  popColor()
  closed()
  im.SetCursorScreenPos(origin)
  wrapped(labelText, x0 + avail)
  return clicked and true or false
end

return arc
