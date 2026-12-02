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
-- A label may carry its own '##id' suffix; only the part before it is shown.
--
-- arc.sidebar(items, page) returns `page, visible`. `visible` is false when the content child is
-- clipped, so callers may skip drawing the page; the child is still opened and arc.window closes it.
--
-- Every scope a widget opens (child, PushID, group, channel split, style push, text wrap) is recorded
-- on an unwind stack and removed when it closes normally. If anything raises inside arc.window's
-- body, arc.window closes the leftovers in reverse order before ending the window and re-raising.

local arc = {}

-- Lazy proxy: resolves the global at call time, never at require time.
local im = setmetatable({}, { __index = function(_, k) return ui_imgui[k] end })

-- Unwind stack: parallel arrays of closer function and its single argument (no per-call closures).
local uFn, uArg, uN = {}, {}, 0

local function opened(fn, arg) uN = uN + 1 uFn[uN], uArg[uN] = fn, arg end
local function closed() uFn[uN], uArg[uN] = nil, nil uN = uN - 1 end

-- Run closers newest-first until `depth` remain. A failing closer must not hide the others.
local function unwind(depth)
  while uN > depth do
    local fn, arg = uFn[uN], uArg[uN]
    closed()
    pcall(fn, arg)
  end
end

local function endChild() im.EndChild() end
local function endGroup() im.EndGroup() end
local function popID() im.PopID() end
local function popColors(n) im.PopStyleColor(n) end
local function popTextWrap() im.PopTextWrapPos() end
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
  windowSize = { 880, 600 },
  sidebarWidth = 200,
  headerHeight = 52,
  rounding = 8,         -- surfaces (window, child, card)
  controlRounding = 6,  -- 0.75 * rounding
  padding = 12,         -- surface/content padding
  spacing = 6,
  fieldWidth = 150,     -- right-aligned control width in a card row
  rowHeight = 28,       -- sidebar row
}

local function v4(c) return im.ImVec4(c[1], c[2], c[3], c[4]) end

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
    { im.StyleVar_FramePadding, { 10, 5 } },
    { im.StyleVar_ItemSpacing, { 8, t.spacing } },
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
  for _, e in ipairs(colors) do im.PushStyleColor2(e[1], v4(e[2])) end
  for _, e in ipairs(vars) do
    if type(e[2]) == 'table' then im.PushStyleVar2(e[1], im.ImVec2(e[2][1], e[2][2]))
    else im.PushStyleVar1(e[1], e[2]) end
  end
end

function arc.popStyle()
  local colors, vars = styleLists()
  im.PopStyleVar(#vars)
  im.PopStyleColor(#colors)
end

function arc.window(title, openPtr, bodyFn, ...)
  if not openPtr[0] then return end
  local t = arc.theme
  arc.pushStyle()
  im.SetNextWindowSize(im.ImVec2(t.windowSize[1], t.windowSize[2]), im.Cond_FirstUseEver)
  -- Zero window padding so the sidebar/content children reach the edges; arc.sidebar insets
  -- their content by theme.padding itself.
  im.PushStyleVar2(im.StyleVar_WindowPadding, im.ImVec2(0, 0))
  local flags = bit.bor(im.WindowFlags_NoCollapse, im.WindowFlags_NoScrollbar,
    im.WindowFlags_NoScrollWithMouse)
  local visible = im.Begin(title, openPtr, flags)
  im.PopStyleVar(1)
  local ok, err = true, nil
  local depth = uN
  if visible then ok, err = pcall(bodyFn, ...) end
  unwind(depth)  -- content children on success, every scope the body left open on error
  im.End()
  arc.popStyle()
  if not ok then error(err, 0) end
end

function arc.sidebar(items, page)
  local t = arc.theme
  local found = false
  for _, it in ipairs(items) do if it.id == page then found = true break end end
  if not found then page = items[1] and items[1].id end

  im.PushStyleColor2(im.Col_ChildBg, v4(t.colors.header))
  opened(popColors, 1)
  -- Padding is applied by hand: ImGui gives a child zero padding when ChildBorderSize is 0.
  local sidebarVisible = im.BeginChild1('##arc_sidebar', im.ImVec2(t.sidebarWidth, 0), true)
  opened(endChild)
  if sidebarVisible then
    im.SetCursorPosY(t.padding)
    im.Indent(t.padding)
    local rowW = im.GetContentRegionAvail().x - t.padding
    local clicked = page
    for _, it in ipairs(items) do
      local selected = it.id == page
      im.PushID1(it.id)
      opened(popID)
      if selected then im.PushStyleColor2(im.Col_Text, v4(t.colors.accent)) opened(popColors, 1) end
      if im.Selectable1(it.label, selected, 0, im.ImVec2(rowW, t.rowHeight)) then clicked = it.id end
      if selected then im.PopStyleColor(1) closed() end
      im.PopID()
      closed()
    end
    page = clicked
  end
  im.EndChild()
  closed()
  im.PopStyleColor(1)
  closed()

  im.SameLine(0, 0)
  local contentVisible = im.BeginChild1('##arc_content', im.ImVec2(0, 0), true)
  opened(endChild)
  -- Inner child inset by the theme padding (left, top, right, bottom) holds the page content.
  local p = t.padding
  im.SetCursorPos(im.ImVec2(p, p))
  local avail = im.GetContentRegionAvail()
  local innerVisible = im.BeginChild1('##arc_content_inner', im.ImVec2(avail.x - p, avail.y - p), false)
  opened(endChild)
  -- Both children stay open for arc.window to close.
  return page, (contentVisible and innerVisible) and true or false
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

local function shown(label) return label:match('^(.-)##') or label end

-- Label on the left, control pinned to the right edge of the row. `ctrlW` nil fills the space
-- after the label. The control's ID is '##' .. label.
local function row(label, ctrlW, drawControl)
  local x0 = im.GetCursorPosX()
  local right = x0 + arc.availWidth()
  local text = shown(label)
  local labelEnd = x0 + im.CalcTextSize(text).x + 8
  ctrlW = ctrlW or math.max(1, right - labelEnd)
  im.AlignTextToFramePadding()
  im.TextUnformatted(text)
  im.SameLine(math.max(right - ctrlW, labelEnd), 0)
  return drawControl('##' .. label, ctrlW)
end

function arc.toggle(label, ptr)
  return row(label, im.GetFrameHeight(), function(id) return im.Checkbox(id, ptr) end) and true or false
end

-- Returns changed (value moved this frame) and released (edit finished this frame).
function arc.slider(label, ptr, min, max, fmt)
  local changed, released = false, false
  row(label, arc.theme.fieldWidth, function(id, w)
    im.SetNextItemWidth(w)
    changed = im.SliderFloat(id, ptr, min, max, fmt or '%.2f') and true or false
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

-- Button sized to its label. Use a '##id' suffix to keep the ID stable while the label changes.
function arc.button(label)
  return im.Button(label) and true or false
end

-- Puts the next widget on the current row (button rows, a text after a button).
function arc.sameLine()
  im.SameLine()
end

-- Unformatted text wrapped at the card's right padding; `muted` draws it in the muted color.
function arc.text(str, muted)
  if muted then im.PushStyleColor2(im.Col_Text, v4(arc.theme.colors.muted)) opened(popColors, 1) end
  im.PushTextWrapPos(im.GetCursorPosX() + arc.availWidth())
  opened(popTextWrap)
  im.TextUnformatted(str)
  im.PopTextWrapPos()
  closed()
  if muted then im.PopStyleColor(1) closed() end
end

-- Scrollable bordered list region. `width` nil fills the row up to the card's right padding.
function arc.list(id, width, height, bodyFn)
  local visible = im.BeginChild1(id, im.ImVec2(width or arc.availWidth(), height), true)
  opened(endChild)
  if visible then bodyFn() end
  im.EndChild()
  closed()
end

-- One row of an arc.list; returns true when clicked.
function arc.selectable(label, selected)
  return im.Selectable1(label, selected) and true or false
end

return arc
