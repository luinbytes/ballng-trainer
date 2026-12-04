-- The Fun page of beamnglfun_menu: weather, day cycle, instant slow motion and pause, traffic, and
-- car teardown and paint. Required as ge/extensions/beamnglfun/fun. Not an extension. Kept out of
-- menu.lua because LuaJIT allows 200 locals per function, including the main chunk. Game globals are
-- read at call time.

local arc = require("ge/extensions/beamnglfun/arc")

local im = ui_imgui
local fun = {}

local RAIN_MAX = 10000             -- drops; the level's Precipitation object takes any count (core/environment.lua setPrecipitation)
local RAIN_PRESETS = {0, 1500, 8000}
local DAY_MINUTES_MIN, DAY_MINUTES_MAX = 1, 60
local SECONDS_PER_MINUTE = 60
local REAL_DAY_SECONDS = 86400
local SLOW_MOTION_SPEED = 0.1
local TRAFFIC_MAX = 30
local AUTO_TRAFFIC_AMOUNT = -1     -- gameplay_traffic.setupTraffic picks an amount the machine can run

-- Button rows, each a constant table so arc.buttons gets the same labels every frame.
fun.ROWS = {
  weather = {"Clear", "Rain", "Storm"},
  dayCycle = {"Real-time day"},
  timeEffects = {"Slow motion", "Real time", "Pause or resume"},
  traffic = {"Spawn traffic", "Remove traffic"},
  teardown = {"Break panels", "Break hinges", "Flat tires"},
  carLook = {"Open latches", "Random paint"},
}
fun.LABELS = {rain = "Rain (drops)", dayLength = "Day length (min)", isDayRunning = "Time passes", traffic = "Visible traffic"}

local rainValue = im.FloatPtr(0)
local dayMinutesValue = im.FloatPtr(DAY_MINUTES_MAX)
local isDayRunning = im.BoolPtr(false)
local trafficValue = im.FloatPtr(0)
local status = ""

local function setRain(drops)
  rainValue[0] = drops
  core_environment.setPrecipitation(drops)
end

local function setDayLength(seconds)
  dayMinutesValue[0] = math.max(DAY_MINUTES_MIN, math.min(DAY_MINUTES_MAX, seconds / SECONDS_PER_MINUTE))
  core_environment.setTimeOfDay({dayLength = seconds})
end

-- Makes every paint slot a random factory paint of the model, as the game's own randomizer does
-- (core/funstuff.lua randomizeColors, which it does not export). Returns a status line.
local function randomPaint(veh)
  local modelInfo = core_vehicles.getModel(veh.JBeam)
  local paints = {}
  for _, paint in pairs(modelInfo and modelInfo.model.paints or {}) do paints[#paints + 1] = paint end
  if #paints == 0 then return "This model has no factory paints." end
  local paintData, colors = {}, {}
  for slot = 1, 3 do
    local paint = paints[math.random(#paints)]
    local base = paint.baseColor
    paintData[slot] = createVehiclePaint({x = base[1], y = base[2], z = base[3], w = base[4]},
      {paint.metallic, paint.roughness, paint.clearcoat, paint.clearcoatRoughness})
    colors[slot] = ColorF(base[1], base[2], base[3], base[4]):asLinear4F()
  end
  veh.color, veh.colorPalette0, veh.colorPalette1 = colors[1], colors[2], colors[3]
  veh:setMetallicPaintData(paintData)
  return "Painted."
end

-- Reads the current weather, day cycle, and traffic into the controls. Called when the menu opens.
function fun.load()
  rainValue[0] = core_environment.getPrecipitation() or 0
  local timeOfDay = core_environment.getTimeOfDay() or {}
  isDayRunning[0] = timeOfDay.play == true
  dayMinutesValue[0] = math.max(DAY_MINUTES_MIN, math.min(DAY_MINUTES_MAX, (timeOfDay.dayLength or REAL_DAY_SECONDS) / SECONDS_PER_MINUTE))
  local trafficVars = gameplay_traffic and gameplay_traffic.getTrafficVars() or {}
  trafficValue[0] = math.min(TRAFFIC_MAX, trafficVars.activeAmount or 0)
end

-- drawSlider: the menu's slider helper, (label, ptr, min, max, format, onRelease).
-- onSimSpeed: called with the new sim speed so the World page slider follows.
function fun.draw(drawSlider, onSimSpeed)
  arc.columns(function()
    arc.card("Weather", function()
      drawSlider(fun.LABELS.rain, rainValue, 0, RAIN_MAX, "%.0f", setRain)
      local preset = arc.buttons(fun.ROWS.weather)
      if preset then setRain(RAIN_PRESETS[preset]) end
    end)

    arc.card("Day cycle", function()
      if arc.toggle(fun.LABELS.isDayRunning, isDayRunning) then core_environment.setTimeOfDay({play = isDayRunning[0]}) end
      drawSlider(fun.LABELS.dayLength, dayMinutesValue, DAY_MINUTES_MIN, DAY_MINUTES_MAX, "%.0f",
        function(minutes) setDayLength(minutes * SECONDS_PER_MINUTE) end)
      if arc.buttons(fun.ROWS.dayCycle) then setDayLength(REAL_DAY_SECONDS) end
    end)

    arc.card("Time", function()
      local effect = arc.buttons(fun.ROWS.timeEffects)
      -- setInstant skips the ramp that simTimeAuthority.set uses, so slow motion starts on the frame it is pressed.
      if effect == 1 then
        simTimeAuthority.setInstant(SLOW_MOTION_SPEED)
        onSimSpeed(SLOW_MOTION_SPEED)
      elseif effect == 2 then
        simTimeAuthority.setInstant(1)
        onSimSpeed(1)
      elseif effect == 3 then
        simTimeAuthority.togglePause()
      end
    end)
  end, function()
    arc.card("Traffic", function()
      if not gameplay_traffic then
        arc.text("Traffic is not available on this level.", true)
        return
      end
      arc.field("Traffic cars", tostring(gameplay_traffic.getTrafficAmount()))
      drawSlider(fun.LABELS.traffic, trafficValue, 0, TRAFFIC_MAX, "%.0f",
        function(amount) gameplay_traffic.setActiveAmount(math.floor(amount + 0.5)) end)
      local action = arc.buttons(fun.ROWS.traffic)
      if action == 1 then gameplay_traffic.setupTraffic(AUTO_TRAFFIC_AMOUNT)
      elseif action == 2 then gameplay_traffic.deleteVehicles() end
    end)

    arc.card("Car chaos", function()
      local veh = getPlayerVehicle(0)
      local teardown = arc.buttons(fun.ROWS.teardown)
      local look = arc.buttons(fun.ROWS.carLook)
      if status ~= "" then arc.text(status, true) end
      if not veh or not (teardown or look) then return end
      if teardown == 1 then core_funstuff.breakAllBreakgroups()
      elseif teardown == 2 then core_funstuff.breakHinges()
      elseif teardown == 3 then core_funstuff.deflateTires() end
      if look == 1 then core_funstuff.openLatches()
      elseif look == 2 then status = randomPaint(veh) end
    end)
  end)
end

return fun
