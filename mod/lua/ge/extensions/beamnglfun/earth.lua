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

local defaults -- gps values replaced while the autodrive runs with the menu's driving style

-- Sets the aggression (0 to 1) and speed (m/s, nil for the posted limits) that the autodrive gives
-- the AI with each path (gps.lua AUTO_AGGRESSION and speedOverride), and has it send the path again
-- so they apply now. Returns false when the autodrive is not available.
function earth.setDrivingStyle(aggression, speed)
  local gps = getGps()
  if not gps then return false end
  defaults = defaults or {aggression = gps.AUTO_AGGRESSION, speed = gps.speedOverride}
  gps.AUTO_AGGRESSION = aggression
  gps.speedOverride = speed or defaults.speed
  if gps.autodrive() and type(gps.retryAutodrive) == "function" then gps.retryAutodrive() end
  return true
end

-- Turns the autodrive on with a driving style, or off with BeamNG.Earth's own style restored.
-- Returns false when the autodrive is not available.
function earth.setAutodrive(isOn, aggression, speed)
  local gps = getGps()
  if not gps then return false end
  if isOn then
    earth.setDrivingStyle(aggression, speed)
  elseif defaults then
    gps.AUTO_AGGRESSION, gps.speedOverride = defaults.aggression, defaults.speed
    defaults = nil
  end
  gps.setAutodrive(isOn)
  return true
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
