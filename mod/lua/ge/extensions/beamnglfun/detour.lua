-- Detours for a chased autopilot car, driven by the game's script AI (vehicle/scriptai.lua) so the car
-- really drives them: a path around vehicles across its lane (a police roadblock), or a short reverse to
-- make room. Required as ge/extensions/beamnglfun/detour. Not an extension. Game globals are read at
-- call time.

local detour = {}

local LOOK_AHEAD = 40        -- m in front of the car where a vehicle counts as blocking
local CORRIDOR = 10          -- m to each side of the car's line where a vehicle counts as blocking
local MARGIN = 1.2           -- m kept between the car and the side of a blocker
local PAST = 10              -- m beyond the farthest blocker before the path turns back
local RETURN_LENGTH = 15     -- m over which the path steers back to the car's line
local RAMP_MIN, RAMP_MAX = 6, 15 -- m over which the path steers out, limited by the nearest blocker
local MIN_ROOM = 5           -- m to the nearest blocker below which the car backs up first
local DRIVE_SPEED = 7        -- m/s along a detour
local REVERSE_DISTANCE = 8   -- m backed up
local REVERSE_SPEED = 2.5    -- m/s
local STEP = 3               -- m between path points
local RAY_HEIGHT = 0.6       -- m above the ground for the obstacle rays, under most branches
local SURFACE_PROBE = 3      -- m above a path point where the ground search starts
local UP = vec3(0, 0, 1)

-- The ground footprint of an oriented box along a horizontal axis. Returns the lowest and highest
-- projection.
local function footprint(oobb, axis)
  local half = oobb:getHalfExtents()
  local reach = math.abs(vec3(oobb:getAxis(0)):dot(axis)) * half.x
    + math.abs(vec3(oobb:getAxis(1)):dot(axis)) * half.y
    + math.abs(vec3(oobb:getAxis(2)):dot(axis)) * half.z
  local center = vec3(oobb:getCenter()):dot(axis)
  return center - reach, center + reach
end

local function smoothstep(x)
  x = math.max(0, math.min(1, x))
  return x * x * (3 - 2 * x)
end

-- A scriptai point on the ground below origin + forward * along + right * lateral, reached at time t.
local function point(origin, forward, right, along, lateral, t)
  local p = origin + forward * along + right * lateral
  local ground = be:getSurfaceHeightBelow(p + UP * SURFACE_PROBE)
  if ground and ground > p.z - SURFACE_PROBE then p.z = ground end
  return {x = p.x, y = p.y, z = p.z, t = t}
end

-- The car's frame: position, horizontal forward and right, and its half width.
local function frame(veh)
  local pos = vec3(veh:getPosition())
  local direction = veh:getDirectionVector()
  local forward = vec3(direction.x, direction.y, 0):normalized()
  local right = forward:cross(UP)
  local left, rightEdge = footprint(veh:getSpawnWorldOOBB(), right)
  return pos, forward, right, (rightEdge - left) * 0.5
end

-- Vehicles whose footprint overlaps the car's lane within LOOK_AHEAD m, in the car's frame:
-- {near, far} along forward and {left, right} across, relative to the car.
local function findBlockers(veh, pos, forward, right, halfWidth)
  local blockers = {}
  local playerId, alongOrigin, acrossOrigin = veh:getId(), pos:dot(forward), pos:dot(right)
  local laneHalf = halfWidth + MARGIN
  for vid, other in activeVehiclesIterator() do
    if vid ~= playerId then
      local oobb = other:getSpawnWorldOOBB()
      local near, far = footprint(oobb, forward)
      local left, rightEdge = footprint(oobb, right)
      near, far = near - alongOrigin, far - alongOrigin
      left, rightEdge = left - acrossOrigin, rightEdge - acrossOrigin
      if far > 0 and near < LOOK_AHEAD and rightEdge > -CORRIDOR and left < CORRIDOR then
        blockers[#blockers + 1] = {near = near, far = far, left = left, right = rightEdge, isInLane = rightEdge > -laneHalf and left < laneHalf}
      end
    end
  end
  return blockers
end

-- true when nothing static (trees, walls, barriers) lies on the straight line from a to b.
local function isClear(a, b)
  local lift = UP * RAY_HEIGHT
  local offset = b - a
  local length = offset:length()
  if length < 0.1 then return true end
  return castRayStatic(a + lift, offset:normalized(), length) >= length
end

-- Plans a path around the vehicles across the car's lane. avoidSide (1 right, -1 left) is tried last,
-- for a retry after a detour on that side failed. Returns {path, duration, side}, {reverse = true} when
-- the nearest blocker is too close to steer around, or nil when nothing blocks the lane.
function detour.around(veh, avoidSide)
  local pos, forward, right, halfWidth = frame(veh)
  local blockers = findBlockers(veh, pos, forward, right, halfWidth)
  local nearest, farthest, rightmost, leftmost
  for _, blocker in ipairs(blockers) do
    if blocker.isInLane then
      nearest = math.min(nearest or math.huge, blocker.near)
      farthest = math.max(farthest or -math.huge, blocker.far)
    end
  end
  if not nearest then return nil end
  if nearest < MIN_ROOM then return {reverse = true} end
  -- Every blocker in the corridor counts for the side offsets, so the path does not swerve into a
  -- second car parked beside the first.
  for _, blocker in ipairs(blockers) do
    if blocker.far > nearest - RAMP_MAX and blocker.near < farthest + PAST then
      rightmost = math.max(rightmost or -math.huge, blocker.right)
      leftmost = math.min(leftmost or math.huge, blocker.left)
    end
  end
  local ramp = math.max(RAMP_MIN, math.min(RAMP_MAX, nearest - 1))
  local holdEnd = farthest + PAST
  local sides = {
    {side = 1, offset = rightmost + halfWidth + MARGIN},
    {side = -1, offset = leftmost - halfWidth - MARGIN},
  }
  table.sort(sides, function(a, b)
    if (a.side == avoidSide) ~= (b.side == avoidSide) then return b.side == avoidSide end
    return math.abs(a.offset) < math.abs(b.offset)
  end)
  local chosen = sides[1]
  for _, candidate in ipairs(sides) do
    local start = pos + right * candidate.offset + forward * ramp
    if isClear(pos, start) and isClear(start, pos + right * candidate.offset + forward * holdEnd) then
      chosen = candidate
      break
    end
  end
  local path, length = {}, holdEnd + RETURN_LENGTH
  local count = math.ceil(length / STEP)
  for i = 0, count do
    local along = length * i / count
    local share = along <= holdEnd and smoothstep(along / ramp) or 1 - smoothstep((along - holdEnd) / RETURN_LENGTH)
    path[#path + 1] = point(pos, forward, right, along, chosen.offset * share, along / DRIVE_SPEED)
  end
  return {path = path, duration = length / DRIVE_SPEED, side = chosen.side}
end

-- Plans a straight reverse of REVERSE_DISTANCE m. Returns {path, duration}.
function detour.back(veh)
  local pos, forward, right = frame(veh)
  local path, count = {}, math.ceil(REVERSE_DISTANCE / STEP)
  for i = 0, count do
    local along = REVERSE_DISTANCE * i / count
    path[#path + 1] = point(pos, forward, right, -along, 0, along / REVERSE_SPEED)
  end
  return {path = path, duration = REVERSE_DISTANCE / REVERSE_SPEED}
end

-- The vehicle Lua that drives path with the script AI. The loop type "none" keeps scriptai from
-- resetting the car to the first point (scriptai.lua startFollowing resets for "alwaysReset").
function detour.command(path)
  local parts = {}
  for i, p in ipairs(path) do
    parts[i] = string.format("{x=%.3f,y=%.3f,z=%.3f,t=%.3f}", p.x, p.y, p.z, p.t)
  end
  return "ai.startFollowing({path = {" .. table.concat(parts, ",") .. "}}, 0, 1, 'none')"
end

return detour
