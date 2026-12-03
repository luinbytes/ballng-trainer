-- Run from the repo root: luajit tests/grab_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local mock = require('tests.mock_imgui')
local game = require('tests.game_stub')

local GRAB_MODULE = 'ge/extensions/beamnglfun/grab'

local failures = 0
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function case(name, fn)
  mock.install()
  game.install()
  package.loaded[GRAB_MODULE] = nil
  local ok, err = pcall(fn, require(GRAB_MODULE))
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end

-- The stub camera sits at (450, 10, 0) and looks along +y.
local function velocityCalls()
  local calls = {}
  for _, entry in ipairs(game.log) do if entry.name == 'applyClusterVelocityScaleAdd' then calls[#calls + 1] = entry.args end end
  return calls
end

case('grab picks the vehicle closest to the aim at any distance, never the player', function(grab)
  game.player.pos = vec3(450, 12, 0)
  local far = game.addVehicle(2)
  far.pos = vec3(450, 5000, 50)
  local offAim = game.addVehicle(3)
  offAim.pos = vec3(500, 40, 0)
  eq(grab.setHeld(true), 2, 'far vehicle on the aim')
  eq(grab.heldId(), 2, 'held')
  grab.setHeld(false)
  eq(grab.heldId(), nil, 'released')
  far.pos = vec3(-3000, 10, 0)
  eq(grab.setHeld(true), nil, 'nothing within the pick angle')
end)

case('a held vehicle is pulled toward the hold point and paused physics leaves it alone', function(grab)
  local target = game.addVehicle(2)
  target.pos = vec3(450, 300, 0)
  grab.setHeld(true)
  grab.update(0)
  eq(#velocityCalls(), 0, 'paused')
  grab.update(1 / 60)
  local args = velocityCalls()[1]
  eq(args[1], 2, 'vehicle id')
  assert(args[3] < 1 and args[3] > 0, 'blends the current velocity: ' .. args[3])
  assert(args[5] < 0, 'pulls toward the camera along -y: ' .. args[5])
  target.pos = vec3(450, 24, 0)
  for _ = 1, 600 do grab.update(1 / 60) end
  local last = velocityCalls()[#velocityCalls()]
  eq(math.abs(last[5]) < 1e-6, true, 'settles at the 14 m hold point')
  game.vehicles[2] = nil
  grab.update(1 / 60)
  eq(grab.heldId(), nil, 'a removed vehicle is let go')
end)

case('throw launches the held or aimed vehicle along the aim', function(grab)
  local target = game.addVehicle(2)
  target.pos = vec3(450, 80, 0)
  eq(grab.throw(), 2, 'aimed vehicle')
  local args = velocityCalls()[1]
  eq(args[3], 0, 'replaces the velocity')
  eq(args[5], 60, 'along +y')
  grab.setHeld(true)
  eq(grab.throw(), 2, 'held vehicle')
  eq(grab.heldId(), nil, 'let go after the throw')
end)

if failures > 0 then os.exit(1) end
