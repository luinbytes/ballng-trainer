-- Trainer menu extension: owns the menu state and draws it every frame while open.
local M = {}
M.dependencies = { 'ui_imgui' }

local menu = require('ge/extensions/ballmg/menu')
local state = menu.defaults()
M.state = state

function M.open() state.open = true end
function M.close() state.open = false end
function M.toggle() state.open = not state.open end

-- Same per-frame imgui pattern as core/metrics.lua. A draw error closes the menu so it logs once.
function M.onUpdate()
  if not state.open then return end
  local ok, err = pcall(menu.draw, state)
  if not ok then
    state.open = false
    log('E', 'ballmgTrainer', 'menu draw failed, closing menu: ' .. tostring(err))
  end
end

return M
