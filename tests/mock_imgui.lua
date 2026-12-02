-- Recording mock of BeamNG's `ui_imgui` for running the menu under plain luajit.
--
--   local mock = require('tests.mock_imgui')   -- needs package.path to include './?.lua'
--   mock.install()          -- sets _G.ui_imgui
--   mock.reset()            -- clears counts, calls, scripted results, and pressed keys
--   mock.counts             -- { [fnName] = n }; every call increments counts[fnName]
--   mock.calls              -- ordered list of { name = fnName, args = {...} }
--   mock.script(fnName, result)
--       Queue the return value for the NEXT call of fnName (FIFO, one value per call).
--       `result` is a plain value, or a function(...) -> value that receives the call's
--       arguments and may mutate imgui pointers (ptr[0] = ...). Unscripted calls fall back to
--       the defaults below (false for widgets, true for Begin/BeginChild1/BeginTabBar).
--   mock.scriptLabel(fnName, label, result)
--       Like mock.script, but only for the next call whose first argument equals `label`.
--   mock.flip(label, ptr)   -- ready-made script function: flips ptr[0], returns true (changed)
--   mock.setTo(v)           -- ready-made script function: sets ptr[0] = v, returns true
--   mock.press(keyName, modifiers)
--       Makes IsKeyPressed(ui_imgui[keyName]) return true until mock.reset(); `modifiers` is an
--       optional { KeyCtrl = true, KeyShift = true, KeyAlt = true } returned by GetIO().
--   mock.balanced()         -- true when every End* matched the most recently opened scope of its
--                           -- kind and nothing is left open; otherwise false plus a reason.
--                           -- Begin, BeginChild1, and BeginTabBar always open a scope;
--                           -- BeginTabItem only when it returns true.
--
-- Any ui_imgui member that is not defined here raises an error, so a typo'd or nonexistent
-- API name in the menu fails the test instead of silently returning nil.

local ffi = require('ffi')

local mock = { counts = {}, calls = {}, queue = {}, labelQueue = {} }

local function vec2(x, y) return { x = x or 0, y = y or 0 } end

local pressed, io = {}, {}

-- Return values when nothing is scripted. Value or function(...).
local defaults = {
  Begin = true, BeginChild1 = true, BeginTabBar = true, BeginTabItem = false,
  GetContentRegionAvail = function() return vec2(400, 300) end,
  GetIO = function() return io end,
  IsKeyPressed = function(key) return pressed[key] == true end,
  ImVec2 = function(x, y) return vec2(x, y) end,
  BoolPtr = function(v) return { [0] = v } end,
  FloatPtr = function(v) return { [0] = v } end,
  ArrayChar = function(len, value)
    local buffer = ffi.new('char[?]', len)
    ffi.copy(buffer, value or '')
    return buffer
  end,
}

-- Functions that exist in the mock (all verified in lua/common/extensions/ui/imgui_luaintf.lua).
local functions = {
  'Begin', 'End', 'BeginChild1', 'EndChild', 'BeginTabBar', 'EndTabBar', 'BeginTabItem', 'EndTabItem',
  'SetNextWindowSize', 'SameLine', 'Separator', 'TextUnformatted',
  'Button', 'Checkbox', 'SliderFloat', 'Selectable1', 'InputText',
  'IsItemDeactivatedAfterEdit', 'IsKeyPressed', 'GetIO', 'GetContentRegionAvail',
  'ImVec2', 'BoolPtr', 'FloatPtr', 'ArrayChar',
}

-- Enum constants the menu may read (any distinct number is fine).
local enums = { 'Cond_FirstUseEver' }
for code = string.byte('A'), string.byte('Z') do enums[#enums + 1] = 'Key_' .. string.char(code) end
for digit = 0, 9 do
  enums[#enums + 1] = 'Key_' .. digit
  enums[#enums + 1] = 'Key_Keypad' .. digit
end
for number = 1, 12 do enums[#enums + 1] = 'Key_F' .. number end
for _, name in ipairs({ 'PageUp', 'PageDown', 'Home', 'End', 'Insert', 'Delete', 'UpArrow', 'DownArrow',
  'LeftArrow', 'RightArrow', 'Space', 'Tab', 'Backspace', 'Enter', 'Escape', 'Comma', 'Period', 'Slash',
  'GraveAccent', 'LeftBracket', 'RightBracket', 'KeypadAdd', 'KeypadSubtract', 'KeypadDivide',
  'KeypadDecimal' }) do
  enums[#enums + 1] = 'Key_' .. name
end

-- Scope tracking. Openers push a kind; closers must match the top of the stack.
local openers = { Begin = 'window', BeginChild1 = 'child', BeginTabBar = 'tabbar', BeginTabItem = 'tabitem' }
local closers = { End = 'window', EndChild = 'child', EndTabBar = 'tabbar', EndTabItem = 'tabitem' }

local function violate(msg) if not mock.violation then mock.violation = msg end end

local function track(name, result)
  local kind = openers[name]
  if kind then
    if name ~= 'BeginTabItem' or result then mock.stack[#mock.stack + 1] = kind end
    return
  end
  kind = closers[name]
  if kind then
    local top = mock.stack[#mock.stack]
    if top == kind then mock.stack[#mock.stack] = nil
    else violate(name .. ' while ' .. (top and ('innermost open scope is ' .. top) or 'no scope is open')) end
  end
end

local api = {}

local function make(name)
  return function(...)
    local args = { ... }
    mock.counts[name] = (mock.counts[name] or 0) + 1
    mock.calls[#mock.calls + 1] = { name = name, args = args }
    local r
    local byLabel = mock.labelQueue[name] and mock.labelQueue[name][args[1]]
    local q = mock.queue[name]
    if byLabel and #byLabel > 0 then r = table.remove(byLabel, 1)
    elseif q and #q > 0 then r = table.remove(q, 1)
    else r = defaults[name] end
    if type(r) == 'function' then r = r(...) end
    if r == nil and defaults[name] == nil then r = false end
    track(name, r)
    return r
  end
end

for _, n in ipairs(functions) do api[n] = make(n) end
for i, n in ipairs(enums) do api[n] = 1000 + i end

function mock.reset()
  mock.counts, mock.calls, mock.queue, mock.labelQueue = {}, {}, {}, {}
  mock.stack, mock.violation = {}, nil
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
  if #mock.stack > 0 then return false, 'still open: ' .. table.concat(mock.stack, ', ') end
  return true
end

function mock.install()
  mock.reset()
  _G.ui_imgui = setmetatable({}, {
    __index = function(_, k)
      local v = api[k]
      if v == nil then error('ui_imgui.' .. tostring(k) .. ' is not defined in the mock', 2) end
      return v
    end,
  })
end

return mock
