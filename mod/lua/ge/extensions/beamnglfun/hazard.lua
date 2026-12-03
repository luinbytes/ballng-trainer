-- Crash anticipation for the autopilot: predicts where every nearby vehicle will be at its closest
-- approach to the player's car, assuming both keep their velocity, and reports the soonest one that
-- comes within a car width. Required as ge/extensions/beamnglfun/hazard. Not an extension. Game
-- globals are read at call time.

local hazard = {}

local RANGE = 150   -- m, vehicles farther away are ignored
local MARGIN = 0.6  -- m added to the two half widths, for steering error and mirrors

-- Half the width of a vehicle: the shorter horizontal half extent of its box.
local function halfWidth(veh)
  local half = veh:getSpawnWorldOOBB():getHalfExtents()
  return math.min(half.x, half.y)
end

-- The soonest predicted conflict within horizon s with a vehicle in front of or beside the car, as
-- {id, ttc (s until the closest approach), miss (m between centers then)}, or nil. Vehicles behind are
-- skipped: braking cannot help against them.
function hazard.find(veh, horizon)
  local pos = vec3(veh:getPosition())
  local forward = vec3(veh:getDirectionVector())
  local vx, vy, vz = veh:getVelocityXYZ()
  local ownHalfWidth = halfWidth(veh)
  local playerId = veh:getId()
  local soonest
  for vid, other in activeVehiclesIterator() do
    if vid ~= playerId then
      local offset = vec3(other:getPosition()) - pos
      if offset:length() < RANGE and offset:dot(forward) > -ownHalfWidth then
        local ox, oy, oz = other:getVelocityXYZ()
        local relative = vec3(ox - vx, oy - vy, oz - vz)
        local speedSq = relative:dot(relative)
        local closing = -offset:dot(relative)
        if closing > 0 and speedSq > 1e-3 then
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
