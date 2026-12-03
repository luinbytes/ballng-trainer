-- Run from the repo root: luajit tests/earth_spec.lua
package.path = './?.lua;./mod/lua/?.lua;' .. package.path

local EARTH_MODULE = 'ge/extensions/beamnglfun/earth'

local failures = 0
local function eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end

-- Fake BeamNG.Earth: the API extension global and the gps module, shaped like api.lua 1.8 and gps.lua.
local function installFakeEarth()
  local fake = { isInWorld = true, major = 1, isAutodriving = false, retries = 0 }
  _G.beamngEarth_api = {
    version = function() return fake.major, 8 end,
    has = function(name) return name == 'gpsRoute' end,
    inWorld = function() return fake.isInWorld end,
  }
  fake.gps = {}
  function fake.gps.setAutodrive(isOn) fake.isAutodriving = isOn return isOn end
  function fake.gps.autodrive() return fake.isAutodriving end
  -- gps.lua aiCommand(ids, aggression, brake) returns vehicle Lua that drives the path ids.
  function fake.gps.aiCommand(ids, aggression, brake)
    return string.format('drive(%s, %s, %s)', ids and table.concat(ids, ',') or 'nil', tostring(aggression), tostring(brake))
  end
  package.loaded['beamngEarth/gps'] = fake.gps
  return fake
end

local function case(name, fn)
  _G.beamngEarth_api = nil
  package.loaded['beamngEarth/gps'], package.loaded['beamngEarth/places'], package.loaded[EARTH_MODULE] = nil, nil, nil
  local ok, err = pcall(fn, require(EARTH_MODULE))
  if ok then print('PASS ' .. name) else failures = failures + 1 print('FAIL ' .. name .. ': ' .. tostring(err)) end
end

case('without BeamNG.Earth every call reports it unavailable', function(earth)
  eq(earth.api(), nil, 'api')
  eq(earth.hasAutodrive(), false, 'hasAutodrive')
  eq(earth.isAutodriving(), false, 'isAutodriving')
  eq(earth.setAutodrive(true), false, 'setAutodrive')
  eq(earth.overridePaths(function() return 'x' end), false, 'overridePaths')
  earth.restorePaths()
end)

case('the API is used only in its level and only with major version 1', function(earth)
  local fake = installFakeEarth()
  eq(earth.api(), _G.beamngEarth_api, 'in world')
  fake.isInWorld = false
  eq(earth.api(), nil, 'outside the level')
  fake.isInWorld, fake.major = true, 2
  eq(earth.api(), nil, 'unknown major version')
end)

case('autodrive switches through the gps module', function(earth)
  local fake = installFakeEarth()
  eq(earth.hasAutodrive(), true, 'hasAutodrive')
  eq(earth.setAutodrive(true), true, 'on')
  eq(fake.isAutodriving, true, 'autodrive on')
  eq(earth.isAutodriving(), true, 'isAutodriving')
  earth.setAutodrive(false)
  eq(earth.isAutodriving(), false, 'autodrive off')
end)

case('turning on an autodrive that is already on restarts it, so Earth sends its path again', function(earth)
  local fake = installFakeEarth()
  local calls = {}
  local set = fake.gps.setAutodrive
  function fake.gps.setAutodrive(isOn) calls[#calls + 1] = isOn return set(isOn) end
  earth.setAutodrive(true)
  earth.setAutodrive(true)
  eq(table.concat({tostring(calls[1]), tostring(calls[2]), tostring(calls[3])}, ','), 'true,false,true', 'calls')
  eq(fake.isAutodriving, true, 'on at the end')
end)

case('overridePaths appends the suffix to path commands, wraps once, and restorePaths undoes it', function(earth)
  local fake = installFakeEarth()
  local original = fake.gps.aiCommand
  eq(earth.overridePaths(function(ids) return 'settings(' .. ids[#ids] .. ')' end), true, 'override')
  eq(fake.gps.aiCommand({ 'a', 'b' }), 'drive(a,b, nil, nil) settings(b)', 'path command')
  eq(fake.gps.aiCommand(nil, nil, true), 'drive(nil, nil, true)', 'a brake command gets no suffix')
  local wrapper = fake.gps.aiCommand
  earth.overridePaths(function() return nil end)
  eq(fake.gps.aiCommand, wrapper, 'a second override reuses the wrapper')
  eq(fake.gps.aiCommand({ 'c' }), 'drive(c, nil, nil)', 'a nil suffix leaves the command alone')
  earth.restorePaths()
  eq(fake.gps.aiCommand, original, 'restored')
  eq(fake.gps.beamnglfunOriginalAiCommand, nil, 'no leftover fields')
end)

case('coordinates parse as decimal degrees without the BeamNG.Earth parser', function(earth)
  local lat, lon = earth.parseCoordinates('36.5785, -118.2923')
  eq(lat, 36.5785, 'lat') eq(lon, -118.2923, 'lon')
  lat, lon = earth.parseCoordinates(' -33.8688 151.2093 ')
  eq(lat, -33.8688, 'space separated lat') eq(lon, 151.2093, 'space separated lon')
  local bad, reason = earth.parseCoordinates('95, 10')
  eq(bad, nil, 'latitude out of range') eq(reason, 'not a latitude, longitude', 'reason')
  eq(earth.parseCoordinates('Helsinki'), nil, 'a name is not coordinates')
end)

case('the BeamNG.Earth parser is preferred when loaded', function(earth)
  package.loaded['beamngEarth/places'] = { parseLatLon = function(text) return 1, 2, text end }
  local lat, lon = earth.parseCoordinates('36 34 42 N 118 17 32 W')
  eq(lat, 1, 'lat') eq(lon, 2, 'lon')
end)

case('the GPS state reads as one status line', function(earth)
  eq(earth.describeGps(nil), 'no destination')
  eq(earth.describeGps({ planning = true }), 'planning the route')
  eq(earth.describeGps({ name = 'Home' }), 'Home')
  eq(earth.describeGps({ remaining = 12500, eta = 600 }), '12.5 km left, 10 min')
end)

if failures > 0 then os.exit(1) end
