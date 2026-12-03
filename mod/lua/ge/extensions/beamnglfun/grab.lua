-- Long-range vehicle grabber for beamnglfun_menu. Holding the grab key picks the vehicle closest to the
-- camera's aim, at any distance, and pulls it to a point in front of the camera; the throw key launches
-- it along the aim. Required as ge/extensions/beamnglfun/grab. Not an extension. Game globals are read
-- at call time.

local grab = {}

local PICK_COS = math.cos(math.rad(15)) -- the vehicle closest to the aim within this angle is picked; a chase camera points 10 to 15 degrees down
local HOLD_DISTANCE = 14               -- m in front of the camera where a pulled vehicle ends up
local PULL_SPEED = 70                  -- m/s the hold point moves in from where the vehicle was picked
local MAX_SPEED = 90                   -- m/s cap on the velocity the grabber asks for
local SPRING = 4                       -- 1/s, velocity asked per meter between vehicle and hold point
local RESPONSE = 10                    -- 1/s, how fast the vehicle's velocity blends into the asked one
local THROW_SPEED = 60                 -- m/s along the aim

local held                             -- {id, distance} while the grab key is down

-- Returns the vehicle nearest the aim within PICK_COS, other than the player's, or nil.
local function pick()
  local camPos, forward = core_camera.getPosition(), core_camera.getForward()
  local playerId = be:getPlayerVehicleID(0)
  local best, bestCos
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId then
      local toVeh = vec3(veh:getPosition()) - camPos
      local distance = toVeh:length()
      local cosine = distance > 0 and toVeh:dot(forward) / distance or -1
      if cosine >= PICK_COS and (not bestCos or cosine > bestCos) then best, bestCos = veh, cosine end
    end
  end
  return best
end

-- Starts (isDown true) or ends a grab. Returns the picked vehicle's id, or nil when none is aimed at.
function grab.setHeld(isDown)
  if not isDown then
    held = nil
    return nil
  end
  local veh = pick()
  if not veh then return nil end
  held = {id = veh:getId(), distance = vec3(veh:getPosition()):distance(core_camera.getPosition())}
  return held.id
end

-- Launches the held vehicle, or the one aimed at, along the aim. Returns its id or nil.
function grab.throw()
  local veh = held and getObjectByID(held.id) or pick()
  held = nil
  if not veh then return nil end
  local forward = core_camera.getForward()
  veh:applyClusterVelocityScaleAdd(veh:getRefNodeId(), 0,
    forward.x * THROW_SPEED, forward.y * THROW_SPEED, forward.z * THROW_SPEED)
  return veh:getId()
end

function grab.heldId() return held and held.id end

-- Moves the held vehicle toward the hold point. dtSim is 0 while paused, which leaves it alone.
function grab.update(dtSim)
  if not held or dtSim <= 0 then return end
  local veh = getObjectByID(held.id)
  if not veh then
    held = nil
    return
  end
  held.distance = math.max(HOLD_DISTANCE, held.distance - PULL_SPEED * dtSim)
  local target = core_camera.getPosition() + core_camera.getForward() * held.distance
  local wanted = (target - vec3(veh:getPosition())) * SPRING
  local speed = wanted:length()
  if speed > MAX_SPEED then wanted = wanted * (MAX_SPEED / speed) end
  -- applyClusterVelocityScaleAdd sets velocity = velocity * scale + add for the whole vehicle.
  local blend = math.min(1, RESPONSE * dtSim)
  veh:applyClusterVelocityScaleAdd(veh:getRefNodeId(), 1 - blend, wanted.x * blend, wanted.y * blend, wanted.z * blend)
end

return grab
