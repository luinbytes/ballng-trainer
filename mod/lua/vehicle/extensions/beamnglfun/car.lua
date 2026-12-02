-- Vehicle-side half of beam.ng(l) fun: invincibility, power and grip scaling, ghost mode,
-- infinite fuel, and flight.
-- The game engine side (beamnglfun_menu) drives it through setState().

local M = {}

local min, max = math.min, math.max

local FLY_VELOCITY_RESPONSE = 2.5 -- 1/s, how fast the velocity converges to the stick target
local FLY_MAX_ACCEL = 40          -- m/s^2, caps the steering force so collisions still matter
local FLY_CLIMB_RATIO = 0.5       -- climb speed as a fraction of the fly speed
local LEVEL_STIFFNESS = 30        -- 1/s^2, pulls roll and pitch back to level
local LEVEL_DAMPING = 10          -- 1/s, damps roll and pitch oscillation
local YAW_RATE_MAX = 1.6          -- rad/s at full steering
local YAW_RESPONSE = 6            -- 1/s
local MIN_HEADING_LENGTH = 0.1    -- below this the nose points almost straight up or down

local state = {invincible = false, power = 1, grip = 1, ghost = false, infiniteFuel = false, fly = false, flySpeed = 30}
local isReapplyPending = false
local liftUp, liftDown = 0, 0

local worldUp = vec3(0, 0, 1)
local prevFwd, prevUp, prevRight = vec3(), vec3(), vec3()
local hasPrevBasis = false
local linearAccel, angularAccel = vec3(), vec3()

local function applyInvincible(isEnabled)
  for _, beam in pairs(v.data.beams) do
    if isEnabled then
      obj:setBeamStrength(beam.cid, math.huge)
      obj:setBeamDeform(beam.cid, math.huge)
    else
      obj:setBeamStrength(beam.cid, beam.beamStrength)
      obj:setBeamDeform(beam.cid, beam.beamDeform)
    end
  end
end

local function applyPower(scale)
  for _, engine in ipairs(powertrain.getDevicesByCategory("engine")) do
    -- A torque state of 0 means the engine is broken or disabled; scaling must not revive it.
    if engine.outputTorqueState > 0 then
      engine.outputTorqueState = scale
    end
  end
end

local function setNodeGrip(cid, scale)
  local node = v.data.nodes[cid]
  local friction = type(node.frictionCoef) == "number" and node.frictionCoef or 1
  local sliding = type(node.slidingFrictionCoef) == "number" and node.slidingFrictionCoef or friction
  obj:setNodeFrictionSlidingCoefs(cid, friction * scale, sliding * scale)
end

local function applyGrip(scale)
  for _, wheel in pairs(wheels.wheelRotators) do
    for _, cid in pairs(wheel.nodes or {}) do setNodeGrip(cid, scale) end
    for _, cid in pairs(wheel.treadNodes or {}) do setNodeGrip(cid, scale) end
  end
end

-- Tops up every energy storage (fuel, battery, nitrous, air) that reports a capacity.
local function refillStorages()
  for _, storage in pairs(energyStorage.getStorages()) do
    local capacity = storage.energyCapacity
    if type(capacity) == "number" and storage.storedEnergy < capacity then
      storage.storedEnergy = capacity
    end
  end
end

-- Estimates the world-space angular velocity from how the body axes moved since the last frame.
-- For a unit axis a rotated by w*dt: cross(a0, a1) = (w - a(a.w))dt, and summing over three
-- orthogonal axes gives 2w*dt. This avoids depending on the sign convention of the roll/pitch/yaw API.
local function estimateAngularVelocity(fwd, up, right, dt)
  local w = (prevFwd:cross(fwd) + prevUp:cross(up) + prevRight:cross(right)) / (2 * dt)
  prevFwd:set(fwd)
  prevUp:set(up)
  prevRight:set(right)
  return w
end

local function updateFlight(dt)
  local fwd = obj:getDirectionVector():normalized()
  local up = obj:getDirectionVectorUp():normalized()
  local right = fwd:cross(up)
  if not hasPrevBasis then
    prevFwd:set(fwd)
    prevUp:set(up)
    prevRight:set(right)
    hasPrevBasis = true
    return
  end
  local angularVelocity = estimateAngularVelocity(fwd, up, right, dt)

  local values = electrics.values
  local drive = (values.throttle_input or 0) - (values.brake_input or 0)
  local climb = liftUp - liftDown
  local steer = values.steering_input or 0

  local heading = fwd:z0()
  local headingLength = heading:length()
  if headingLength > MIN_HEADING_LENGTH then
    heading = heading / headingLength
  else
    heading:set(0, 0, 0)
  end

  local speed = state.flySpeed
  local targetVelocity = heading * (drive * speed) + worldUp * (climb * speed * FLY_CLIMB_RATIO)
  linearAccel:set((targetVelocity - obj:getVelocity()) * FLY_VELOCITY_RESPONSE)
  local accelLength = linearAccel:length()
  if accelLength > FLY_MAX_ACCEL then
    linearAccel:setScaled(FLY_MAX_ACCEL / accelLength)
  end
  linearAccel.z = linearAccel.z - obj:getGravity()

  local levelAxis = up:cross(worldUp)
  local targetYawRate = -steer * YAW_RATE_MAX
  angularAccel:set(
    levelAxis.x * LEVEL_STIFFNESS - angularVelocity.x * LEVEL_DAMPING,
    levelAxis.y * LEVEL_STIFFNESS - angularVelocity.y * LEVEL_DAMPING,
    (targetYawRate - angularVelocity.z) * YAW_RESPONSE)

  thrusters.applyAccel(linearAccel, dt, nil, angularAccel)
end

local function applyAll()
  if state.invincible then applyInvincible(true) end
  if state.power ~= 1 then applyPower(state.power) end
  if state.grip ~= 1 then applyGrip(state.grip) end
  if state.ghost then obj:setGhostEnabled(true) end
end

-- Applies only the fields that differ from the current state.
-- newState: table with invincible, ghost, infiniteFuel, and fly (booleans), power and grip (scale factors),
-- and flySpeed (m/s).
local function setState(newState)
  if newState.invincible ~= state.invincible then applyInvincible(newState.invincible) end
  if newState.power ~= state.power then applyPower(newState.power) end
  if newState.grip ~= state.grip then applyGrip(newState.grip) end
  if newState.ghost ~= state.ghost then obj:setGhostEnabled(newState.ghost) end
  if newState.fly ~= state.fly then hasPrevBasis = false end
  state = newState
end

-- Called by the beamnglfun_flyUp and beamnglfun_flyDown input actions.
-- direction: 1 for up, -1 for down. value: key or axis value from 0 to 1.
local function setLift(direction, value)
  if direction > 0 then liftUp = value else liftDown = value end
end

local function updateGFX(dt)
  if isReapplyPending then
    isReapplyPending = false
    applyAll()
  end
  if state.infiniteFuel then refillStorages() end
  if state.fly and dt > 0 then
    updateFlight(dt)
  end
end

-- The physics reset restores beams, friction, and engine torque after this hook runs,
-- so the modifiers are re-applied on the next frame instead.
local function onReset()
  isReapplyPending = true
  hasPrevBasis = false
end

M.setState = setState
M.setLift = setLift
M.updateGFX = updateGFX
M.onReset = onReset

return M
