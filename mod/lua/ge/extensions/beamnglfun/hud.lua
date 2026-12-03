-- Screen overlays for beamnglfun_menu: arrows at the screen edge toward vehicles outside the view, and a
-- speed limit sign for the road under the player. Required as ge/extensions/beamnglfun/hud. Not an
-- extension. Draws on the ImGui background list, so the menu stays on top. Game globals are read at call time.

local autopilot = require("ge/extensions/beamnglfun/autopilot")

local im = ui_imgui
local hud = {}

local MS_TO_KMH = 3.6
local EDGE_MARGIN = 36         -- px from the screen edge to an arrow tip
local ARROW_LENGTH = 16        -- px
local ARROW_HALF_WIDTH = 9     -- px
local SIGN_RADIUS = 28         -- px
local SIGN_RING = 6            -- px of red ring
local SIGN_TOP = 0.3           -- sign center height as a fraction of the screen
local LIMIT_INTERVAL = 0.25    -- s between road lookups for the sign
local LIMIT_STEP_KMH = 10      -- posted limits are multiples of this, so the sign rounds to it
local OVER_TOLERANCE_KMH = 2   -- speedometer jitter allowed before the number turns red

local colors                   -- packed U32 colors, made on first draw
local limitTimer, limitKmh = 0, nil

local function packColors()
  local function u32(r, g, b, a) return im.GetColorU322(im.ImVec4(r, g, b, a)) end
  colors = {
    police = u32(0.95, 0.25, 0.3, 1), other = u32(0.95, 0.95, 0.95, 0.9), target = u32(1, 0.8, 0.1, 1),
    shadow = u32(0, 0, 0, 0.75), signFace = u32(1, 1, 1, 1), signRing = u32(0.8, 0.1, 0.12, 1),
    signText = u32(0, 0, 0, 1), overText = u32(0.8, 0.1, 0.12, 1),
  }
end

-- Camera axes and the tangent of half the vertical field of view, as in the editor's projection
-- (editor/ezObjectSelect/modalOperatorCommon.lua projectToScreen).
local function cameraFrame()
  return core_camera.getPosition(), core_camera.getForward(), core_camera.getRight(), core_camera.getUp(),
    math.tan(core_camera.getFovRad() * 0.5)
end

local function drawArrow(drawList, cx, cy, dirX, dirY, color, text)
  local px, py = -dirY, dirX
  local baseX, baseY = cx - dirX * ARROW_LENGTH, cy - dirY * ARROW_LENGTH
  im.ImDrawList_AddTriangleFilled(drawList, im.ImVec2(cx, cy),
    im.ImVec2(baseX + px * ARROW_HALF_WIDTH, baseY + py * ARROW_HALF_WIDTH),
    im.ImVec2(baseX - px * ARROW_HALF_WIDTH, baseY - py * ARROW_HALF_WIDTH), color)
  local size = im.CalcTextSize(text)
  local tx = baseX - dirX * (size.x * 0.5 + 4) - size.x * 0.5
  local ty = baseY - dirY * (size.y * 0.5 + 4) - size.y * 0.5
  im.ImDrawList_AddText1(drawList, im.ImVec2(tx + 1, ty + 1), colors.shadow, text)
  im.ImDrawList_AddText1(drawList, im.ImVec2(tx, ty), color, text)
end

-- Draws an arrow for every other vehicle within range that is behind the camera or outside the view.
-- targetId gets the target color. Police cars come from the same check as the ESP.
local function drawOffscreen(drawList, width, height, range, targetId)
  local player = getPlayerVehicle(0)
  if not player then return end
  local origin = vec3(player:getPosition())
  local camPos, forward, right, up, halfTan = cameraFrame()
  local aspect = width / height
  local cx, cy = width * 0.5, height * 0.5
  local reachX, reachY = cx - EDGE_MARGIN, cy - EDGE_MARGIN
  local trafficData = autopilot.getTrafficData()
  local playerId = player:getId()
  for vid, veh in activeVehiclesIterator() do
    if vid ~= playerId then
      local pos = vec3(veh:getPosition())
      local distance = pos:distance(origin)
      if distance <= range then
        local relative = pos - camPos
        local depth = relative:dot(forward)
        local x, y = relative:dot(right), relative:dot(up)
        local isOnScreen = depth > 0 and math.abs(x) <= depth * halfTan * aspect and math.abs(y) <= depth * halfTan
        if not isOnScreen then
          -- Screen y grows downward. A car straight behind gets pushed to the bottom edge.
          local dirX, dirY = x / aspect, -y
          local length = math.sqrt(dirX * dirX + dirY * dirY)
          if length < 1e-6 then dirX, dirY, length = 0, 1, 1 end
          dirX, dirY = dirX / length, dirY / length
          local scale = math.min(dirX ~= 0 and reachX / math.abs(dirX) or math.huge, dirY ~= 0 and reachY / math.abs(dirY) or math.huge)
          local isPolice = autopilot.isPoliceVehicle(veh, trafficData)
          local color = vid == targetId and colors.target or isPolice and colors.police or colors.other
          drawArrow(drawList, cx + dirX * scale, cy + dirY * scale, dirX, dirY, color,
            string.format("%s%.0f m", isPolice and "POLICE " or "", distance))
        end
      end
    end
  end
end

-- A round limit sign at the right edge. The number turns red while the player is over the limit.
local function drawSpeedLimit(drawList, width, height, dtReal)
  local player = getPlayerVehicle(0)
  if not player then return end
  limitTimer = limitTimer - dtReal
  if limitTimer <= 0 then
    limitTimer = LIMIT_INTERVAL
    local limit = autopilot.postedLimit(vec3(player:getPosition()))
    limitKmh = limit and math.floor(limit * MS_TO_KMH / LIMIT_STEP_KMH + 0.5) * LIMIT_STEP_KMH or nil
  end
  if not limitKmh then return end
  local center = im.ImVec2(width - EDGE_MARGIN - SIGN_RADIUS, height * SIGN_TOP)
  im.ImDrawList_AddCircleFilled(drawList, center, SIGN_RADIUS, colors.signRing, 0)
  im.ImDrawList_AddCircleFilled(drawList, center, SIGN_RADIUS - SIGN_RING, colors.signFace, 0)
  local vx, vy, vz = player:getVelocityXYZ()
  local isOver = math.sqrt(vx * vx + vy * vy + vz * vz) * MS_TO_KMH > limitKmh + OVER_TOLERANCE_KMH
  local text = tostring(limitKmh)
  local size = im.CalcTextSize(text)
  im.ImDrawList_AddText1(drawList, im.ImVec2(center.x - size.x * 0.5, center.y - size.y * 0.5),
    isOver and colors.overText or colors.signText, text)
end

-- options: {isOffscreen, isSpeedLimit, range, targetId}. Draws nothing when both are off.
function hud.draw(options, dtReal)
  if not (options.isOffscreen or options.isSpeedLimit) then return end
  if not colors then packColors() end
  local size = im.GetMainViewport().Size
  local drawList = im.GetBackgroundDrawList1()
  if options.isOffscreen then drawOffscreen(drawList, size.x, size.y, options.range, options.targetId) end
  if options.isSpeedLimit then drawSpeedLimit(drawList, size.x, size.y, dtReal) end
end

return hud
