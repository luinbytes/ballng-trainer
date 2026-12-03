-- Crash anticipation for the autopilot: predicts where every nearby vehicle will be at its closest
-- approach to the player's car, assuming both keep their velocity, and reports the soonest one that
-- comes within a car width. Required as ge/extensions/beamnglfun/hazard. Not an extension. Game
-- globals are read at call time.

local hazard = {}

local RANGE = 150   -- m, vehicles farther away are ignored
local MARGIN = 0.6  -- m added to the two half widths, for steering error and mirrors
local OWN_SHARE = 0.5 -- the car must close at least this share of the other's closing speed to count

-- Half the width of a vehicle: the shorter horizontal half extent of its box.
local function halfWidth(veh)
  local half = veh:getSpawnWorldOOBB():getHalfExtents()
  return math.min(half.x, half.y)
end

-- The soonest predicted conflict within horizon s with a vehicle in front of or beside the car, as
-- {id, ttc (s until the closest approach), miss (m between centers then)}, or nil. Skipped, because
-- braking cannot help against them: vehicles behind, and vehicles closing on the car much faster than
-- the car closes on them (a car or a police ram coming from the side). isIgnored(vid, other), when
-- given, skips more vehicles.
function hazard.find(veh, horizon, isIgnored)
  local pos = vec3(veh:getPosition())
  local forward = vec3(veh:getDirectionVector())
  local vx, vy, vz = veh:getVelocityXYZ()
  local ownHalfWidth = halfWidth(veh)
  local playerId = veh:getId()
  local soonest
  for vid, other in activeVehiclesIterator() do
    if vid ~= playerId and not (isIgnored and isIgnored(vid, other)) then
      local offset = vec3(other:getPosition()) - pos
      local distance = offset:length()
      if distance < RANGE and offset:dot(forward) > -ownHalfWidth then
        local ox, oy, oz = other:getVelocityXYZ()
        local relative = vec3(ox - vx, oy - vy, oz - vz)
        local speedSq = relative:dot(relative)
        local closing = -offset:dot(relative)
        local ownClosing = (vx * offset.x + vy * offset.y + vz * offset.z) / math.max(distance, 1e-3)
        local otherClosing = -(ox * offset.x + oy * offset.y + oz * offset.z) / math.max(distance, 1e-3)
        if closing > 0 and speedSq > 1e-3 and ownClosing >= OWN_SHARE * otherClosing then
          local ttc = closing / speedSq
          if ttc <= horizon then
            local miss = (offset + relative * ttc):length()
            if miss < ownHalfWidth + halfWidth(other) + MARGIN and (not soonest or ttc < soonest.ttc) then
              soonest = {id = vid, ttc = ttc, miss = miss}
            end
          end
        end
      end
    end
  end
  return soonest
end

return hazard
