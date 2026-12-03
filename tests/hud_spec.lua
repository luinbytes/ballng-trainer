-- Run from the repo root: luajit tests/hud_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local game = require('tests.game_stub')

local failures = 0
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function case(name, fn)
  mock.install()
  game.install()
  _G.gameplay_traffic = nil
  for _, m in ipairs({ 'hud', 'autopilot', 'earth' }) do package.loaded['ge/extensions/beamnglfun/' .. m] = nil end
  local ok, err = pcall(fn, require('ge/extensions/beamnglfun/hud'))
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end

local function calls(name)
  local list = {}
  for _, c in ipairs(mock.calls) do if c.name == name then list[#list + 1] = c end end
  return list
end

local function texts()
  local list = {}
  for _, c in ipairs(calls('ImDrawList_AddText1')) do list[#list + 1] = c.args[4] end
  return table.concat(list, '|')
end

-- A road from n1 to n2 posted at 80 km/h.
local function installRoad(limit)
  _G.map.getMap = function()
    return { nodes = {
      n1 = { pos = vec3(0, 0, 0), links = { n2 = { speedLimit = limit } } },
      n2 = { pos = vec3(500, 0, 0), links = { n1 = { speedLimit = limit } } },
    } }
  end
end

case('nothing is drawn while both overlays are off', function(hud)
  hud.draw({ isOffscreen = false, isSpeedLimit = false, range = 500 }, 1 / 60)
  eq(#mock.calls, 0, 'imgui calls')
end)

case('arrows point at vehicles outside the view, police in red, and skip visible ones', function(hud)
  game.player.pos = vec3(450, 0, 0)
  local ahead = game.addVehicle(2)       -- in front of the camera at (450, 10, 0) looking along +y
  ahead.pos = vec3(450, 100, 0)
  local behind = game.addVehicle(3)
  behind.pos = vec3(450, -200, 0)
  local side = game.addVehicle(4)
  side.pos = vec3(900, 20, 0)
  side.partConfig = 'vehicles/fullsize/police.pc'
  local far = game.addVehicle(5)
  far.pos = vec3(450, -5000, 0)
  hud.draw({ isOffscreen = true, isSpeedLimit = false, range = 500, targetId = 3 }, 1 / 60)
  eq(#calls('ImDrawList_AddTriangleFilled'), 2, 'one arrow each for the car behind and the police car to the side')
  local labels = texts()
  assert(labels:find('200 m', 1, true), labels)
  assert(labels:find('POLICE 450 m', 1, true), labels)
  local side1 = calls('ImDrawList_AddTriangleFilled')[2].args[2]
  eq(side1.x > 1920 / 2, true, 'the police arrow sits on the right half')
  local behindTip = calls('ImDrawList_AddTriangleFilled')[1].args[2]
  eq(behindTip.y > 1080 / 2, true, 'a car behind points to the bottom edge')
end)

case('the speed limit sign shows the posted limit rounded to 10 km/h and turns red when over', function(hud)
  installRoad(80 / 3.6)
  for i = 1, 8 do mock.script('GetColorU322', i) end -- a distinct packed value per theme color
  hud.draw({ isOffscreen = false, isSpeedLimit = true, range = 500 }, 1 / 60)
  eq(texts(), '80', 'sign text')
  eq(#calls('ImDrawList_AddCircleFilled'), 2, 'ring and face')
  local normal = calls('ImDrawList_AddText1')[1].args[3]
  mock.reset()
  game.player.vel = vec3(30, 0, 0)       -- 108 km/h
  hud.draw({ isOffscreen = false, isSpeedLimit = true, range = 500 }, 1 / 60)
  local over = calls('ImDrawList_AddText1')[1].args[3]
  eq(over ~= nil, true, 'drawn')
  eq(normal == over, false, 'over the limit changes the number color')
  mock.reset()
  _G.map.findClosestRoad = function() return nil end
  hud.draw({ isOffscreen = false, isSpeedLimit = true, range = 500 }, 0.1)
  eq(#calls('ImDrawList_AddCircleFilled'), 2, 'keeps the last limit until the next lookup')
  mock.reset()
  hud.draw({ isOffscreen = false, isSpeedLimit = true, range = 500 }, 0.3)
  eq(#calls('ImDrawList_AddCircleFilled'), 0, 'off the road there is no sign')
end)

if failures > 0 then os.exit(1) end
