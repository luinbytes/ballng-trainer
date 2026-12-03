-- Adapter for the BeamNG.Earth mod: real-world coordinates, its GPS route, and its GPS autodrive.
-- Required as ge/extensions/beamnglfun/earth. Not an extension. Every function returns nil or false
-- when BeamNG.Earth or its level is not loaded, so callers need no other check.
--
-- The public API is the beamngEarth_api extension (BeamNG.Earth lua/ge/extensions/beamngEarth/api.lua,
-- major version 1). It has no autodrive switch and no coordinate parser, so those come from the modules
-- behind the map's own Autodrive button and Places search (gps.lua setAutodrive, places.lua parseLatLon).

local earth = {}

local SUPPORTED_API_MAJOR = 1

-- Returns the API when BeamNG.Earth is loaded with its level, else nil.
function earth.api()
  local api = rawget(_G, "beamngEarth_api")
  if api and api.version() == SUPPORTED_API_MAJOR and api.has("gpsRoute") and api.inWorld() then return api end
end

local function getGps()
  local gps = package.loaded["beamngEarth/gps"]
  if type(gps) == "table" and type(gps.setAutodrive) == "function" and type(gps.autodrive) == "function" then
    return gps
  end
end

-- Turns BeamNG.Earth's autodrive on or off. Returns false when it is not available. gps.lua
-- setAutodrive returns early when the state is unchanged, so an autodrive already on is switched off
-- first to make Earth plan and send its path again.
function earth.setAutodrive(isOn)
  local gps = getGps()
  if not gps then return false end
  if isOn and gps.autodrive() then gps.setAutodrive(false) end
  gps.setAutodrive(isOn)
  return true
end

-- The original gps.aiCommand and the suffix function live on the gps table itself, so a reloaded
-- menu reuses the wrapper instead of wrapping it again.
local ORIGINAL_KEY, SUFFIX_KEY = "beamnglfunOriginalAiCommand", "beamnglfunPathSuffix"

-- Makes every path command BeamNG.Earth builds for the AI (gps.lua aiCommand, which runs
-- ai.driveUsingPath in the vehicle) end with suffixFn(ids), when that returns vehicle Lua. The suffix
-- runs right after Earth's own settings, so it overrides them. Returns false when not available.
function earth.overridePaths(suffixFn)
  local gps = getGps()
  if not gps or type(gps.aiCommand) ~= "function" then return false end
  if not gps[ORIGINAL_KEY] then
    local original = gps.aiCommand
    gps[ORIGINAL_KEY] = original
    gps.aiCommand = function(ids, aggression, brake)
      local command = original(ids, aggression, brake)
      local suffixOf = gps[SUFFIX_KEY]
      local suffix = ids and suffixOf and suffixOf(ids)
      return suffix and (command .. " " .. suffix) or command
    end
  end
  gps[SUFFIX_KEY] = suffixFn
  return true
end

-- Gives BeamNG.Earth its own path command back.
function earth.restorePaths()
  local gps = package.loaded["beamngEarth/gps"]
  if type(gps) == "table" and gps[ORIGINAL_KEY] then
    gps.aiCommand, gps[ORIGINAL_KEY], gps[SUFFIX_KEY] = gps[ORIGINAL_KEY], nil, nil
  end
end

function earth.hasAutodrive() return getGps() ~= nil end

function earth.isAutodriving()
  local gps = getGps()
  return gps ~= nil and gps.autodrive() == true
end

-- Parses "lat, lon" text. BeamNG.Earth's parser also takes degrees, minutes, and seconds, hemisphere
-- letters, and map links, so it is used when loaded. Returns lat, lon, or nil and a reason.
function earth.parseCoordinates(text)
  local places = package.loaded["beamngEarth/places"]
  if type(places) == "table" and type(places.parseLatLon) == "function" then return places.parseLatLon(text) end
  local lat, lon = text:match("^%s*([%-+]?%d+%.?%d*)%s*[,%s]%s*([%-+]?%d+%.?%d*)%s*$")
  lat, lon = tonumber(lat), tonumber(lon)
  if not lat or math.abs(lat) > 90 or math.abs(lon) > 180 then return nil, "not a latitude, longitude" end
  return lat, lon
end

-- Describes the API's gps() state for one status line.
function earth.describeGps(gpsState)
  if not gpsState then return "no destination" end
  if gpsState.planning then return "planning the route" end
  if not gpsState.remaining then return gpsState.name or "destination set" end
  return string.format("%.1f km left, %.0f min", gpsState.remaining / 1000, (gpsState.eta or 0) / 60)
end

return earth
