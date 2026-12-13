-- Run from the repo root: luajit tests/car_spec.lua
-- Exercises the vehicle-side extension against a fake vehicle Lua environment.

require('table.clear')

local CAR_PATH = './mod/lua/vehicle/extensions/beamnglfun/car.lua'

local failures = 0
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function near(a, b, msg) if math.abs(a - b) > 1e-6 then error((msg or 'near') .. ': expected ' .. b .. ', got ' .. a, 2) end end

-- Subset of the game's LuaVec3 (lua/common/mathlib.lua) that car.lua uses.
local V = {}
V.__index = V
local function vec3(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V) end
V.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return vec3(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, k) return vec3(a.x * k, a.y * k, a.z * k) end
V.__div = function(a, k) return vec3(a.x / k, a.y / k, a.z / k) end
function V:length() return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z) end
function V:normalized() local l = self:length() + 1e-30 return vec3(self.x / l, self.y / l, self.z / l) end
function V:dot(a) return self.x * a.x + self.y * a.y + self.z * a.z end
function V:distance(a) return (self - a):length() end
function V:cross(a) return vec3(self.y * a.z - self.z * a.y, self.z * a.x - self.x * a.z, self.x * a.y - self.y * a.x) end
function V:z0() return vec3(self.x, self.y, 0) end
function V:set(x, y, z) if y == nil then self.x, self.y, self.z = x.x, x.y, x.z else self.x, self.y, self.z = x, y, z end end
function V:setScaled(k) self.x, self.y, self.z = self.x * k, self.y * k, self.z * k end

local world

local function install()
  package.loaded.graphpath = nil
  world = {
    strength = {}, deform = {}, friction = {}, ghost = nil, accel = nil,
    fwd = vec3(0, 1, 0), up = vec3(0, 0, 1), velocity = vec3(0, 0, 0),
  }
  _G.vec3 = vec3
  _G.v = { data = {
    beams = { [0] = { cid = 0, beamStrength = 1000, beamDeform = 50 }, [1] = { cid = 1, beamStrength = 2000, beamDeform = 80 } },
    nodes = { [10] = { frictionCoef = 1.2, slidingFrictionCoef = 0.9 }, [11] = {} },
  } }
  _G.obj = {
    setBeamStrength = function(_, cid, value) world.strength[cid] = value end,
    setBeamDeform = function(_, cid, value) world.deform[cid] = value end,
    setNodeFrictionSlidingCoefs = function(_, cid, f, s) world.friction[cid] = { f, s } end,
    setGhostEnabled = function(_, enabled) world.ghost = enabled end,
    getDirectionVector = function() return vec3(world.fwd.x, world.fwd.y, world.fwd.z) end,
    getDirectionVectorUp = function() return vec3(world.up.x, world.up.y, world.up.z) end,
    getVelocity = function() return vec3(world.velocity.x, world.velocity.y, world.velocity.z) end,
    getGravity = function() return -9.81 end,
    getId = function() return 7 end,
    queueGameEngineLua = function(_, cmd) world.geCommands[#world.geCommands + 1] = cmd end,
  }
  world.geCommands = {}
  _G.FILTER_KBD = 1
  world.inputEvents = {}
  _G.input = { lastInputs = {}, event = function(name, value, filter, _, _, _, source)
    world.inputEvents[#world.inputEvents + 1] = { name = name, value = value, filter = filter, source = source }
  end }
  _G.ai = { mode = 'random', setMode = function(mode) world.aiMode = mode end }
  world.deflated = 0
  _G.beamstate = { deflateTire = function() world.deflated = world.deflated + 1 end }
  world.extinguished = 0
  _G.fire = { hotNodes = {}, extinguishVehicle = function() world.extinguished = world.extinguished + 1 end }
  world.engines = { { outputTorqueState = 1 }, { outputTorqueState = 0 } }
  world.lockUps = 0
  world.engines[1].lockUp = function() world.lockUps = world.lockUps + 1 end
  _G.powertrain = {
    getDevicesByCategory = function() return world.engines end,
    getDevices = function() return { engine = world.engines[1] } end,
  }
  _G.wheels = { wheelRotators = { [0] = { nodes = { 10 }, treadNodes = { 11 } } }, wheelCount = 2,
    wheels = { [0] = { contactMaterialID1 = 5, contactMaterialID2 = 5 }, [1] = { contactMaterialID1 = 5, contactMaterialID2 = 5 } } }
  _G.electrics = { values = {} }
  _G.thrusters = { applyAccel = function(linear, dt, node, angular)
    world.accel = { linear = vec3(linear.x, linear.y, linear.z), angular = vec3(angular.x, angular.y, angular.z), dt = dt }
  end }
  world.storages = { fuel = { energyCapacity = 100, storedEnergy = 20 }, air = { storedEnergy = 5 } }
  _G.energyStorage = { getStorages = function() return world.storages end }
  return dofile(CAR_PATH)
end

local STOCK = { invincible = false, power = 1, grip = 1, ghost = false, infiniteFuel = false, fly = false, flySpeed = 30, tricks = false }
local function with(changes)
  local s = {}
  for k, val in pairs(STOCK) do s[k] = val end
  for k, val in pairs(changes) do s[k] = val end
  return s
end

local function case(name, fn)
  local car = install()
  local ok, err = pcall(fn, car)
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end

case('invincibility makes beams unbreakable and restores the jbeam values', function(car)
  car.setState(with({ invincible = true }))
  eq(world.strength[0], math.huge, 'strength on')
  eq(world.deform[1], math.huge, 'deform on')
  car.setState(with({}))
  eq(world.strength[0], 1000, 'strength restored')
  eq(world.deform[1], 80, 'deform restored')
end)

case('power scaling skips engines that are broken', function(car)
  car.setState(with({ power = 3 }))
  eq(world.engines[1].outputTorqueState, 3, 'running engine')
  eq(world.engines[2].outputTorqueState, 0, 'broken engine')
end)

case('grip scales wheel node friction from jbeam values with defaults of 1', function(car)
  car.setState(with({ grip = 2 }))
  near(world.friction[10][1], 2.4, 'friction')
  near(world.friction[10][2], 1.8, 'sliding friction')
  near(world.friction[11][1], 2, 'default friction')
end)

case('modifiers are re-applied on the first frame after a physics reset', function(car)
  car.setState(with({ power = 2, ghost = true }))
  world.engines[1].outputTorqueState = 1
  world.ghost = false
  car.onReset()
  car.updateGFX(1 / 60)
  eq(world.engines[1].outputTorqueState, 2, 'power after reset')
  eq(world.ghost, true, 'ghost after reset')
end)

case('infinite fuel refills storages that report a capacity', function(car)
  car.setState(with({ infiniteFuel = true }))
  car.updateGFX(1 / 60)
  eq(world.storages.fuel.storedEnergy, 100, 'fuel')
  eq(world.storages.air.storedEnergy, 5, 'storage without capacity untouched')
end)

case('flight hovers a level car by cancelling gravity', function(car)
  car.setState(with({ fly = true }))
  car.updateGFX(1 / 60)
  car.updateGFX(1 / 60)
  near(world.accel.linear.z, 9.81, 'vertical accel')
  near(world.accel.angular:length(), 0, 'angular accel')
end)

case('steering right yaws clockwise and fly up climbs', function(car)
  car.setState(with({ fly = true }))
  electrics.values.steering_input = 1
  car.setLift(1, 1)
  car.updateGFX(1 / 60)
  car.updateGFX(1 / 60)
  if world.accel.angular.z >= 0 then error('expected clockwise (negative z) yaw accel, got ' .. world.accel.angular.z) end
  if world.accel.linear.z <= 9.81 then error('expected climb accel above gravity, got ' .. world.accel.linear.z) end
end)

case('flight levels a rolled car back toward upright', function(car)
  car.setState(with({ fly = true }))
  world.up = vec3(math.sin(0.3), 0, math.cos(0.3)) -- rolled right around the forward (y) axis
  car.updateGFX(1 / 60)
  car.updateGFX(1 / 60)
  -- Rolling back means rotating around -y here, so the y component of angular accel is negative.
  if world.accel.angular.y >= 0 then error('expected leveling torque around -y, got ' .. world.accel.angular.y) end
end)

case('invincibility blocks engine lock-up, tire deflation, punctures, and fire, and restores them', function(car)
  car.setState(with({ invincible = true }))
  world.engines[1]:lockUp()
  beamstate.deflateTire(0)
  eq(world.lockUps, 0, 'lock-ups while invincible')
  eq(world.deflated, 0, 'deflations while invincible')
  wheels.wheels[0].isPunctured = true
  fire.hotNodes[3] = { intensity = 0.5 }
  car.updateGFX(1 / 60)
  eq(wheels.wheels[0].isPunctured, false, 'puncture cleared')
  eq(world.extinguished, 1, 'fire put out')
  car.setState(with({}))
  world.engines[1]:lockUp()
  beamstate.deflateTire(0)
  eq(world.lockUps, 1, 'lock-up restored')
  eq(world.deflated, 1, 'deflation restored')
end)

case('only the brake during autopilot disables the AI, and the held inputs are re-sent', function(car)
  input.lastInputs['local'] = { throttle = 0, brake = 0, steering = 0 }
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  eq(world.aiMode, nil, 'AI untouched without input')
  input.lastInputs['local'].throttle = 1
  input.lastInputs['local'].steering = -1
  car.updateGFX(1 / 60)
  eq(world.aiMode, nil, 'throttle and steering do not take over')
  input.lastInputs['local'].brake = 1
  car.updateGFX(1 / 60)
  eq(world.aiMode, 'disabled', 'AI mode')
  local resent
  for _, e in ipairs(world.inputEvents) do if e.name == 'throttle' then resent = e end end
  eq(resent and resent.value, 1, 'held throttle re-sent')
  eq(resent.source, 'local', 'event source')
  assert(world.geCommands[1]:find('onAutopilotReleased(7, "driver")', 1, true), 'menu notified: ' .. tostring(world.geCommands[1]))
  world.aiMode = nil
  input.lastInputs['local'].brake = 0
  car.updateGFX(1 / 60)
  eq(world.aiMode, nil, 'watch ends after takeover')
end)

case('the script AI brake of a detour is not taken for the driver, during or after it', function(car)
  input.lastInputs['local'] = { brake = 0 }
  car.watchTakeover(true)
  ai.mode = 'script'
  input.lastInputs['local'].brake = 1 -- scriptai.lua sends its brake without a source
  car.updateGFX(1 / 60)
  eq(world.aiMode, nil, 'no takeover while the script AI drives')
  ai.mode = 'manual'
  car.updateGFX(1 / 60)
  eq(world.aiMode, nil, 'its last brake value is not a takeover afterwards')
  input.lastInputs['local'].brake = 0
  car.updateGFX(1 / 60)
  eq(world.aiMode, 'disabled', 'a real brake change still takes over')
end)

case('a broken AI throttle model is reset while watching, a healthy one is left alone', function(car)
  local resets = 0
  local throttleAccModel = { weight = 0.3, bias = -0.1, reset = function(self) self.weight, self.bias = 0.3, -0.1 resets = resets + 1 end }
  local throttleAccModelSmoother = { state = 0, reset = function(self) self.state = 0 end }
  local function throttleBrakeController() return throttleAccModel, throttleAccModelSmoother end
  ai.updateGFX = function() return throttleBrakeController() end
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  eq(resets, 0, 'healthy model kept')
  throttleAccModel.bias = -math.huge
  throttleAccModelSmoother.state = 0 / 0
  car.updateGFX(1 / 60)
  eq(resets, 1, 'broken model reset')
  eq(throttleAccModel.bias, -0.1, 'bias back to its start')
  eq(throttleAccModelSmoother.state, 0, 'smoother back to 0')
  ai.updateGFX = nil
  car.watchTakeover(false)
end)

case('the menu is told when the AI stops by itself', function(car)
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  ai.mode = 'disabled'
  car.updateGFX(1 / 60)
  assert(world.geCommands[1] and world.geCommands[1]:find('onAutopilotReleased(7, "ai")', 1, true), tostring(world.geCommands[1]))
  eq(world.aiMode, nil, 'no extra setMode call')
end)

case('a GPS autodrive waiting for its next route part is not a stop, but driver input still is', function(car)
  input.lastInputs['local'] = { brake = 0 }
  car.watchTakeover(true, true)
  ai.mode = 'disabled'
  car.updateGFX(1 / 60)
  eq(#world.geCommands, 0, 'idle AI is not reported')
  input.lastInputs['local'].brake = 1
  car.updateGFX(1 / 60)
  assert(world.geCommands[1] and world.geCommands[1]:find('onAutopilotReleased(7, "driver")', 1, true), tostring(world.geCommands[1]))
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  assert(world.geCommands[2] and world.geCommands[2]:find('onAutopilotReleased(7, "ai")', 1, true), 'a plain watch reports the stop again')
end)

case('while watching, gearbox mode calls post no shifter message and repeats are skipped', function(car)
  local calls, posted = {}, {}
  local main = { gearboxBehavior = 'realistic' }
  _G.guihooks = { messageForSeatedPlayers = function(message) posted[#posted + 1] = message.category end }
  function main.setGearboxMode(behavior)
    calls[#calls + 1] = behavior
    main.gearboxBehavior = behavior
    guihooks.messageForSeatedPlayers({ category = 'vehicle.shiftermode' })
    guihooks.messageForSeatedPlayers({ category = 'other' })
  end
  _G.controller = { mainController = main }
  local original = main.setGearboxMode
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  main.setGearboxMode('arcade')
  main.setGearboxMode('arcade')
  main.setGearboxMode('arcade')
  eq(#calls, 1, 'only the real change goes through')
  main.setGearboxMode('realistic')
  eq(#calls, 2, 'the restore after the AI stops still goes through')
  eq(table.concat(posted, ','), 'other,other', 'only the shifter message is dropped')
  car.watchTakeover(true)
  eq(#calls, 2, 'watching again keeps one wrapper')
  car.watchTakeover(false)
  eq(main.setGearboxMode, original, 'restored when the watch ends')
  car.watchTakeover(true)
  input.lastInputs['local'].brake = 1
  car.updateGFX(1 / 60)
  eq(main.setGearboxMode, original, 'restored on driver takeover')
  _G.controller = nil
  car.watchTakeover(true)
  car.watchTakeover(false)
end)

-- A straight road of nodes 0..last with uneven spacing, and graphpath's getRandomPath reduced to it: from
-- nodeAhead onward until about 300 m past nodeBehind (graphpath.lua:1616), turning back at the dead end.
-- Like vehicle/mapmgr.lua:55, maps come from require('graphpath').newGraphpath and share its class table
-- (graphpath.lua:120-131); road.new() builds another map of the same road.
local function makeRoad(last)
  local Graphpath = {}
  Graphpath.__index = Graphpath
  local positions, calls, x = {}, {}, 0
  for i = 0, last do
    positions[i] = vec3(x, 0, 0)
    x = x + ((math.floor(i / 9) % 2 == 0) and 25 or 15)
  end
  local function new() return setmetatable({ positions = positions, calls = calls }, Graphpath) end
  function Graphpath:getRandomPath(nodeAhead, nodeBehind, dirMult)
    self.calls[#self.calls + 1] = dirMult
    if nodeAhead == last then return { last, last - 1 } end
    local path, node = { nodeAhead }, nodeAhead
    while node < last and self.positions[node]:distance(self.positions[nodeBehind]) <= 300 do
      node = node + 1
      path[#path + 1] = node
    end
    return path
  end
  package.loaded.graphpath = { newGraphpath = new }
  local road = new()
  road.class, road.new, road.stock = Graphpath, new, Graphpath.getRandomPath
  return road
end

-- Stand-in for ai.lua random mode around a car at distance `at` on the road: it plans a fresh random path
-- when the plan plus the rest of the path is under 550 m (ai.lua:5300, getMinPlanLen ai.lua:960), drops the
-- route on a new map (ai.lua:5185), and its plan reaches 550 m ahead; a plan that reaches the path end
-- gives the last node speed 0 (ai.lua:3750), so the car brakes there. A fresh route is planned and driven
-- in the frame it is asked for (ai.lua:5323-5330), before the extensions run (vehicle/main.lua:94, 99).
local function makeRandomAi(sim)
  local currentRoute, mapData
  return function()
    if mapData ~= mapmgr.mapData then currentRoute = nil end
    mapData = mapmgr.mapData
    local positions = mapData.positions
    local function rest(route)
      local plan, path, length = route.plan, route.path, route.plan.planLen
      for i = plan[plan.planCount].pathidx + 1, #path do length = length + positions[path[i - 1]]:distance(positions[path[i]]) end
      return length
    end
    local isFresh = not currentRoute
    if isFresh or rest(currentRoute) < 550 then
      local ahead = 0
      while positions[ahead].x <= sim.at and ahead < #positions do ahead = ahead + 1 end
      local path = mapData:getRandomPath(ahead, ahead - 1, 1)
      -- A short candidate fails targetSpeed >= ego.speed at speed, so it only replaces a route that is
      -- 90 % done (ai.lua:5333).
      if isFresh or currentRoute.plan[1].pathidx >= #currentRoute.path * 0.9 then
        currentRoute = { path = path, plan = {} }
        sim.replans = sim.replans + 1
      end
    end
    local path, plan = currentRoute.path, currentRoute.plan
    local first = 1
    while positions[path[first]].x <= sim.at and path[first + 1] do first = first + 1 end
    local count, length = 0, 0
    for i = first, #path do
      count = count + 1
      plan[count] = { pathidx = i }
      length = positions[path[i]].x - sim.at
      if length >= 550 then break end
    end
    plan.planCount, plan.planLen = count, length
    for i = count + 1, #plan do plan[i] = nil end
    if plan[count].pathidx == #path then sim.endStops = sim.endStops + 1 end
  end
end

local function newSim(last) return { road = makeRoad(last), at = 5, replans = 0, endStops = 0 } end

local function driveRoam(car, sim, seconds, isWatching, swapEvery)
  _G.mapmgr = { mapData = sim.road }
  ai.mode, ai.driveInLaneFlag, ai.updateGFX = 'random', 'on', makeRandomAi(sim)
  input.lastInputs['local'] = {}
  car.watchTakeover(isWatching)
  for frame = 1, seconds * 60 do
    if swapEvery and frame % (swapEvery * 60) == 0 then mapmgr.mapData = sim.road.new() end
    ai.updateGFX() -- vehicle main.lua runs the AI before the extensions' updateGFX
    car.updateGFX(1 / 60)
    sim.at = sim.at + 68 / 60
  end
  car.watchTakeover(false)
  ai.updateGFX, _G.mapmgr = nil, nil
end

case('roam keeps its random path past the planning horizon from the first frame on', function(car)
  local stock = newSim(400)
  driveRoam(car, stock, 20, false)
  assert(stock.replans > 3 and stock.endStops > 600, 'the stand-in shows the bug without the fix: '
    .. stock.replans .. ' replans, ' .. stock.endStops .. ' braking frames')
  local sim = newSim(400)
  driveRoam(car, sim, 20, true)
  eq(sim.replans, 1, 'only the first plan, then one continuous path')
  eq(sim.endStops, 0, 'frames planning a stop at the path end, the first frame included')
  assert(sim.at > 1300, 'drove on: ' .. sim.at)
  eq(sim.road.calls[2], 1, 'the fresh plan extends with the weight ai.lua passed')
  eq(sim.road.calls[#sim.road.calls], 1e4, 'lane keeping passes the same direction weight as ai.lua')
end)

case('roam path extension covers the first frame on every new map and leaves a real dead end to the AI', function(car)
  local sim = newSim(400)
  driveRoam(car, sim, 20, true, 3)
  eq(sim.replans, 1 + 6, 'one fresh plan per new map')
  eq(sim.endStops, 0, 'frames planning a stop at the path end, swap frames included')
  local deadEnd = newSim(40)
  driveRoam(car, deadEnd, 6, true)
  assert(deadEnd.endStops > 0, 'the AI still plans its stop at the end of the road')
end)

case('a dead end is not asked for a new part every frame, only after the car passes a node', function(car)
  local sim = newSim(30)
  _G.mapmgr = { mapData = sim.road }
  ai.mode, ai.driveInLaneFlag = 'random', 'off'
  local route = { path = {}, plan = { planCount = 1, planLen = 100, { pathidx = 1 } } }
  for i = 20, 30 do route.path[#route.path + 1] = i end
  local currentRoute, mapData = route, sim.road
  ai.updateGFX = function() return currentRoute, mapData end -- car.lua reads these upvalues by name
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  for _ = 1, 30 do car.updateGFX(1 / 60) end
  eq(#sim.road.calls, 1, 'one try for the dead end')
  eq(#route.path, 11, 'nothing added past the dead end')
  route.plan[1].pathidx = 2
  for _ = 1, 30 do car.updateGFX(1 / 60) end
  eq(#sim.road.calls, 2, 'one more try after passing a node')
  mapmgr.mapData = sim.road.new()
  mapData = mapmgr.mapData
  car.updateGFX(1 / 60)
  eq(#sim.road.calls, 3, 'a new map is tried again')
  car.watchTakeover(false)
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  eq(#sim.road.calls, 4, 'a new watch retries the same dead end')
  car.watchTakeover(false)
  ai.updateGFX, _G.mapmgr = nil, nil
end)

case('rejected random paths do not evict the active dead end', function(car)
  local sim = newSim(12)
  _G.mapmgr = { mapData = sim.road }
  ai.mode, ai.updateGFX = 'random', makeRandomAi(sim)
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  ai.updateGFX()
  car.updateGFX(1 / 60)
  sim.at = 30
  ai.updateGFX()
  car.updateGFX(1 / 60)
  local calls = #sim.road.calls
  for _ = 1, 10 do
    ai.updateGFX()
    car.updateGFX(1 / 60)
  end
  eq(sim.replans, 1, 'the AI kept its original route')
  eq(#sim.road.calls - calls, 10, 'only the stock candidate per frame')
  car.watchTakeover(false)
  ai.updateGFX, _G.mapmgr = nil, nil
end)

case('the getRandomPath wrapper only acts on the watched random AI map and is removed on every exit', function(car)
  local sim = newSim(400)
  local class, stock = sim.road.class, sim.road.stock
  _G.mapmgr = { mapData = sim.road }
  ai.mode = 'random'
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  assert(class.getRandomPath ~= stock, 'wrapped before the first AI frame')
  car.watchTakeover(true)
  eq(#sim.road:getRandomPath(1, 0, 1) > 30, true, 'the watched map gets a long path')
  local other = sim.road.new()
  eq(#other:getRandomPath(1, 0, 1), #stock(other, 1, 0, 1), 'another map gets the stock path')
  ai.mode = 'manual'
  eq(#sim.road:getRandomPath(1, 0, 1), #stock(sim.road, 1, 0, 1), 'manual mode gets the stock path')
  ai.mode = 'random'
  car.watchTakeover(false)
  eq(class.getRandomPath, stock, 'restored when the watch ends')
  car.watchTakeover(true)
  input.lastInputs['local'].brake = 1
  car.updateGFX(1 / 60)
  eq(class.getRandomPath, stock, 'restored on driver takeover')
  input.lastInputs['local'].brake = 0
  car.watchTakeover(true)
  car.onExtensionUnloaded()
  eq(class.getRandomPath, stock, 'restored on unload')
  car.watchTakeover(true)
  local ours = class.getRandomPath
  local function onTop(...) return ours(...) end
  class.getRandomPath = onTop
  car.watchTakeover(false)
  eq(class.getRandomPath, onTop, 'a wrapper put on top is not clobbered')
  eq(#sim.road:getRandomPath(1, 0, 1), #stock(sim.road, 1, 0, 1), 'and ours stays inert after the watch')
  car.watchTakeover(true)
  assert(#sim.road:getRandomPath(1, 0, 1) > 30, 'the retained wrapper resumes on re-engage')
  car.onExtensionUnloaded()
  eq(class.getRandomPath, onTop, 'unload preserves the outer wrapper')
  eq(#sim.road:getRandomPath(1, 0, 1), #stock(sim.road, 1, 0, 1), 'ours stays inert after unload')
  _G.mapmgr = nil
end)

case('invalid random parts leave no partial suffix on the stock path', function(car)
  local road = makeRoad(10)
  local part, failLater = { 2, 3, 9999 }, false
  road.class.getRandomPath = function(self, node)
    if node == 1 then return { 1, 2 } end
    if node == 2 then return part end
    if failLater then error('broken later part') end
    return { node, node - 1 }
  end
  _G.mapmgr, _G.log = { mapData = road }, function() end
  ai.mode = 'random'
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  local function check(reason)
    eq(table.concat(road:getRandomPath(1, 0, 1), ','), '1,2', reason)
  end
  check('missing position')
  road.graph = { [2] = { [3] = {} }, [3] = {} }
  part = { 2, 3, 4 }
  check('missing edge between known nodes')
  road.graph[3][4] = {}
  failLater = true
  check('exception after a complete part')
  road.positions[2] = nil
  check('initial length calculation failed')
  car.watchTakeover(false)
  _G.mapmgr, _G.log = nil, nil
end)

case('a failing path extension is logged once and leaves the AI its stock path', function(car)
  local sim = newSim(400)
  local logged = {}
  _G.log = function(level, tag, message) logged[#logged + 1] = level .. ' ' .. message end
  local stock = sim.road.stock
  local calls = 0
  sim.road.class.getRandomPath = function(self, ...)
    calls = calls + 1
    if calls % 2 == 0 then error('broken part') end
    return stock(self, ...)
  end
  _G.mapmgr = { mapData = sim.road }
  ai.mode = 'random'
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  local path = sim.road:getRandomPath(1, 0, 1)
  eq(#path, #stock(sim.road, 1, 0, 1), 'stock path kept')
  sim.road:getRandomPath(1, 0, 1)
  eq(#logged, 1, 'logged once')
  assert(logged[1]:find('^E Roam path extension failed: '), logged[1])
  car.watchTakeover(false)
  _G.mapmgr, _G.log = nil, nil
end)

case('roam holds ai.lua racing off for its path trimming and gives it back for routes', function(car)
  local opt = { racing = true }
  ai.setRacing = function(isRacing) opt.racing = isRacing == true end
  ai.mode = 'random'
  input.lastInputs['local'] = {}
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  eq(opt.racing, nil, 'held while roaming (ai.lua:5681 trims)')
  ai.setRacing(true) -- the menu applying its settings again
  car.updateGFX(1 / 60)
  eq(opt.racing, nil, 'held again after a settings reapply')
  ai.mode = 'manual'
  car.updateGFX(1 / 60)
  eq(opt.racing, true, 'given back for a route, so overtaking still works there')
  ai.mode = 'random'
  car.updateGFX(1 / 60)
  ai.mode = 'manual'
  ai.setRacing(false)
  car.updateGFX(1 / 60)
  eq(opt.racing, false, 'an explicit setRacing(false) is kept')
  ai.mode = 'random'
  ai.setRacing(true)
  car.updateGFX(1 / 60)
  car.watchTakeover(false)
  eq(opt.racing, true, 'given back when the watch ends')
  opt.racing = false
  car.watchTakeover(true)
  car.updateGFX(1 / 60)
  eq(opt.racing, false, 'racing that was off stays off')
  car.watchTakeover(false)
end)

case('trick names and points count spins, flips, rolls, and the multiplier', function(car)
  local name, points = car.describeTrick(1.5, 0, 0, 0)
  eq(name, 'Air 1.5 s', 'air only name')
  eq(points, 150, 'air only points')
  name, points = car.describeTrick(2, 2 * math.pi * 0.9, 2 * math.pi, 3 * math.pi * 0.95)
  eq(name, 'Air 2.0 s + 540 Spin + Backflip + Barrel Roll x4', 'combo name')
  eq(points, (200 + 3 * 100 + 500 + 400) * 4, 'combo points')
  name = car.describeTrick(1, 0, -4 * math.pi, 0)
  eq(name, 'Air 1.0 s + Frontflip x2 x2', 'double frontflip')
end)

local function setAirborne(isAirborne)
  for i = 0, 1 do
    wheels.wheels[i].contactMaterialID1 = isAirborne and -1 or 5
    wheels.wheels[i].contactMaterialID2 = isAirborne and -1 or 5
  end
end

case('a jump with a backflip is reported live and scored on an upright landing', function(car)
  car.setState(with({ tricks = true }))
  setAirborne(true)
  local steps = 60
  for i = 0, steps do
    local angle = 2 * math.pi * i / steps -- nose up first: rotate forward toward up around the right axis (+x)
    world.fwd = vec3(0, math.cos(angle), math.sin(angle))
    world.up = vec3(0, -math.sin(angle), math.cos(angle))
    car.updateGFX(1 / 60)
  end
  assert(#world.geCommands > 0, 'no live updates while airborne')
  assert(world.geCommands[1]:find(', false, false%)'), 'first report is live: ' .. world.geCommands[1])
  world.fwd, world.up = vec3(0, 1, 0), vec3(0, 0, 1)
  setAirborne(false)
  car.updateGFX(1 / 60)
  local final = world.geCommands[#world.geCommands]
  assert(final:find('Backflip') and final:find(', true, true%)'), 'final report: ' .. final)
end)

case('landing upside down is a bail and short hops are ignored', function(car)
  car.setState(with({ tricks = true }))
  setAirborne(true)
  for _ = 1, 10 do car.updateGFX(1 / 60) end
  setAirborne(false)
  car.updateGFX(1 / 60)
  eq(#world.geCommands, 0, 'reports for a short hop')
  setAirborne(true)
  for _ = 1, 60 do car.updateGFX(1 / 60) end
  world.up = vec3(0, 0, -1)
  setAirborne(false)
  car.updateGFX(1 / 60)
  assert(world.geCommands[#world.geCommands]:find(', true, false%)'), 'bail report')
end)

if failures > 0 then os.exit(1) end
