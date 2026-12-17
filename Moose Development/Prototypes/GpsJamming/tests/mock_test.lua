--- Offline test for GpsJamming_PoC.lua with mocked DCS and MOOSE functions.
-- Flat terrain at height 0, simple ballistic weapons without drag.
-- Run from the GpsJamming folder:  lua5.1 tests/mock_test.lua

local SCRIPT = arg and arg[1] or "GpsJamming_PoC.lua"

-------------------------------------------------------------------------------
-- Mocks
-------------------------------------------------------------------------------
local LOG, EXPLOSIONS, MESSAGES, MARKS, REMOVED_MARKS = {}, {}, {}, {}, {}
local NEXT_MARK = 1

env = { info = function(s) LOG[#LOG + 1] = s end }
coalition = { side = { NEUTRAL = 0, RED = 1, BLUE = 2 } }
Weapon = { GuidanceType = { INS = 1, IR = 2, RADAR_ACTIVE = 3, RADAR_SEMI_ACTIVE = 4, RADAR_PASSIVE = 5, TV = 6, LASER = 7, TELE = 8 } }

land = {
  getHeight = function(_) return 0 end,
  getIP = function(p, d, dist)
    if d.y >= 0 then return nil end
    local t = p.y / -d.y
    if t > dist then return nil end
    return { x = p.x + d.x * t, y = 0, z = p.z + d.z * t }
  end,
}

trigger = { action = {
  explosion = function(v, power) EXPLOSIONS[#EXPLOSIONS + 1] = { v = v, power = power } end,
  removeMark = function(id) REMOVED_MARKS[#REMOVED_MARKS + 1] = id end,
} }

-- Units: name -> { alive, vec3, side, name }
local UNITS = {}
local function mockUnit(u)
  return {
    IsAlive = function() return u.alive end,
    GetVec3 = function() return u.vec3 end,
    GetCoalition = function() return u.side end,
    GetName = function() return u.name end,
  }
end
UNIT = { FindByName = function(_, name) return UNITS[name] and mockUnit(UNITS[name]) or nil end }
STATIC = { FindByName = function() return nil end }

COORDINATE = { NewFromVec3 = function(_, v)
  return {
    MarkToAll = function(_, text) local id = NEXT_MARK; NEXT_MARK = NEXT_MARK + 1; MARKS[id] = text; return id end,
    CircleToAll = function(_, r) local id = NEXT_MARK; NEXT_MARK = NEXT_MARK + 1; MARKS[id] = "circle " .. r; return id end,
  }
end }

EVENTS = { Shot = "Shot" }
EVENTHANDLER = { New = function() return { HandleEvent = function() end } end }
SCHEDULER = { New = function() return {} end }

local CLIENTS = {}
SET_CLIENT = { New = function()
  local set = {}
  function set:FilterActive() return self end
  function set:FilterStart() return self end
  function set:ForEachClient(f) for _, u in ipairs(CLIENTS) do f(mockUnit(u)) end end
  return set
end }

MESSAGE = { New = function(_, text)
  return {
    ToClient = function(_, c) MESSAGES[#MESSAGES + 1] = { to = c:GetName(), text = text } end,
    ToCoalition = function(_, side) MESSAGES[#MESSAGES + 1] = { to = "coalition " .. side, text = text } end,
  }
end }

-- Weapons. Each has a trajectory function t -> pos, vel. Ground hit at y <= 0.
local SIM = {}   -- tracked WEAPON mocks
local function dcsWeapon(spec)
  local w = { spec = spec, exists = true }
  function w:getTypeName() return spec.type end
  function w:getDesc() return { guidance = spec.guidance, warhead = { explosiveMass = spec.explosive } } end
  function w:getCoalition() return spec.side end
  return w
end

WEAPON = { New = function(_, w)
  local o = { weapon = w, desc = w:getDesc(), typeName = w:getTypeName(), launcherName = "Test-1",
              dtTrack = 0.01, tracking = true, checks = 0 }
  function o:SetTimeStepTrack(dt) self.dtTrack = dt or 0.01; return self end
  function o:SetFuncTrack(f) self.trackFunc = f; return self end
  function o:StartTrack() SIM[#SIM + 1] = self; return self end
  function o:GetCoalition() return w.spec.side end
  function o:GetVec3() return self._pos end
  function o:GetVelocityVec3() return self._vel end
  function o:Destroy() w.exists = false end
  return o
end }

-- Run one tracked weapon the way WEAPON:_TrackWeapon does: call the callback while it exists,
-- keep going while tracking is true, next call after dtTrack.
local function run(o, maxTime)
  local t = 0.001
  while t < (maxTime or 600) do
    local pos, vel = o.weapon.spec.traj(t)
    if not o.weapon.exists then return "destroyed", t end
    if pos.y <= 0 then o.realImpact = pos; return "impact", t end
    o._pos, o._vel = pos, vel
    o.tracking = true
    o.checks = o.checks + 1
    o.trackFunc(o)
    if not o.tracking then return o.weapon.exists and "stopped" or "destroyed", t end
    t = t + o.dtTrack
  end
  return "timeout", t
end

-- Ballistic trajectory from release position and velocity, gravity only.
local function ballistic(p0, v0)
  return function(t)
    return { x = p0.x + v0.x * t, y = p0.y + v0.y * t - 4.905 * t * t, z = p0.z + v0.z * t },
           { x = v0.x, y = v0.y - 9.81 * t, z = v0.z }
  end
end

-- Ground impact of a ballistic trajectory.
local function ballisticImpact(p0, v0)
  local a, b, c = -4.905, v0.y, p0.y
  local t = (-b - math.sqrt(b * b - 4 * a * c)) / (2 * a)
  return { x = p0.x + v0.x * t, y = 0, z = p0.z + v0.z * t }
end

-------------------------------------------------------------------------------
-- Test helpers
-------------------------------------------------------------------------------
local passed, failed = 0, 0
local function check(cond, name)
  if cond then passed = passed + 1; print("  ok   " .. name)
  else failed = failed + 1; print("  FAIL " .. name) end
end

local function reset()
  for k in pairs(SIM) do SIM[k] = nil end
  for k in pairs(EXPLOSIONS) do EXPLOSIONS[k] = nil end
  for k in pairs(MESSAGES) do MESSAGES[k] = nil end
  for k in pairs(CLIENTS) do CLIENTS[k] = nil end
  for k in pairs(UNITS) do UNITS[k] = nil end
  for k in pairs(GPSJAM_POC.Jammers) do GPSJAM_POC.Jammers[k] = nil end
  for k in pairs(GPSJAM_POC.Pilots) do GPSJAM_POC.Pilots[k] = nil end
  for k in pairs(GPSJAM_POC.Stats) do GPSJAM_POC.Stats[k] = 0 end
  GPSJAM_POC.Config.AntiJamChance = 0.15
  GPSJAM_POC.Config.DudChance = 0
end

local function addJammer()
  UNITS["EW-1"] = { name = "EW-1", alive = true, vec3 = { x = 0, y = 0, z = 0 }, side = coalition.side.RED }
  GPSJAM_POC.AddJammer("EW-1", 40000, coalition.side.BLUE)
end

local function shoot(spec)
  GPSJAM_POC.EventHandler:OnEventShot({ weapon = dcsWeapon(spec) })
  return SIM[#SIM]
end

local function jdam(p0, v0)
  return { type = "GBU-31(V)1/B", guidance = Weapon.GuidanceType.INS, explosive = 429, side = coalition.side.BLUE,
           traj = ballistic(p0, v0) }
end

local function dist2D(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

-------------------------------------------------------------------------------
-- Load the script
-------------------------------------------------------------------------------
dofile(SCRIPT)
math.randomseed(42)
local G = GPSJAM_POC

print("Test 1: JDAM inside a jamming radius misses")
reset(); addJammer(); G.Config.AntiJamChance = 0
local p0, v0 = { x = 10000, y = 7600, z = 0 }, { x = 250, y = 0, z = 0 }
local o = shoot(jdam(p0, v0))
local result = run(o)
local truth = ballisticImpact(p0, v0)
check(result == "destroyed", "weapon destroyed before impact (" .. result .. ")")
check(#EXPLOSIONS == 1, "one replacement explosion")
local d = EXPLOSIONS[1] and dist2D(EXPLOSIONS[1].v, truth) or -1
check(d >= 15 and d <= 405, string.format("miss distance %.0f m within 20-400 m (+/-5 m)", d))
check(EXPLOSIONS[1] and EXPLOSIONS[1].power == 429, "explosion uses warhead explosive mass")
check(o.checks <= 60, string.format("checks for a ~39 s fall: %d", o.checks))

print("Test 2: JDAM far outside the radius is left alone")
reset(); addJammer()
p0 = { x = 100000, y = 7600, z = 0 }
o = shoot(jdam(p0, v0))
result = run(o)
check(result == "stopped", "tracking stopped, real weapon left to hit (" .. result .. ")")
check(#EXPLOSIONS == 0, "no replacement explosion")
check(o.checks <= 10, string.format("tracking stops early, checks: %d", o.checks))

print("Test 2b: JDAM released outside but falling into the radius is jammed")
reset(); addJammer(); G.Config.AntiJamChance = 0
p0 = { x = -45000, y = 7600, z = 0 }
o = shoot(jdam(p0, v0))
result = run(o)
check(result == "destroyed" and #EXPLOSIONS == 1, "replaced (" .. result .. ")")

print("Test 3: anti-jam receiver holds")
reset(); addJammer(); G.Config.AntiJamChance = 1
o = shoot(jdam({ x = 10000, y = 7600, z = 0 }, v0))
result = run(o)
check(result == "stopped" and o.checks == 1, "tracking stops after the first check")
check(#EXPLOSIONS == 0 and G.Stats.held == 1, "no explosion, counted as held")

print("Test 4: dead jammer has no effect")
reset(); addJammer(); UNITS["EW-1"].alive = false
o = shoot(jdam({ x = 10000, y = 7600, z = 0 }, v0))
check(o == nil, "weapon not tracked")

print("Test 5: non-GPS and excluded weapons are ignored")
reset(); addJammer()
p0 = { x = 10000, y = 7600, z = 0 }
o = shoot({ type = "AIM-9M", guidance = Weapon.GuidanceType.IR, side = coalition.side.BLUE, traj = ballistic(p0, v0) })
check(o == nil, "AIM-9M ignored")
o = shoot({ type = "GBU-54B", guidance = Weapon.GuidanceType.INS, side = coalition.side.BLUE, traj = ballistic(p0, v0) })
check(o == nil, "GBU-54 (laser JDAM) ignored")
o = shoot({ type = "GBU-38", guidance = nil, side = coalition.side.BLUE, explosive = 89, traj = ballistic(p0, v0) })
check(o ~= nil, "GBU-38 caught by type name when guidance is missing")
local n = #SIM
shoot({ type = "GBU-38", guidance = Weapon.GuidanceType.INS, side = coalition.side.RED, traj = ballistic(p0, v0) })
check(#SIM == n, "red weapon not affected by a jammer against blue")

print("Test 6: cruise missile is only replaced in its terminal dive")
reset(); addJammer(); G.Config.AntiJamChance = 0
local cruise = { type = "BGM-109B", guidance = Weapon.GuidanceType.INS, explosive = 450, side = coalition.side.BLUE }
cruise.traj = function(t)
  if t < 60 then return { x = -20000 + 240 * t, y = 50, z = 0 }, { x = 240, y = 0, z = 0 } end
  local dt = t - 60
  return { x = -20000 + 240 * 60 + 208 * dt, y = 50 - 120 * dt, z = 0 }, { x = 208, y = -120, z = 0 }
end
o = shoot(cruise)
result, t = run(o)
check(result == "destroyed" and t > 60, string.format("replaced at T=%.2f s, after the dive starts at 60 s", t))
check(o.checks <= 50, string.format("checks: %d", o.checks))

print("Test 7: pilot warnings and jammer loss")
reset(); addJammer()
CLIENTS[1] = { name = "Viper-1", alive = true, side = coalition.side.BLUE, vec3 = { x = 60000, y = 6000, z = 0 } }
G._Status()
check(#MESSAGES == 0, "no message outside the radius")
CLIENTS[1].vec3 = { x = 30000, y = 6000, z = 0 }
G._Status()
check(#MESSAGES == 1 and MESSAGES[1].text:find("DEGRADED"), "warned on entering")
G._Status()
check(#MESSAGES == 1, "not warned twice")
local mark = G.Jammers["EW-1"].markId
check(mark ~= nil, "jammer drawn on the F10 map")
UNITS["EW-1"].alive = false
G._Status()
local texts = {}
for _, m in ipairs(MESSAGES) do texts[#texts + 1] = m.text end
local all = table.concat(texts, " | ")
check(all:find("jammer destroyed") ~= nil, "coalition told the jammer is down")
check(all:find("restored") ~= nil, "pilot told GPS is restored")
check(REMOVED_MARKS[#REMOVED_MARKS] == mark, "circle removed")

print("Test 8: 36 JDAMs at once")
reset(); addJammer(); G.Config.AntiJamChance = 0.15
local total = 0
for i = 1, 36 do
  local o2 = shoot(jdam({ x = 5000 + i * 200, y = 7600, z = i * 50 }, { x = 250, y = 0, z = 0 }))
  run(o2)
  total = total + o2.checks
end
check(G.Stats.held + G.Stats.degraded + G.Stats.lost == 36, "every bomb got a fate")
check(G.Stats.replaced == G.Stats.degraded + G.Stats.lost, "every jammed bomb was replaced")
print(string.format("  info 36 bombs: %d checks in total (held %d, degraded %d, lost %d)", total, G.Stats.held,
  G.Stats.degraded, G.Stats.lost))
print(string.format("  info at the MOOSE default of 0.01 s the same falls would take about %d checks", 36 * 3900))

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
