-- Trainer menu layout. Controls only edit the state table; they are not wired to the game yet.
local arc = require('ge/extensions/ballmg/arc')

local menu = {}

function menu.defaults()
  return {
    open = false,
    page = 'vehicle',
    vehicle = { freezeDamage = false, infiniteFuel = false, enginePower = 1.0 },
    world = { timeOfDay = 12.0, gravity = -9.81, weather = 'Clear' },
    settings = { showOnStartup = false },
  }
end

local PAGES = {
  { id = 'vehicle', label = 'Vehicle' },
  { id = 'world', label = 'World' },
  { id = 'settings', label = 'Settings' },
}

local pages = {
  vehicle = function(s)
    arc.header('Vehicle')
    arc.card('Cheats', function()
      arc.toggle('Freeze damage', s.vehicle, 'freezeDamage')
      arc.toggle('Infinite fuel', s.vehicle, 'infiniteFuel')
    end)
    arc.card('Performance', function()
      arc.slider('Engine power', s.vehicle, 'enginePower', 0.5, 3.0)
    end)
  end,
  world = function(s)
    arc.header('World')
    arc.card('Environment', function()
      arc.slider('Time of day', s.world, 'timeOfDay', 0, 24, '%.1f')
      arc.slider('Gravity', s.world, 'gravity', -20, 0)
      arc.dropdown('Weather', s.world, 'weather', { 'Clear', 'Cloudy', 'Rain' })
    end)
  end,
  settings = function(s)
    arc.header('Settings')
    arc.card('General', function()
      arc.toggle('Show on startup', s.settings, 'showOnStartup')
      if arc.button('Reset to defaults') then
        for k, v in pairs(menu.defaults()) do
          if k ~= 'open' and k ~= 'page' then s[k] = v end
        end
      end
    end)
  end,
}

function menu.draw(state)
  arc.window('Trainer', state, function()
    pages[arc.sidebar(PAGES, state)](state)
  end)
end

return menu
