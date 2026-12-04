-- Recording mock of BeamNG's `ui_imgui` for running the menu and arc.lua under plain luajit.
--
--   local mock = require('tests.mock_imgui')   -- needs package.path to include './?.lua'
--   mock.install()          -- sets _G.ui_imgui (and _G.bit if missing)
--   mock.reset()            -- clears counts, calls, scripted results, scopes, and pressed keys
--   mock.counts             -- { [fnName] = n }; every call increments counts[fnName].
--                           -- PopStyleColor/PopStyleVar add their `count` argument (default 1), so
--                           -- counts.PushStyleColor2 == counts.PopStyleColor means balanced colors.
--   mock.calls              -- ordered list of { name = fnName, args = {...}, child = currentChildId }
--   mock.script(fnName, result)
--       Queue the return value for the NEXT call of fnName (FIFO, one value per call).
--       `result` is a plain value, or a function(...) -> value that receives the call's
--       arguments and may mutate imgui pointers (ptr[0] = ...) or raise an error. Unscripted calls
--       fall back to the defaults below (false for widgets, true for Begin/BeginChild1).
--   mock.scriptLabel(fnName, label, result)
--       Like mock.script, but only for the next call whose first argument equals `label`.
--   mock.flip(label, ptr)   -- ready-made script function: flips ptr[0], returns true (changed)
--   mock.setTo(v)           -- ready-made script function: sets ptr[0] = v, returns true
--   mock.region             -- {x, y} that GetContentRegionAvail returns (400 x 300 after reset); set it
--                           -- to draw at another width.
--   mock.press(keyName, modifiers)
--       Makes IsKeyPressed(ui_imgui[keyName]) return true until mock.reset(); `modifiers` is an
--       optional { KeyCtrl = true, KeyShift = true, KeyAlt = true } returned by GetIO().
--   mock.balanced()         -- true when every closer matched the most recently opened scope of its
--                           -- kind in proper nesting order and nothing is left open; otherwise
--                           -- false plus a reason (the first violation, or what is still open).
--                           -- Scopes: window, child, group, combo, tooltip, id, channels, text wrap as a
--                           -- nested stack; style color and style var track their owning child.
--                           -- Begin/BeginChild1 always open a scope; BeginCombo only when it
--                           -- returns true; BeginTooltip unless it returns false.
--
-- Any ui_imgui member that is not defined here raises an error, so a typo'd or nonexistent
-- API name fails the test instead of silently returning nil. Every name here was found in
-- lua/common/extensions/ui/imgui_luaintf.lua or imgui_custom_luaintf.lua.

local ffi = require('ffi')

local mock = { counts = {}, calls = {}, queue = {}, labelQueue = {}, region = { x = 400, y = 300 } }

local function vec2(x, y) return { x = x or 0, y = y or 0 } end
local function vec4(x, y, z, w) return { x = x, y = y, z = z, w = w } end

local pressed, io = {}, {}

-- Return values when nothing is scripted. Value or function(...).
local defaults = {
  Begin = true, BeginChild1 = true, BeginCombo = false, BeginTooltip = true, IsItemHovered = false,
  GetCursorScreenPos = function() return vec2(0, 0) end,
  GetItemRectMax = function() return vec2(100, 50) end,
  GetItemRectMin = function() return vec2(0, 0) end,
  GetMousePos = function() return vec2(0, 0) end,
  GetItemRectSize = function() return vec2(100, 50) end,
  GetMainViewport = function() return { Size = vec2(1920, 1080) } end,
  GetFontSize = 14,
  GetContentRegionAvail = function() return vec2(mock.region.x, mock.region.y) end,
  -- 7 px per character; with a wrap width, as many 14 px lines as the width needs.
  CalcTextSize = function(s, _, _, wrap)
    local w = #s * 7
    if wrap and wrap > 0 and w > wrap then return vec2(wrap, 14 * math.ceil(w / wrap)) end
    return vec2(w, 14)
  end,
  GetCursorPosX = 0, GetCursorPosY = 0, GetFrameHeight = 22, GetTextLineHeight = 14,
  GetWindowDrawList = function() return {} end,
  GetBackgroundDrawList1 = function() return {} end,
  GetColorU322 = 0xff000000,
  GetIO = function() return io end,
  IsKeyPressed = function(key) return pressed[key] == true end,
  ImVec2 = function(x, y) return vec2(x, y) end,
  ImVec4 = function(x, y, z, w) return vec4(x, y, z, w) end,
  BoolPtr = function(v) return { [0] = v } end,
  FloatPtr = function(v) return { [0] = v } end,
  ArrayChar = function(len, value)
    local buffer = ffi.new('char[?]', len)
    ffi.copy(buffer, value or '')
    return buffer
  end,
}

local functions = {
  'Begin', 'End', 'BeginChild1', 'EndChild', 'BeginGroup', 'EndGroup', 'BeginCombo', 'EndCombo',
  'BeginTooltip', 'EndTooltip', 'IsItemHovered', 'GetItemRectMin', 'GetMainViewport', 'GetFontSize',
  'PushStyleColor2', 'PopStyleColor', 'PushStyleVar1', 'PushStyleVar2', 'PopStyleVar',
  'PushID1', 'PopID', 'PushTextWrapPos', 'PopTextWrapPos',
  'SetNextWindowSize', 'SetNextWindowSizeConstraints', 'SetNextWindowScroll', 'SetNextItemWidth', 'SameLine', 'Spacing', 'Dummy',
  'Separator', 'Indent', 'Unindent', 'AlignTextToFramePadding', 'TextColored', 'TextUnformatted',
  'Button', 'InvisibleButton', 'Checkbox', 'SliderFloat', 'Selectable1', 'InputText', 'IsItemClicked',
  'IsItemDeactivatedAfterEdit', 'IsItemActive', 'IsItemFocused', 'IsMouseClicked', 'IsMouseHoveringRect', 'IsWindowHovered',
  'IsKeyPressed', 'GetIO',
  'GetCursorPosX', 'GetCursorPosY', 'SetCursorPos', 'SetCursorPosY', 'GetCursorScreenPos', 'GetItemRectMax',
  'SetCursorScreenPos', 'GetItemRectSize', 'SetCursorPosX', 'GetMousePos', 'SetNextWindowPos',
  'GetContentRegionAvail', 'CalcTextSize', 'GetFrameHeight', 'GetTextLineHeight',
  'GetWindowDrawList', 'GetBackgroundDrawList1', 'GetColorU322', 'ImDrawList_AddTriangleFilled',
  'ImDrawList_ChannelsSplit', 'ImDrawList_ChannelsSetCurrent', 'ImDrawList_ChannelsMerge',
  'ImDrawList_AddRectFilled', 'ImDrawList_AddRect', 'ImDrawList_AddLine', 'ImDrawList_AddCircle',
  'ImDrawList_AddCircleFilled', 'ImDrawList_AddBezierCubic', 'ImDrawList_AddText1',
  'ImVec2', 'ImVec4', 'BoolPtr', 'FloatPtr', 'ArrayChar',
}

-- Enum constants (any distinct number is fine).
local enums = {
  'Col_Text', 'Col_TextDisabled', 'Col_WindowBg', 'Col_ChildBg', 'Col_PopupBg', 'Col_Border',
  'Col_FrameBg', 'Col_FrameBgHovered', 'Col_FrameBgActive', 'Col_TitleBg', 'Col_TitleBgActive',
  'Col_TitleBgCollapsed', 'Col_Button', 'Col_ButtonHovered', 'Col_ButtonActive', 'Col_Header',
  'Col_HeaderHovered', 'Col_HeaderActive', 'Col_CheckMark', 'Col_SliderGrab',
  'Col_SliderGrabActive', 'Col_Separator', 'Col_ScrollbarBg', 'Col_ScrollbarGrab',
  'Col_ScrollbarGrabHovered', 'Col_ScrollbarGrabActive',
  'StyleVar_WindowRounding', 'StyleVar_ChildRounding', 'StyleVar_PopupRounding',
  'StyleVar_FrameRounding', 'StyleVar_GrabRounding', 'StyleVar_ScrollbarRounding',
  'StyleVar_WindowBorderSize', 'StyleVar_ChildBorderSize', 'StyleVar_FrameBorderSize',
  'StyleVar_WindowPadding', 'StyleVar_FramePadding', 'StyleVar_ItemSpacing', 'StyleVar_ScrollbarSize',
  'StyleVar_GrabMinSize',
  'Cond_FirstUseEver', 'MouseButton_Left',
}
for code = string.byte('A'), string.byte('Z') do enums[#enums + 1] = 'Key_' .. string.char(code) end
for digit = 0, 9 do
  enums[#enums + 1] = 'Key_' .. digit
  enums[#enums + 1] = 'Key_Keypad' .. digit
end
for number = 1, 12 do enums[#enums + 1] = 'Key_F' .. number end
for _, name in ipairs({ 'PageUp', 'PageDown', 'Home', 'End', 'Insert', 'Delete', 'UpArrow', 'DownArrow',
  'LeftArrow', 'RightArrow', 'Space', 'Tab', 'Backspace', 'Enter', 'Escape', 'Comma', 'Period', 'Slash',
  'GraveAccent', 'LeftBracket', 'RightBracket', 'KeypadAdd', 'KeypadSubtract', 'KeypadDivide',
  'KeypadDecimal', 'KeypadEnter' }) do
  enums[#enums + 1] = 'Key_' .. name
end

-- Scope tracking. Openers push a kind; closers must match the top of the stack.
local openers = { Begin = 'window', BeginChild1 = 'child', BeginGroup = 'group', BeginCombo = 'combo',
  BeginTooltip = 'tooltip', PushID1 = 'id', ImDrawList_ChannelsSplit = 'channels', PushTextWrapPos = 'wrap' }
local closers = { End = 'window', EndChild = 'child', EndGroup = 'group', EndCombo = 'combo',
  EndTooltip = 'tooltip', PopID = 'id', ImDrawList_ChannelsMerge = 'channels', PopTextWrapPos = 'wrap' }
local styleOf = { PushStyleColor2 = 'color', PushStyleVar1 = 'var', PushStyleVar2 = 'var',
  PopStyleColor = 'color', PopStyleVar = 'var' }

local function violate(msg) if not mock.violation then mock.violation = msg end end

local function activeChild()
  for i = #mock.stack, 1, -1 do
    local scope = mock.stack[i]
    if scope.kind == 'child' then return scope end
    if scope.kind == 'window' then break end
  end
end

local function track(name, args, result)
  local kind = openers[name]
  if kind then
    if (name ~= 'BeginCombo' or result) and (name ~= 'BeginTooltip' or result ~= false) then mock.stack[#mock.stack + 1] = { kind = kind, arg = args[1] } end
    return
  end
  kind = closers[name]
  if kind then
    local top = mock.stack[#mock.stack]
    if not top or top.kind ~= kind then
      violate(name .. ' while ' .. (top and ('innermost open scope is ' .. top.kind) or 'no scope is open'))
    elseif kind == 'channels' and top.arg ~= args[1] then
      violate(name .. ' on a different draw list')
    else
      if kind == 'child' then
        for style, stack in pairs(mock.style) do
          if stack[#stack] == top then violate(name .. ' with a style ' .. style .. ' still pushed in the child') end
        end
      end
      mock.stack[#mock.stack] = nil
    end
    return
  end
  kind = styleOf[name]
  if kind then
    local stack = mock.style[kind]
    if name:sub(1, 4) == 'Push' then stack[#stack + 1] = activeChild() or false
    else
      local n = args[1] or 1
      if n > #stack then violate(name .. '(' .. n .. ') with only ' .. #stack .. ' pushed') end
      for i = #stack, math.max(1, #stack - n + 1), -1 do stack[i] = nil end
    end
  end
end

local api = {}

local function make(name)
  return function(...)
    local args = { ... }
    mock.counts[name] = (mock.counts[name] or 0) + 1
    if name == 'PopStyleColor' or name == 'PopStyleVar' then
      -- Count popped items, not calls: PopStyleColor(n) pops n.
      mock.counts[name] = mock.counts[name] - 1 + (args[1] or 1)
    end
    local child = activeChild()
    mock.calls[#mock.calls + 1] = { name = name, args = args, child = child and child.arg }
    local r
    local byLabel = mock.labelQueue[name] and mock.labelQueue[name][args[1]]
    local q = mock.queue[name]
    if byLabel and #byLabel > 0 then r = table.remove(byLabel, 1)
    elseif q and #q > 0 then r = table.remove(q, 1)
    else r = defaults[name] end
    -- Begin requires End even if the script raises while returning from Begin.
    if name == 'Begin' then track(name, args) end
    if type(r) == 'function' then r = r(...) end
    if r == nil and defaults[name] == nil then r = false end
    if name ~= 'Begin' then track(name, args, r) end
    return r
  end
end

for _, n in ipairs(functions) do api[n] = make(n) end
for i, n in ipairs(enums) do api[n] = 1000 + i end
api.WindowFlags_NoCollapse = 2 ^ 5
api.WindowFlags_NoScrollbar = 2 ^ 3
api.WindowFlags_NoScrollWithMouse = 2 ^ 4
api.WindowFlags_NoFocusOnAppearing = 2 ^ 12
api.HoveredFlags_NoNavOverride = 2 ^ 11

function mock.reset()
  mock.counts, mock.calls, mock.queue, mock.labelQueue = {}, {}, {}, {}
  mock.stack, mock.violation, mock.style = {}, nil, { color = {}, var = {} }
  mock.region = { x = 400, y = 300 }
  pressed, io = {}, {}
end

function mock.script(name, result)
  assert(rawget(api, name), 'mock.script: unknown function ' .. tostring(name))
  mock.queue[name] = mock.queue[name] or {}
  table.insert(mock.queue[name], result)
end

function mock.scriptLabel(name, label, result)
  assert(rawget(api, name), 'mock.scriptLabel: unknown function ' .. tostring(name))
  mock.labelQueue[name] = mock.labelQueue[name] or {}
  mock.labelQueue[name][label] = mock.labelQueue[name][label] or {}
  table.insert(mock.labelQueue[name][label], result)
end

function mock.press(keyName, modifiers)
  local key = api[keyName]
  assert(key, 'mock.press: unknown key ' .. tostring(keyName))
  pressed[key] = true
  io = modifiers or {}
end

function mock.flip(_, ptr) ptr[0] = not ptr[0] return true end

function mock.setTo(v) return function(_, ptr) ptr[0] = v return true end end

function mock.balanced()
  if mock.violation then return false, mock.violation end
  if #mock.stack > 0 then return false, 'still open: ' .. mock.stack[#mock.stack].kind end
  if #mock.style.color ~= 0 then return false, #mock.style.color .. ' style colors still pushed' end
  if #mock.style.var ~= 0 then return false, #mock.style.var .. ' style vars still pushed' end
  return true
end

function mock.install()
  mock.reset()
  _G.bit = _G.bit or require('bit')
  _G.ui_imgui = setmetatable({}, {
    __index = function(_, k)
      local v = api[k]
      if v == nil then error('ui_imgui.' .. tostring(k) .. ' is not defined in the mock', 2) end
      return v
    end,
  })
end

return mock
