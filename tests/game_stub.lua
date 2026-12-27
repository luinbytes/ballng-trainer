-- Minimal fake of the BeamNG game engine Lua globals that menu.lua uses, for plain luajit.
--
--   local game = require('tests.game_stub')
--   game.install()          -- defines the globals, with one player vehicle (id 1)
--   game.addVehicle(id)     -- adds another active vehicle, returns it
--   game.player             -- the player vehicle; game.switchPlayer(id) changes it
--   game.log                -- ordered list of { name, args } for every recorded game call
--   game.find(name)         -- first recorded call with that name, or nil

require('table.clear')

local game = {}

local vec3mt = {}
vec3mt.__index = vec3mt
local function vec3(x, y, z)
  if type(x) == 'table' then return setmetatable({ x = x.x, y = x.y, z = x.z }, vec3mt) end
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, vec3mt)
end
vec3mt.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
vec3mt.__sub = function(a, b) return vec3(a.x - b.x, a.y - b.y, a.z - b.z) end
vec3mt.__mul = function(a, k) return vec3(a.x * k, a.y * k, a.z * k) end
vec3mt.__div = function(a, k) return vec3(a.x / k, a.y / k, a.z / k) end
vec3mt.__unm = function(a) return vec3(-a.x, -a.y, -a.z) end
function vec3mt:length() return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z) end
function vec3mt:cross(b) return vec3(self.y * b.z - self.z * b.y, self.z * b.x - self.x * b.z, self.x * b.y - self.y * b.x) end
function vec3mt:normalized() local l = self:length() + 1e-30 return vec3(self.x / l, self.y / l, self.z / l) end
function vec3mt:dot(b) return self.x * b.x + self.y * b.y + self.z * b.z end
function vec3mt:distance(b) return (self - vec3(b)):length() end
function vec3mt:z0() return vec3(self.x, self.y, 0) end
function vec3mt:set(x, y, z) if y == nil then self.x, self.y, self.z = x.x, x.y, x.z else self.x, self.y, self.z = x, y, z end end
function vec3mt:setScaled(k) self.x, self.y, self.z = self.x * k, self.y * k, self.z * k end
game.vec3 = vec3

local function record(name, ...) game.log[#game.log + 1] = { name = name, args = { ... } } end

local vehicleMt = {}
vehicleMt.__index = vehicleMt
function vehicleMt:getId() return self.id end
function vehicleMt:queueLuaCommand(cmd) self.queued[#self.queued + 1] = cmd end
function vehicleMt:getPosition() return vec3(self.pos) end
function vehicleMt:getPositionXYZ() return self.pos.x, self.pos.y, self.pos.z end
function vehicleMt:getVelocityXYZ() return self.vel.x, self.vel.y, self.vel.z end
function vehicleMt:getDirectionVector() return vec3(0, 1, 0) end
function vehicleMt:getDirectionVectorUp() return vec3(0, 0, 1) end
function vehicleMt:getRefNodeId() return 0 end
function vehicleMt:getSpawnWorldOOBB()
  local pos = self.pos
  return {
    getHalfExtents = function() return vec3(1, 2, 0.7) end,
    getCenter = function() return vec3(pos) end,
    getAxis = function(_, i) return i == 0 and vec3(1, 0, 0) or i == 1 and vec3(0, 1, 0) or vec3(0, 0, 1) end,
  }
end
function vehicleMt:setMeshAlpha(alpha, mesh) self.alpha = alpha self.alphaMesh = mesh end
function vehicleMt:applyClusterVelocityScaleAdd(...) record('applyClusterVelocityScaleAdd', self.id, ...) end

local function newVehicle(id)
  return setmetatable({ id = id, queued = {}, pos = vec3(0, 0, 0), vel = vec3(0, 0, 0),
    JBeam = 'pickup', partConfig = 'vehicles/pickup/d10.pc' }, vehicleMt)
end

function game.addVehicle(id)
  local veh = newVehicle(id)
  game.vehicles[#game.vehicles + 1] = veh
  return veh
end

function game.byId(id)
  for _, veh in ipairs(game.vehicles) do if veh.id == id then return veh end end
end

function game.switchPlayer(id) game.player = game.byId(id) end

function game.find(name)
  for _, entry in ipairs(game.log) do if entry.name == name then return entry end end
end

local function deepcopy(t)
  if type(t) ~= 'table' then return t end
  local c = {}
  for k, v in pairs(t) do c[k] = deepcopy(v) end
  return c
end

-- Serializes nested tables of booleans, numbers, and strings into a Lua literal.
local function serialize(t)
  if type(t) == 'string' then return string.format('%q', t) end
  if type(t) ~= 'table' then return tostring(t) end
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    local key = type(k) == 'number' and ('[' .. k .. ']') or k
    parts[#parts + 1] = key .. '=' .. serialize(t[k])
  end
  return '{' .. table.concat(parts, ',') .. '}'
end

function game.install()
  game.log, game.vehicles = {}, {}
  game.player = game.addVehicle(1)
  game.gravity, game.timeOfDay = -9.81, { time = 0 }
  game.keyboard = { devicetype = 'keyboard', name = 'Keyboard', bindings = {
    { control = 'shift f1', action = 'beamnglfun_toggleMenu', player = 0 },
    { control = 'pageup', action = 'beamnglfun_flyUp', player = 0 },
    { control = 'space', action = 'parkingbrake', player = 0 },
  } }

  _G.ffi = require('ffi')
  _G.vec3 = vec3
  _G.deepcopy = deepcopy
  _G.serialize = serialize
  _G.log = function() end
  _G.quatFromDir = function(dir, up) return { dir = dir, up = up } end
  -- Static raycasts hit nothing unless a case sets game.rayHit(origin, dir, dist) to return a distance.
  _G.castRayStatic = function(origin, dir, dist) return game.rayHit and game.rayHit(origin, dir, dist) or dist end
  _G.be = {
    getPlayerVehicleID = function() return game.player and game.player.id or -1 end,
    getSurfaceHeightBelow = function() return 0 end,
    getObjectCount = function() return #game.vehicles end,
  }
  _G.getPlayerVehicle = function() return game.player end
  _G.getObjectByID = function(id) return game.byId(id) end
  _G.activeVehiclesIterator = function()
    local i = 0
    return function()
      i = i + 1
      local veh = game.vehicles[i]
      if veh then return veh.id, veh end
    end
  end
  _G.map = {
    objects = {},
    findClosestRoad = function(pos) record('findClosestRoad', pos) return 'n1', 'n2', 3 end,
    getMap = function() return { nodes = { n1 = { pos = vec3(0, 0, 0) }, n2 = { pos = vec3(500, 0, 0) } } } end,
  }
  _G.ColorF = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end
  _G.ColorI = _G.ColorF
  _G.debugDrawer = {
    drawLine = function(_, a, b, color) record('drawLine', a, b, color) end,
    drawTextAdvanced = function(_, pos, text) record('drawText', pos, text) end,
  }
  -- Camera at (450, 10, 0) looking along +y with a 60 degree vertical field of view.
  _G.core_camera = {
    getPosition = function() return vec3(450, 10, 0) end,
    getForward = function() return vec3(0, 1, 0) end,
    getRight = function() return vec3(1, 0, 0) end,
    getUp = function() return vec3(0, 0, 1) end,
    getFovRad = function() return math.pi / 3 end,
    getActiveCamName = function() return game.cameraName end,
    setByName = function(player, name) game.cameraName = name record('setCamera', player, name) end,
  }
  _G.guihooks = { message = function(msg, ttl, category) record('message', msg, ttl, category) end }
  game.files = {}
  _G.FS = { fileExists = function(_, path) return game.files[path] == true end }
  _G.Engine = { Audio = { playOnce = function(channel, path) record('playOnce', channel, path) end } }
  _G.spawn = {
    safeTeleport = function(...) record('safeTeleport', ...) end,
    teleportToLastRoad = function(...) record('teleportToLastRoad', ...) end,
  }
  _G.commands = { dropPlayerAtCamera = function(...) record('dropPlayerAtCamera', ...) end }
  _G.sanitizeVehicleSpawnOptions = function(model, opt) return { model = model, config = opt.config } end
  _G.core_vehicles = {
    getModel = function(key)
      return { model = { key = key, Brand = 'Gavril', Name = 'D-Series' },
        configs = { d10 = { Name = 'D10' }, d15 = { Name = 'D15' } } }
    end,
    getModelList = function()
      return { models = { { key = 'pickup', Brand = 'Gavril', Name = 'D-Series' },
        { key = 'etk800', Brand = 'ETK', Name = '800 Series' } } }
    end,
    spawnNewVehicle = function(...) record('spawnNewVehicle', ...) end,
    replaceVehicle = function(...) record('replaceVehicle', ...) end,
    removeAllExceptCurrent = function(...) record('removeAllExceptCurrent', ...) end,
  }
  _G.core_environment = {
    getGravity = function() return game.gravity end,
    setGravity = function(g) game.gravity = g record('setGravity', g) end,
    getTimeOfDay = function() return game.timeOfDay end,
    setTimeOfDay = function(t) game.timeOfDay = t record('setTimeOfDay', t) end,
    getPrecipitation = function() return game.rain end,
    setPrecipitation = function(drops) game.rain = drops record('setPrecipitation', drops) end,
  }
  _G.simTimeAuthority = { get = function() return 1 end, set = function(s) record('setSimSpeed', s) end,
    setInstant = function(s) record('setSimSpeedInstant', s) end, togglePause = function() record('togglePause') end }
  _G.core_input_bindings = {
    bindings = { { devname = 'keyboard0', contents = game.keyboard } },
    saveBindingsToDisk = function(data) record('saveBindingsToDisk', data) end,
  }
  _G.core_jobsystem = { create = function(...) record('createJob', ...) end }
  _G.core_funstuff = setmetatable({}, { __index = function(_, k) return function() record('funstuff.' .. k) end end })
end

return game
