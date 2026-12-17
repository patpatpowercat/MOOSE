--- GPS jamming proof of concept for DCS World, built on MOOSE.
--
-- What it does:
--   * Jammers are units or statics placed in the mission. Each one denies GPS to one coalition within a radius.
--   * GPS-guided weapons (JDAM, JSOW, JASSM, Tomahawk, ...) released by that coalition are tracked.
--     When one flies inside an active jamming radius, its fate is rolled once:
--       held     - anti-jam receiver copes, the weapon is left alone
--       degraded - INS only, the impact is moved 20-60 m
--       lost     - guidance lost, the impact is moved 100-400 m
--     Just before impact the weapon is destroyed and an explosion of its warhead size is set off at the miss point.
--   * Pilots of the jammed coalition get a message when they enter or leave a jamming radius.
--   * Jammers can be drawn on the F10 map, and their circle is removed when they are destroyed.
--
-- What it cannot do: DCS gives scripts no access to aircraft GPS receivers, so avionics and navigation are not affected.
--
-- Usage: load MOOSE first, then this file (DO SCRIPT FILE), then add jammers, e.g.
--   GPSJAM_POC.AddJammer("EW-1", 40000, coalition.side.BLUE)
--
-- Lua 5.1, as used by the DCS mission scripting environment.

GPSJAM_POC = GPSJAM_POC or {}
local G = GPSJAM_POC

G.Version = "0.2.0"

--- Settings. Change them after loading this file and before the first shot, e.g. GPSJAM_POC.Config.Debug = true
G.Config = {
  Debug            = false,         -- F10 marks for intended and actual impact points, plus extra log lines.
  AntiJamChance    = 0.15,          -- Chance a jammed weapon still guides normally.
  DegradedMiss     = { 20, 60 },    -- Miss distance range in meters when guidance falls back to INS.
  LostMiss         = { 100, 400 },  -- Miss distance range in meters when guidance is lost.
  DudChance        = 0.0,           -- Chance a "lost" weapon does not explode at all.
  ReplaceTime      = 0.3,           -- Replace the impact when predicted time to impact is below this (seconds).
  DtFirst          = 1.0,           -- Seconds between release and the second check.
  DtMin            = 0.05,          -- Shortest time between checks (seconds).
  DtMax            = 2.0,           -- Longest time between checks (seconds).
  DtFraction       = 0.2,           -- Next check after this fraction of the predicted time to impact.
  LookAhead        = 20000,         -- Meters along the flight path searched for the ground.
  DefaultExplosive = 200,           -- Explosion power used when a weapon's warhead data is missing.
  WarnPilots       = true,          -- Tell pilots when they enter or leave a jamming radius.
  StatusInterval   = 5,             -- Seconds between pilot and jammer status checks.
  DrawJammers      = true,          -- Draw jamming circles on the F10 map for the jammed coalition.
  DrawMoveUpdate   = 1000,          -- Redraw a circle when its jammer has moved this many meters.
  AnnounceJammerDown = true,        -- Tell the jammed coalition when a jammer is destroyed.

  -- Weapon type names containing one of these strings count as GPS guided, in addition to
  -- weapons whose DCS descriptor reports INS guidance.
  GpsTypes = { "GBU-31", "GBU-32", "GBU-38", "GBU-39", "AGM-154", "AGM-158", "BGM-109", "AGM-84E", "AGM-84H" },

  -- Weapon type names containing one of these are never treated as GPS guided.
  -- GBU-54 (laser JDAM) is excluded so that lasing the target still works under jamming.
  ExcludeTypes = { "GBU-54" },
}

--- Running state.
G.Jammers = {}   -- name -> jammer record
G.Pilots  = {}   -- unit name -> name of the jammer the pilot was last warned about (or nil)
G.Stats   = { tracked = 0, held = 0, degraded = 0, lost = 0, duds = 0, replaced = 0, checks = 0 }

local function log(fmt, ...)
  env.info("[GPSJAM] " .. string.format(fmt, ...))
end

local function debug(fmt, ...)
  if G.Config.Debug then log(fmt, ...) end
end

local function dist2D(a, b)
  local dx, dz = a.x - b.x, a.z - b.z
  return math.sqrt(dx * dx + dz * dz)
end

local function dist3D(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function containsAny(text, list)
  for _, s in ipairs(list) do
    if string.find(text, s, 1, true) then return true end
  end
  return false
end

local function randomRange(r)
  return r[1] + math.random() * (r[2] - r[1])
end

-------------------------------------------------------------------------------
-- Jammers
-------------------------------------------------------------------------------

--- Add a jammer.
-- @param #string Name Name of the unit or static that carries the jammer.
-- @param #number Radius Jamming radius in meters.
-- @param #number JammedSide Coalition whose GPS is denied, e.g. coalition.side.BLUE.
-- @return #table The jammer record.
function G.AddJammer(Name, Radius, JammedSide)
  local j = { name = Name, radius = Radius, side = JammedSide, alive = nil, markId = nil, drawnVec3 = nil }
  G.Jammers[Name] = j
  log("Jammer %s added, radius %d m, jams coalition %d", Name, Radius, JammedSide)
  return j
end

--- Remove a jammer, e.g. to switch it off from a trigger.
function G.RemoveJammer(Name)
  local j = G.Jammers[Name]
  if j and j.markId then trigger.action.removeMark(j.markId) end
  G.Jammers[Name] = nil
end

--- Position of a jammer, or nil when it is dead or not spawned yet.
-- Looked up every time, so late activated and respawned carriers work.
local function jammerVec3(j)
  local unit = UNIT:FindByName(j.name)
  if unit and unit:IsAlive() then return unit:GetVec3() end
  local static = STATIC:FindByName(j.name, false)
  if static and static:IsAlive() then return static:GetVec3() end
  return nil
end

--- True when at least one jammer currently denies GPS to this coalition.
function G.AnyActive(Side)
  for _, j in pairs(G.Jammers) do
    if j.side == Side and jammerVec3(j) then return true end
  end
  return false
end

--- Jamming strength at a position for a coalition: 0 outside all radii, up to 1 at a jammer.
-- @return #number Strength.
-- @return #string Name of the strongest jammer, or nil.
function G.JamStrength(Vec3, Side)
  local best, bestName = 0, nil
  for name, j in pairs(G.Jammers) do
    if j.side == Side then
      local jv = jammerVec3(j)
      if jv then
        local d = dist2D(jv, Vec3)
        if d < j.radius then
          local s = 1 - d / j.radius
          if s > best then best, bestName = s, name end
        end
      end
    end
  end
  return best, bestName
end

-------------------------------------------------------------------------------
-- Weapons
-------------------------------------------------------------------------------

--- True when a DCS weapon object counts as GPS guided.
function G.IsGpsWeapon(DcsWeapon)
  local typeName = DcsWeapon:getTypeName() or ""
  if containsAny(typeName, G.Config.ExcludeTypes) then return false end
  local desc = DcsWeapon:getDesc() or {}
  if desc.guidance == Weapon.GuidanceType.INS then return true end
  return containsAny(typeName, G.Config.GpsTypes)
end

--- True when the straight path from Vec3 A to B passes within the radius of an active jammer against Side.
-- Used to stop tracking weapons that cannot reach any jamming radius before impact.
-- A weapon that turns hard after this check (e.g. a glide weapon routing to an offset target) could be missed.
function G.PathMayEnter(A, B, Side)
  for _, j in pairs(G.Jammers) do
    if j.side == Side then
      local c = jammerVec3(j)
      if c then
        local dx, dz = B.x - A.x, B.z - A.z
        local len2 = dx * dx + dz * dz
        local t = 0
        if len2 > 0 then t = math.max(0, math.min(1, ((c.x - A.x) * dx + (c.z - A.z) * dz) / len2)) end
        local p = { x = A.x + t * dx, z = A.z + t * dz }
        if dist2D(p, c) < j.radius then return true end
      end
    end
  end
  return false
end

--- Roll the fate of a weapon that entered a jamming radius.
-- @return #string "held", "degraded" or "lost".
-- @return #number Miss distance in meters (0 when held).
function G.RollFate(Strength)
  if math.random() < G.Config.AntiJamChance then return "held", 0 end
  if math.random() < Strength then return "lost", randomRange(G.Config.LostMiss) end
  return "degraded", randomRange(G.Config.DegradedMiss)
end

--- Predict where and when the weapon meets the ground along its current velocity.
-- @return DCS#Vec3 Impact point or nil.
-- @return #number Seconds to impact, or nil.
local function predictImpact(wpn, pos, vel)
  local speed = math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
  if speed < 1 then return nil, nil end
  local dir = { x = vel.x / speed, y = vel.y / speed, z = vel.z / speed }
  local ip = land.getIP(pos, dir, G.Config.LookAhead)
  if not ip then return nil, nil end
  return ip, dist3D(pos, ip) / speed
end

--- Destroy the weapon and set off its explosion at the miss point.
local function replaceImpact(wpn, ip)
  local heading = math.random() * 360
  local a = math.rad(heading)
  local x = ip.x + wpn.gpsjamMiss * math.cos(a)
  local z = ip.z + wpn.gpsjamMiss * math.sin(a)
  local miss = { x = x, y = land.getHeight({ x = x, y = z }), z = z }

  local warhead = wpn.desc and wpn.desc.warhead
  local power = (warhead and warhead.explosiveMass) or G.Config.DefaultExplosive

  wpn:Destroy()
  wpn.tracking = false
  G.Stats.replaced = G.Stats.replaced + 1

  local dud = wpn.gpsjamFate == "lost" and math.random() < G.Config.DudChance
  if dud then
    G.Stats.duds = G.Stats.duds + 1
  else
    trigger.action.explosion(miss, power)
  end

  log("%s from %s %s: moved %.0f m, power %.1f%s", wpn.typeName or "?", wpn.launcherName or "?",
      wpn.gpsjamFate, wpn.gpsjamMiss, power, dud and " (dud)" or "")

  if G.Config.Debug then
    COORDINATE:NewFromVec3(ip):MarkToAll(string.format("GPSJAM intended impact\n%s", wpn.typeName or "?"))
    COORDINATE:NewFromVec3(miss):MarkToAll(string.format("GPSJAM actual impact (%s, %.0f m)%s",
      wpn.gpsjamFate, wpn.gpsjamMiss, dud and " dud" or ""))
  end
end

--- Track callback, called by MOOSE WEAPON on every check. Sets its own next check interval.
function G._OnTrack(wpn)
  G.Stats.checks = G.Stats.checks + 1

  local pos = wpn:GetVec3()
  local vel = wpn:GetVelocityVec3()
  local side = wpn:GetCoalition()

  -- Roll the fate once, the first time the weapon is inside a jamming radius.
  if not wpn.gpsjamFate then
    local strength, jammer = G.JamStrength(pos, side)
    if strength > 0 then
      wpn.gpsjamFate, wpn.gpsjamMiss = G.RollFate(strength)
      G.Stats[wpn.gpsjamFate] = G.Stats[wpn.gpsjamFate] + 1
      debug("%s entered %s (strength %.2f): %s", wpn.typeName or "?", jammer, strength, wpn.gpsjamFate)
    elseif not G.AnyActive(side) then
      -- No jammer left that can affect this weapon.
      wpn.tracking = false   -- WEAPON stops its scheduler when this is false after the callback.
      return
    end
  end

  if wpn.gpsjamFate == "held" then
    wpn.tracking = false
    return
  end

  local ip, tti = predictImpact(wpn, pos, vel)

  -- Not jammed yet and its path to the ground misses every jamming radius: stop tracking.
  if not wpn.gpsjamFate and ip and not G.PathMayEnter(pos, ip, side) then
    wpn.tracking = false
    return
  end

  if wpn.gpsjamFate and ip and tti <= G.Config.ReplaceTime then
    replaceImpact(wpn, ip)
    return
  end

  -- Adaptive interval: slow while far from the ground, fast near impact.
  -- WEAPON reads dtTrack after every callback, so this sets the next interval.
  local dt = G.Config.DtMax
  if tti then
    dt = math.max(G.Config.DtMin, math.min(G.Config.DtMax, (tti - G.Config.ReplaceTime) * G.Config.DtFraction))
  end
  wpn.dtTrack = dt
end

-------------------------------------------------------------------------------
-- Events and status loop
-------------------------------------------------------------------------------

G.EventHandler = EVENTHANDLER:New()
G.EventHandler:HandleEvent(EVENTS.Shot)

function G.EventHandler:OnEventShot(EventData)
  local w = EventData.weapon
  if not w then return end
  local ok, isGps = pcall(G.IsGpsWeapon, w)
  if not (ok and isGps) then return end
  if not G.AnyActive(w:getCoalition()) then return end

  G.Stats.tracked = G.Stats.tracked + 1
  WEAPON:New(w):SetTimeStepTrack(G.Config.DtFirst):SetFuncTrack(G._OnTrack):StartTrack()
end

local function drawJammer(j, vec3)
  if j.markId then trigger.action.removeMark(j.markId) end
  j.markId = COORDINATE:NewFromVec3(vec3):CircleToAll(j.radius, j.side, { 1, 0.5, 0 }, 0.8, { 1, 0.5, 0 }, 0.1, 2, true,
    "GPS jamming")
  j.drawnVec3 = vec3
end

--- Status check: jammer alive changes, F10 circles and pilot warnings.
function G._Status()
  for name, j in pairs(G.Jammers) do
    local vec3 = jammerVec3(j)
    local alive = vec3 ~= nil

    if j.alive and not alive then
      log("Jammer %s is down", name)
      if j.markId then trigger.action.removeMark(j.markId); j.markId = nil end
      if G.Config.AnnounceJammerDown then
        MESSAGE:New("GPS jammer destroyed. GPS restored in that area.", 15, "GPS"):ToCoalition(j.side)
      end
    end

    if alive and G.Config.DrawJammers then
      if not j.drawnVec3 or dist2D(j.drawnVec3, vec3) > G.Config.DrawMoveUpdate then
        drawJammer(j, vec3)
      end
    end

    j.alive = alive
  end

  if G.Config.WarnPilots then
    G.Clients:ForEachClient(function(client)
      if not client:IsAlive() then return end
      local unitName = client:GetName()
      local _, jammer = G.JamStrength(client:GetVec3(), client:GetCoalition())
      local was = G.Pilots[unitName]
      if jammer and not was then
        MESSAGE:New("GPS DEGRADED. Jamming detected, expect INS-only accuracy from GPS weapons.", 10, "GPS"):ToClient(client)
      elseif was and not jammer then
        MESSAGE:New("GPS signal restored.", 10, "GPS"):ToClient(client)
      end
      G.Pilots[unitName] = jammer
    end)
  end
end

G.Clients = SET_CLIENT:New():FilterActive():FilterStart()
G.Scheduler = SCHEDULER:New(nil, G._Status, {}, 1, G.Config.StatusInterval)

--- Log the counters, e.g. from a trigger or the debugger.
function G.LogStats()
  local s = G.Stats
  log("tracked %d, held %d, degraded %d, lost %d, replaced %d, duds %d, checks %d",
      s.tracked, s.held, s.degraded, s.lost, s.replaced, s.duds, s.checks)
end

log("GPS jamming proof of concept v%s loaded", G.Version)
