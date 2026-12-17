--[[
===============================================================================================
  KOLA QRA - Peacetime intercept training for the DCS Kola map
===============================================================================================

  Russian long-range probe flights (Tu-95MS, Tu-142, Il-38, with optional Su-33 or MiG-31
  escort) come out of the Kola peninsula and fly along the Norwegian coast in international
  airspace. Blue players launch Quick Reaction Alert (QRA), get vectored by a GCI controller,
  intercept, identify and escort the probe. After the players hold a close escort position for
  a set time, the probe turns back toward Kola and is escorted out until it reaches the handoff
  line. Each phase is scored.

  REQUIREMENTS
  - A recent MOOSE (Moose.lua loaded with a DO SCRIPT FILE trigger at mission start, before
    this file). Uses SPAWN, GROUP, UNIT, COORDINATE, ZONE_POLYGON, SET_CLIENT, MENU_GROUP,
    MENU_GROUP_COMMAND, MESSAGE, TIMER, EVENTHANDLER, MSRS and MSRSQUEUE.
  - Optional: SRS with a working Moose_MSRS.lua config (or set QRA.Config.GCI.SRSPath).

  MISSION EDITOR SETUP
  1. Red probe templates: one LATE ACTIVATED group per type, coalition RED (Russia).
     Default names: QRA_TU95, QRA_TU142, QRA_IL38.
     First waypoint "Turning point" in the air (for air start). Routes are replaced by the
     script, so the template route does not matter. Liveries and payloads are up to you
     (no weapons is fine).
  2. Red escort templates (optional): QRA_ESC_SU33, QRA_ESC_MIG31. Same rules.
  3. Blue player slots: any Blue aircraft with Client or Player skill. The script finds them
     on its own. QRA bases on Kola: Bodo and Evenes (Norwegian QRA moved to Evenes in 2022).
  4. Optional airspace polygons (draw them as ME polygon zones, or as a group's waypoints):
       ZONE_NOR_12NM   Norwegian territorial airspace (12 nm from the baseline)
       ZONE_NOR_ADIZ   Norwegian ADIZ
       ZONE_RUS_12NM   Russian territorial airspace (players get a warning and a penalty)
     If a zone is missing, the script falls back to "distance from a rough coastline polyline"
     (see QRA.Config.Airspace). The fallback is good enough for training, not for navigation.
  5. Load this file with a DO SCRIPT FILE trigger after Moose.lua.

  F10 MENU (per Blue player group)
    QRA > Launch QRA (scramble)
          Request vector
          Report visual ID > Bear-H / Bear-F / May / Flanker-D / Foxhound
          Status and score
          Scoreboard
          Admin > (only if QRA.Config.AdminMenu = true)

  PHASES AND SCORING (per player group)
    SCRAMBLE    "Launch QRA" pressed. Score: time to wheels-up.
    VECTOR      GCI gives picture calls (BRAA) until the flight closes on the track.
    INTERCEPT   Within InterceptRangeNM. Score: stern conversion > beam > nose-on.
    ID          Report the type through F10. Score: correct / wrong ID.
    ESCORT      Hold a close escort position off the wing for RequiredMinutes.
                A normal probe then turns back to Kola. An aggressive one ignores you.
    ESCORT_OUT  Stay within ShadowMaxRangeNM until the probe passes the handoff line.
    SHADOW      (aggressive probe) Stay with it until it leaves the area.
    Penalties   Closer than UnsafeRangeM, crossing the bomber's nose, entering Russian
                territorial airspace, firing on a non-hostile aircraft.

  All settings are in QRA.Config below. Everything else should not need changing.
===============================================================================================
]]

QRA = QRA or {}

-----------------------------------------------------------------------------------------------
-- CONFIGURATION
-----------------------------------------------------------------------------------------------
QRA.Config = {

  Debug = false,                 -- true: extra messages and dcs.log output, draws routes on F10 map
  AdminMenu = true,              -- true: F10 Admin submenu (spawn now, aggressive, despawn all)

  -- ===== Probe types =====
  -- template : late activated Red group name in the ME
  -- name     : type shown in messages
  -- nato     : NATO reporting name, used for the visual ID check
  -- weight   : relative chance to be picked
  ProbeTemplates = {
    { template = "QRA_TU95",  name = "Tu-95MS", nato = "Bear-H", weight = 4 },
    { template = "QRA_TU142", name = "Tu-142",  nato = "Bear-F", weight = 3 },
    { template = "QRA_IL38",  name = "Il-38",   nato = "May",    weight = 2 },
  },

  -- ===== Fighter escort for the probe (optional) =====
  EscortTemplates = {
    { template = "QRA_ESC_SU33",  name = "Su-33",  nato = "Flanker-D", weight = 1 },
    { template = "QRA_ESC_MIG31", name = "MiG-31", nato = "Foxhound",  weight = 1 },
  },
  EscortChance = 0.35,           -- 0..1 chance a probe brings an escort
  EscortOffset = { x = -300, y = 60, z = 400 },  -- metres from the probe: x fwd(-aft), y up, z right

  -- ===== Aggressive variant =====
  -- The probe ignores escort signals (does not turn back) and a Red escort flies close,
  -- unsafe intercepts on the Blue players (still weapons hold). DCS AI cannot really fly an
  -- unsafe intercept, so this is approximated with a tight Follow task on the player group.
  AggressiveChance = 0.0,        -- 0..1 chance a scheduled probe is aggressive
  AggressiveEscortOffset = { x = -60, y = 15, z = 90 },  -- how close the Red fighter sits on the player
  AggressiveRetargetSeconds = 60,

  -- ===== Spawning and limits =====
  MaxActiveProbes = 1,           -- probes alive at the same time
  MaxUnitsPerTemplate = 4,       -- SPAWN:InitLimit alive units per template
  ScheduleEnabled = true,        -- false: probes only on demand (Launch QRA or Admin)
  FirstProbeDelay = { 5 * 60, 10 * 60 },   -- seconds after mission start (random between)
  ProbeInterval   = { 25 * 60, 50 * 60 },  -- seconds between a probe ending and the next one
  AllowOnDemand = true,          -- "Launch QRA" spawns a probe at once if none is active
  MaxProbeLifetime = 3 * 3600,   -- seconds, safety net cleanup
  StartMode = "AIR",             -- "AIR": spawn over the Barents Sea. "TAKEOFF": from a Kola airbase
  TakeoffBases = { AIRBASE.Kola.Olenya, AIRBASE.Kola.Severomorsk_1 },
  CruiseAltFt = { 22000, 33000 },
  CruiseSpeedKts = 330,          -- ground speed target (waypoint speed)
  RouteJitterNM = 8,             -- random shift of each route point
  ExitRadiusNM = 8,              -- despawn when this close to the last point of a route

  -- ===== Routes (lat, lon in decimal degrees) =====
  -- Outbound routes: the first point is the spawn point, the last point is the map edge exit.
  -- All points stay in international airspace (well outside 12 nm). CHECK THEM ON YOUR F10 MAP:
  -- the Kola map edges are approximate here.
  Routes = {
    { name = "Norwegian Sea", weight = 3, points = {
        { 70.10, 35.20 },        -- Barents Sea, north of Murmansk (spawn)
        { 71.20, 31.00 },        -- north of Vardo
        { 71.85, 25.80 },        -- north of Nordkapp
        { 71.30, 19.50 },        -- off Troms
        { 69.90, 13.80 },        -- west of Andoya
        { 68.20, 10.50 },        -- west of Lofoten
        { 66.80,  8.80 },        -- map edge, Norwegian Sea (exit)
    } },
    { name = "Barents and Nordkapp", weight = 2, points = {
        { 70.30, 36.00 },
        { 71.60, 31.50 },
        { 72.10, 26.00 },
        { 71.70, 21.00 },
        { 71.00, 16.50 },
        { 70.20, 12.00 },        -- exit north-west
    } },
  },
  -- Return route to Kola, west to east. After the turn-back the probe joins the first point
  -- that is east of it and flies to the last point, where it despawns.
  ReturnRoute = {
    { 69.60, 11.50 },
    { 70.80, 16.00 },
    { 71.60, 21.00 },
    { 71.90, 26.00 },
    { 71.30, 31.00 },
    { 70.40, 36.50 },            -- despawn point east of the Kola Bay (Red side)
  },
  HandoffLonE = 28.0,            -- escort-out ends when the inbound probe is east of this longitude

  -- ===== Intercept and escort geometry =====
  InterceptRangeNM = 3.0,        -- closer than this = intercept phase complete
  IDRangeNM = 1.0,               -- must be this close for a visual ID report to count
  Escort = {
    MinRangeNM = 0.10,           -- ~185 m
    MaxRangeNM = 1.0,
    MinOffNoseDeg = 30,          -- player position measured from the bomber's nose
    MaxOffNoseDeg = 150,         -- 30..150 = off the left or right wing
    MaxAltDiffFt = 1000,
    RequiredMinutes = 3,
    GraceSeconds = 45,           -- time allowed out of position before the timer resets
  },
  ShadowMaxRangeNM = 10,         -- escort-out / shadow: stay at least this close
  UnsafeRangeM = 120,            -- closer than this to the probe = unsafe
  NoseCrossRangeNM = 0.8,        -- in front of the bomber and this close = cutting across its nose
  NoseCrossOffNoseDeg = 25,
  PenaltyCooldown = 60,          -- seconds between repeated penalties of the same kind

  -- ===== Scramble =====
  ScrambleTargetMinutes = 15,    -- wheels-up within this = full points (NATO QRA standard is 15)

  -- ===== Points =====
  Points = {
    ScrambleOnTime = 20,  ScrambleLate = 5,
    InterceptStern = 20,  InterceptBeam = 12,  InterceptNose = 5,
    CorrectID = 15,       WrongID = -5,
    EscortHeld = 30,
    EscortOut = 25,       EscortOutLost = 5,
    ShadowAggressive = 35,
    ViolationWitnessed = 10,
    Unsafe = -15,         NoseCross = -10,
    RussianAirspace = -25,
    FiredOnProbe = -200,
  },

  -- ===== Airspace =====
  Airspace = {
    Zone12NM = "ZONE_NOR_12NM",
    ZoneADIZ = "ZONE_NOR_ADIZ",
    ZoneRus12NM = "ZONE_RUS_12NM",
    -- Fallback if the zones are missing: distance to these rough coastlines.
    TerritorialNM = 12,
    ADIZFallbackNM = 80,          -- rough; draw ZONE_NOR_ADIZ for the real shape
    NorwayCoast = {              -- outer coast / baseline, south to east (approximate)
      { 65.00, 11.00 }, { 66.40, 11.90 }, { 67.50, 12.05 }, { 68.15, 13.40 },
      { 68.80, 14.60 }, { 69.33, 16.13 }, { 69.70, 17.30 }, { 70.10, 18.70 },
      { 70.35, 19.90 }, { 70.70, 21.90 }, { 71.00, 24.00 }, { 71.17, 25.78 },
      { 71.13, 27.65 }, { 70.70, 29.80 }, { 70.37, 31.10 }, { 69.80, 30.82 },
    },
    RussiaCoast = {
      { 69.80, 30.82 }, { 69.95, 31.90 }, { 69.45, 33.60 }, { 69.20, 35.20 },
      { 68.90, 36.90 }, { 68.50, 38.50 }, { 68.10, 39.80 },
    },
  },
  AlertOnNewTrack = true,        -- CRC broadcast to Blue when a probe spawns
  AlertOnADIZEntry = true,       -- CRC broadcast when a probe enters the ADIZ

  -- ===== GCI / AWACS =====
  GCI = {
    Callsign = "Polar",          -- controller callsign
    PictureInterval = 90,        -- seconds between automatic picture calls in the VECTOR phase
    Magnetic = true,             -- bearings magnetic (Kola declination is large, ~+15 deg)
    MessageDuration = 15,
    UseSRS = false,              -- true: also speak calls on SRS
    SRSPath = nil,               -- nil: use Moose_MSRS.lua config, else path to SRS ExternalAudio
    Frequency = 251.0,
    Modulation = radio.modulation.AM,
    Culture = "en-GB",
    Gender = "female",
    Voice = nil,
  },

  UpdateInterval = 2,            -- seconds between geometry checks
}

-----------------------------------------------------------------------------------------------
-- INTERNAL STATE (do not edit)
-----------------------------------------------------------------------------------------------
QRA.version = "0.1.0"
QRA.Probes = {}        -- list of active probe records
QRA.Flights = {}       -- player flight records keyed by group name
QRA.Scoreboard = {}    -- [playerName] = total points this session
QRA.Spawners = {}      -- SPAWN objects keyed by template name
QRA.nextSpawnTime = nil
QRA.probeCounter = 0

local C = QRA.Config

-----------------------------------------------------------------------------------------------
-- HELPERS
-----------------------------------------------------------------------------------------------
local function Now() return timer.getTime() end

local function Log(fmt, ...)
  env.info("[KOLA QRA] " .. string.format(fmt, ...))
end

local function Debug(fmt, ...)
  if C.Debug then
    local text = string.format(fmt, ...)
    env.info("[KOLA QRA DEBUG] " .. text)
    MESSAGE:New("[QRA debug] " .. text, 10):ToAll()
  end
end

local function RandomBetween(range)
  return range[1] + math.random() * (range[2] - range[1])
end

local function PickWeighted(list)
  local total = 0
  for _, item in ipairs(list) do total = total + (item.weight or 1) end
  local r = math.random() * total
  for _, item in ipairs(list) do
    r = r - (item.weight or 1)
    if r <= 0 then return item end
  end
  return list[#list]
end

local function Norm360(deg)
  deg = deg % 360
  if deg < 0 then deg = deg + 360 end
  return deg
end

--- Smallest angle between two headings, 0..180.
local function AngleDiff(a, b)
  return math.abs(((a - b + 540) % 360) - 180)
end

local function LLtoCoord(ll, altM)
  return COORDINATE:NewFromLLDD(ll[1], ll[2], altM or 0)
end

--- Latitude and longitude of a COORDINATE (DCS coord singleton).
local function CoordLatLon(c)
  local lat, lon = coord.LOtoLL(c:GetVec3())
  return lat, lon
end

--- Shift a lat/lon point by a random amount up to nm.
local function Jitter(ll, nm)
  if not nm or nm <= 0 then return ll end
  local dlat = (math.random() * 2 - 1) * nm / 60
  local dlon = (math.random() * 2 - 1) * nm / (60 * math.cos(math.rad(ll[1])))
  return { ll[1] + dlat, ll[2] + dlon }
end

local function Cardinal(hdg)
  local names = { "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west" }
  return names[math.floor(Norm360(hdg + 22.5) / 45) + 1]
end

--- Format a player callsign "Enfield11" as "Enfield 1-1"; fall back to the group name.
local function FlightCallsign(group, unit)
  local cs = unit and unit.GetCallsign and unit:GetCallsign() or nil
  if cs and cs ~= "" then
    local name, a, b = cs:match("^(%a+)(%d)(%d)")
    if name then return string.format("%s %s-%s", name, a, b) end
    return cs
  end
  return group:GetName()
end

-----------------------------------------------------------------------------------------------
-- AIRSPACE (12 nm, ADIZ, Russian 12 nm)
-----------------------------------------------------------------------------------------------
QRA.Airspace = {}

local function DistToSegment(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local l2 = dx * dx + dy * dy
  local t = 0
  if l2 > 0 then t = math.max(0, math.min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) end
  local cx, cy = ax + t * dx, ay + t * dy
  return math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2)
end

local function BuildPolyline(llList)
  local pts = {}
  for _, ll in ipairs(llList) do
    local v = LLtoCoord(ll):GetVec2()
    pts[#pts + 1] = { x = v.x, y = v.y }
  end
  return pts
end

local function DistToPolylineNM(c, pts)
  local v = c:GetVec2()
  local best = math.huge
  for i = 1, #pts - 1 do
    local d = DistToSegment(v.x, v.y, pts[i].x, pts[i].y, pts[i + 1].x, pts[i + 1].y)
    if d < best then best = d end
  end
  return UTILS.MetersToNM(best)
end

local function FindPolygonZone(name)
  -- Polygon zone drawn in the ME, or a group whose waypoints outline the polygon.
  local z = ZONE_POLYGON:FindByName(name)   -- any zone from the ME database
  if z then return z end
  if GROUP:FindByName(name) then return ZONE_POLYGON:NewFromGroupName(name) end
  return nil
end

function QRA.Airspace.Init()
  local A = C.Airspace
  QRA.Airspace.zone12 = FindPolygonZone(A.Zone12NM)
  QRA.Airspace.zoneADIZ = FindPolygonZone(A.ZoneADIZ)
  QRA.Airspace.zoneRus = FindPolygonZone(A.ZoneRus12NM)
  QRA.Airspace.norCoast = BuildPolyline(A.NorwayCoast)
  QRA.Airspace.rusCoast = BuildPolyline(A.RussiaCoast)
  Log("Airspace: 12NM zone %s, ADIZ zone %s, RU 12NM zone %s",
    QRA.Airspace.zone12 and "found" or "FALLBACK",
    QRA.Airspace.zoneADIZ and "found" or "FALLBACK",
    QRA.Airspace.zoneRus and "found" or "FALLBACK")
end

--- Is the coordinate closer to the Norwegian coast than to the Russian one?
local function NorwegianSide(c)
  return DistToPolylineNM(c, QRA.Airspace.norCoast) <= DistToPolylineNM(c, QRA.Airspace.rusCoast)
end

function QRA.Airspace.InNorway12(c)
  if QRA.Airspace.zone12 then return QRA.Airspace.zone12:IsCoordinateInZone(c) end
  return NorwegianSide(c) and DistToPolylineNM(c, QRA.Airspace.norCoast) <= C.Airspace.TerritorialNM
end

function QRA.Airspace.InADIZ(c)
  if QRA.Airspace.zoneADIZ then return QRA.Airspace.zoneADIZ:IsCoordinateInZone(c) end
  return NorwegianSide(c) and DistToPolylineNM(c, QRA.Airspace.norCoast) <= C.Airspace.ADIZFallbackNM
end

function QRA.Airspace.InRussia12(c)
  if QRA.Airspace.zoneRus then return QRA.Airspace.zoneRus:IsCoordinateInZone(c) end
  return (not NorwegianSide(c)) and DistToPolylineNM(c, QRA.Airspace.rusCoast) <= C.Airspace.TerritorialNM
end

-----------------------------------------------------------------------------------------------
-- COMMS (text, optional SRS)
-----------------------------------------------------------------------------------------------
QRA.Comms = {}

function QRA.Comms.Init()
  local G = C.GCI
  if not G.UseSRS then return end
  local ok, err = pcall(function()
    QRA.Comms.msrs = MSRS:New(G.SRSPath, G.Frequency, G.Modulation)
    QRA.Comms.msrs:SetCoalition(coalition.side.BLUE)
    QRA.Comms.msrs:SetLabel(G.Callsign)
    if G.Culture then QRA.Comms.msrs:SetCulture(G.Culture) end
    if G.Gender then QRA.Comms.msrs:SetGender(G.Gender) end
    if G.Voice then QRA.Comms.msrs:SetVoice(G.Voice) end
    QRA.Comms.queue = MSRSQUEUE:New("KOLA_QRA")
  end)
  if not ok then
    Log("SRS init failed, text only: %s", tostring(err))
    QRA.Comms.msrs = nil
  end
end

--- Make text easier for TTS: "12 nm" -> "12 miles", "Bear-H" -> "Bear H", "1-1" -> "1 1".
local function ForSpeech(text)
  text = text:gsub("(%d+) nm", "%1 miles")
  text = text:gsub("(%a)%-(%a)", "%1 %2")
  text = text:gsub("(%d)%-(%d)", "%1 %2")
  text = text:gsub("[%[%]]", "")
  return text
end

--- Send a call to one player group. Spoken on SRS when enabled (everyone on frequency hears it).
function QRA.Comms.ToGroup(group, text, duration)
  if not group or not group:IsAlive() then return end
  MESSAGE:New(text, duration or C.GCI.MessageDuration, C.GCI.Callsign):ToGroup(group)
  if QRA.Comms.msrs then
    QRA.Comms.queue:NewTransmission(ForSpeech(text), nil, QRA.Comms.msrs, nil, 1)
  end
end

--- Broadcast to all Blue players.
function QRA.Comms.ToBlue(text, duration)
  MESSAGE:New(text, duration or C.GCI.MessageDuration, C.GCI.Callsign):ToBlue()
  if QRA.Comms.msrs then
    QRA.Comms.queue:NewTransmission(ForSpeech(text), nil, QRA.Comms.msrs, nil, 1)
  end
end

-----------------------------------------------------------------------------------------------
-- PROBES
-----------------------------------------------------------------------------------------------
QRA.Probe = {}

local function GetSpawner(template)
  if not QRA.Spawners[template] then
    if not GROUP:FindByName(template) then
      Log("ERROR: template group '%s' not found in the mission", template)
      return nil
    end
    QRA.Spawners[template] = SPAWN:New(template)
      :InitLimit(C.MaxUnitsPerTemplate, 0)
      :InitKeepUnitNames(false)
  end
  return QRA.Spawners[template]
end

--- Apply peacetime options: weapons hold, no reaction to threats, no RTB on bingo.
local function SetPeacetimeOptions(group)
  group:OptionROEHoldFire()
  group:OptionROTNoReaction()
  group:OptionRTBBingoFuel(false)
end

--- Build a DCS air route from a list of lat/lon points.
local function BuildRoute(points, altM, speedKts)
  local wps = {}
  local kmh = UTILS.KnotsToKmph(speedKts)
  for i, ll in ipairs(points) do
    local c = LLtoCoord(ll, altM)
    wps[#wps + 1] = c:WaypointAirTurningPoint("BARO", kmh, nil, "QRA " .. i)
  end
  return wps
end

--- Spawn a probe. opts: { aggressive = bool, escort = bool|nil, route = name|nil }
function QRA.Probe.Spawn(opts)
  opts = opts or {}
  if #QRA.Probes >= C.MaxActiveProbes then
    Debug("Probe limit reached (%d)", C.MaxActiveProbes)
    return nil
  end

  local def = PickWeighted(C.ProbeTemplates)
  local spawner = GetSpawner(def.template)
  if not spawner then return nil end

  local route = nil
  if opts.route then
    for _, r in ipairs(C.Routes) do if r.name == opts.route then route = r end end
  end
  route = route or PickWeighted(C.Routes)

  local points = {}
  for i, ll in ipairs(route.points) do
    -- Do not jitter the exit point much: it marks the map edge.
    points[i] = Jitter(ll, (i == #route.points) and 0 or C.RouteJitterNM)
  end

  local altM = UTILS.FeetToMeters(RandomBetween(C.CruiseAltFt))
  local startCoord = LLtoCoord(points[1], altM)
  local group

  if C.StartMode == "TAKEOFF" then
    local base = AIRBASE:FindByName(C.TakeoffBases[math.random(#C.TakeoffBases)])
    group = spawner:SpawnAtAirbase(base, SPAWN.Takeoff.Hot)
  else
    local hdg = startCoord:HeadingTo(LLtoCoord(points[2], altM))
    group = spawner:InitHeading(hdg):SpawnFromCoordinate(startCoord)
    table.remove(points, 1)  -- already there
  end

  if not group then
    Log("Spawn failed for %s (limit reached or template problem)", def.template)
    return nil
  end

  QRA.probeCounter = QRA.probeCounter + 1
  local p = {
    id = QRA.probeCounter,
    group = group,
    def = def,
    routeName = route.name,
    exitCoord = LLtoCoord(route.points[#route.points], altM),
    altM = altM,
    state = "OUTBOUND",            -- OUTBOUND, INBOUND
    aggressive = opts.aggressive and true or false,
    spawnTime = Now(),
    inADIZ = false,
    in12 = false,
    violation = false,
    handedOff = false,
    escort = nil,
    escortDef = nil,
    escortTarget = nil,
    lastRetarget = 0,
  }
  table.insert(QRA.Probes, p)

  -- Options and route need the group to exist in DCS first.
  TIMER:New(function()
    if not group:IsAlive() then return end
    SetPeacetimeOptions(group)
    group:Route(BuildRoute(points, altM, C.CruiseSpeedKts), 1)
  end):Start(2)

  -- Escort
  local wantEscort = opts.escort
  if wantEscort == nil then wantEscort = math.random() < C.EscortChance end
  if wantEscort and #C.EscortTemplates > 0 then
    QRA.Probe.SpawnEscort(p, startCoord)
  end

  Log("Probe #%d spawned: %s%s on route '%s'%s", p.id, def.name,
    p.escortDef and (" + " .. p.escortDef.name) or "", route.name, p.aggressive and " [AGGRESSIVE]" or "")

  if C.AlertOnNewTrack then
    local c = group:GetCoordinate() or startCoord
    QRA.Comms.ToBlue(string.format("%s, all QRA: new track over the Barents Sea, %s, heading %s. Single group%s. Stand by for scramble.",
      C.GCI.Callsign, c:ToStringBULLS(coalition.side.BLUE), Cardinal(c:HeadingTo(LLtoCoord(points[1], altM))),
      p.escortDef and ", possible fighter escort" or ""), 20)
  end

  if C.Debug then
    for i = 1, #points - 1 do
      LLtoCoord(points[i]):LineToAll(LLtoCoord(points[i + 1]), -1, { 1, 0, 0 }, 0.6, 2)
    end
  end

  QRA.ScheduleNext()
  return p
end

function QRA.Probe.SpawnEscort(p, nearCoord)
  local edef = PickWeighted(C.EscortTemplates)
  local spawner = GetSpawner(edef.template)
  if not spawner then return end
  local eg
  if C.StartMode == "TAKEOFF" then
    eg = spawner:SpawnAtAirbase(AIRBASE:FindByName(C.TakeoffBases[1]), SPAWN.Takeoff.Hot)
  else
    eg = spawner:SpawnFromCoordinate(nearCoord:Translate(UTILS.NMToMeters(1), math.random(0, 359), true))
  end
  if not eg then return end
  p.escort, p.escortDef = eg, edef
  TIMER:New(function()
    if not eg:IsAlive() or not p.group:IsAlive() then return end
    SetPeacetimeOptions(eg)
    eg:SetTask(eg:TaskFollow(p.group, C.EscortOffset), 1)
  end):Start(3)
end

--- Turn a probe back toward Kola. Called when a Blue flight completes the escort hold.
function QRA.Probe.TurnBack(p)
  if p.state ~= "OUTBOUND" or not p.group:IsAlive() then return false end
  if p.aggressive then return false end
  p.state = "INBOUND"

  local c = p.group:GetCoordinate()
  local _, lon = CoordLatLon(c)
  local points = {}
  -- A turn point 5 nm off the current position toward the north, so the turn looks natural.
  local turn = c:Translate(UTILS.NMToMeters(5), Norm360(p.group:GetHeading() + 90), true)
  local tlat, tlon = CoordLatLon(turn)
  points[1] = { tlat, tlon }
  for _, ll in ipairs(C.ReturnRoute) do
    if ll[2] > lon + 0.5 then points[#points + 1] = ll end
  end
  if #points == 1 then points[2] = C.ReturnRoute[#C.ReturnRoute] end

  p.exitCoord = LLtoCoord(C.ReturnRoute[#C.ReturnRoute], p.altM)
  p.group:Route(BuildRoute(points, p.altM, C.CruiseSpeedKts), 1)
  if p.escort and p.escort:IsAlive() then
    p.escort:SetTask(p.escort:TaskFollow(p.group, C.EscortOffset), 2)
  end
  Log("Probe #%d turning back to Kola", p.id)
  return true
end

--- Remove a probe and its escort. reason is shown to the flights working it.
function QRA.Probe.Despawn(p, reason)
  for i, q in ipairs(QRA.Probes) do
    if q == p then table.remove(QRA.Probes, i) break end
  end
  if p.group and p.group:IsAlive() then p.group:Destroy() end
  if p.escort and p.escort:IsAlive() then p.escort:Destroy() end
  Log("Probe #%d removed: %s", p.id, reason or "")
  for _, f in pairs(QRA.Flights) do
    if f.probe == p then QRA.Flight.ProbeEnded(f, reason) end
  end
  QRA.ScheduleNext()
end

function QRA.Probe.Update(p)
  if not p.group:IsAlive() then
    QRA.Probe.Despawn(p, "track lost")
    return
  end
  local c = p.group:GetCoordinate()
  if not c then return end
  local _, lon = CoordLatLon(c)

  -- Airspace tracking
  local inADIZ = QRA.Airspace.InADIZ(c)
  if inADIZ and not p.inADIZ then
    p.inADIZ = true
    if C.AlertOnADIZEntry then
      local worked = false
      for _, f in pairs(QRA.Flights) do if f.probe == p then worked = true end end
      QRA.Comms.ToBlue(string.format("%s: track %s entering the Norwegian ADIZ.%s", C.GCI.Callsign,
        c:ToStringBULLS(coalition.side.BLUE), worked and "" or " No QRA assigned. Scramble, scramble!"), 20)
    end
  elseif not inADIZ and p.inADIZ then
    p.inADIZ = false
    Debug("Probe #%d left the ADIZ", p.id)
  end

  local in12 = QRA.Airspace.InNorway12(c)
  if in12 and not p.in12 then
    p.in12, p.violation = true, true
    QRA.Comms.ToBlue(string.format("%s: TERRITORIAL AIRSPACE VIOLATION by %s, %s. Document and shadow.",
      C.GCI.Callsign, p.def.nato, c:ToStringBULLS(coalition.side.BLUE)), 20)
    for _, f in pairs(QRA.Flights) do
      if f.probe == p and (f.phase == "ESCORT" or f.phase == "SHADOW" or f.phase == "ESCORT_OUT") then
        QRA.Flight.AddScore(f, C.Points.ViolationWitnessed, "violation documented")
      end
    end
  elseif not in12 and p.in12 then
    p.in12 = false
  end

  -- Handoff line on the way home
  if p.state == "INBOUND" and not p.handedOff and lon >= C.HandoffLonE then
    p.handedOff = true
    for _, f in pairs(QRA.Flights) do
      if f.probe == p then QRA.Flight.Handoff(f) end
    end
  end

  -- Aggressive escort: tight follow on the nearest Blue flight working this probe
  if p.aggressive and p.escort and p.escort:IsAlive() and Now() - p.lastRetarget > C.AggressiveRetargetSeconds then
    p.lastRetarget = Now()
    local best, bestD = nil, UTILS.NMToMeters(20)
    for _, f in pairs(QRA.Flights) do
      if f.probe == p and f.group:IsAlive() then
        local d = f.group:GetCoordinate():Get2DDistance(c)
        if d < bestD then best, bestD = f, d end
      end
    end
    if best and best ~= p.escortTarget then
      p.escortTarget = best
      p.escort:SetTask(p.escort:TaskFollow(best.group, C.AggressiveEscortOffset), 1)
      Debug("Aggressive escort now on %s", best.callsign)
    elseif not best and p.escortTarget then
      p.escortTarget = nil
      p.escort:SetTask(p.escort:TaskFollow(p.group, C.EscortOffset), 1)
    end
  end

  -- Exit and lifetime
  if c:Get2DDistance(p.exitCoord) < UTILS.NMToMeters(C.ExitRadiusNM) then
    QRA.Probe.Despawn(p, p.state == "INBOUND" and "track back in Russian airspace" or "track left the area")
  elseif Now() - p.spawnTime > C.MaxProbeLifetime then
    QRA.Probe.Despawn(p, "track timed out")
  end
end

--- Next scheduled probe, if the schedule is on and there is room.
function QRA.ScheduleNext(delayRange)
  if not C.ScheduleEnabled or QRA.nextSpawnTime then return end
  if #QRA.Probes >= C.MaxActiveProbes then return end
  local delay = RandomBetween(delayRange or C.ProbeInterval)
  QRA.nextSpawnTime = Now() + delay
  Log("Next probe in %d min", math.floor(delay / 60))
end

-----------------------------------------------------------------------------------------------
-- PLAYER FLIGHTS
-----------------------------------------------------------------------------------------------
QRA.Flight = {}

local function PlayerUnit(group)
  local units = group:GetPlayerUnits()
  if units and units[1] then return units[1] end
  return nil
end

local function PlayerName(f)
  local u = PlayerUnit(f.group)
  return u and u:GetPlayerName() or f.callsign
end

function QRA.Flight.AddScore(f, points, reason)
  f.score = f.score + points
  table.insert(f.log, string.format("%+d  %s", points, reason))
  local name = PlayerName(f)
  QRA.Scoreboard[name] = (QRA.Scoreboard[name] or 0) + points
  MESSAGE:New(string.format("QRA score %+d: %s (sortie total %d)", points, reason, f.score), 10, "Score"):ToGroup(f.group)
  Log("%s (%s) %+d %s", f.callsign, name, points, reason)
end

--- Penalty with cooldown so one event does not stack up every update.
local function Penalty(f, key, points, reason)
  local t = f.penaltyTime[key]
  if t and Now() - t < C.PenaltyCooldown then return end
  f.penaltyTime[key] = Now()
  QRA.Flight.AddScore(f, points, reason)
end

--- Geometry of a player unit relative to the probe lead.
-- @return rangeNM, offNoseDeg (0 = on the nose, 180 = dead astern), altDiffFt
local function Geometry(u, probeGroup)
  local bomber = probeGroup:GetFirstUnitAlive()
  if not bomber then return nil end
  local bc, pc = bomber:GetCoordinate(), u:GetCoordinate()
  local rangeNM = UTILS.MetersToNM(bc:Get3DDistance(pc))
  local brgToPlayer = bc:HeadingTo(pc)
  local offNose = AngleDiff(brgToPlayer, bomber:GetHeading())
  local altDiffFt = math.abs(UTILS.MetersToFeet(bc.y - pc.y))
  return rangeNM, offNose, altDiffFt, bc
end

--- BRAA call from the player to the probe.
function QRA.Flight.PictureCall(f, prefix)
  local p, u = f.probe, PlayerUnit(f.group)
  if not p or not u or not p.group:IsAlive() then return end
  local bomber = p.group:GetFirstUnitAlive()
  local tc, pc = bomber:GetCoordinate(), u:GetCoordinate()
  local brg = pc:HeadingTo(tc)
  if C.GCI.Magnetic then brg = Norm360(brg - QRA.magvar) end
  local rng = UTILS.MetersToNM(pc:Get2DDistance(tc))
  local angels = math.floor(UTILS.MetersToFeet(tc.y) / 1000 + 0.5)
  local tgtHdg = bomber:GetHeading()
  local aspectAngle = AngleDiff(tc:HeadingTo(pc), tgtHdg)
  local aspect = aspectAngle <= 30 and "hot" or aspectAngle <= 70 and "flanking" or aspectAngle <= 110 and "beam" or "drag"
  local text = string.format("%s, %s, %sBRAA %03d, %d nm, angels %d, %s, track %s. %s%s.",
    f.callsign, C.GCI.Callsign, prefix or "", math.floor(brg + 0.5), math.floor(rng + 0.5), angels, aspect,
    Cardinal(tgtHdg), p.escortDef and "Two contacts, " or "Single contact, ",
    f.phase == "VECTOR" and "probable heavy" or p.def.nato)
  QRA.Comms.ToGroup(f.group, text)
  f.lastPicture = Now()
end

local function SetPhase(f, phase)
  Debug("%s: %s -> %s", f.callsign, f.phase, phase)
  f.phase = phase
end

--- Assign the nearest active probe to the flight.
local function AssignProbe(f)
  local u = PlayerUnit(f.group)
  local best, bestD = nil, math.huge
  for _, p in ipairs(QRA.Probes) do
    if p.group:IsAlive() then
      local d = u and u:GetCoordinate():Get2DDistance(p.group:GetCoordinate()) or 0
      if d < bestD then best, bestD = p, d end
    end
  end
  return best
end

function QRA.Flight.Scramble(f)
  if f.phase ~= "IDLE" and f.phase ~= "COMPLETE" then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, you are already tasked. Use Request vector.", f.callsign, C.GCI.Callsign))
    return
  end
  local p = AssignProbe(f)
  if not p and C.AllowOnDemand then
    p = QRA.Probe.Spawn({ aggressive = math.random() < C.AggressiveChance })
  end
  if not p then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, no tracks at this time. Remain on alert.", f.callsign, C.GCI.Callsign))
    return
  end
  f.probe = p
  f.scrambleTime = Now()
  f.escortAccum, f.outOfPosSince, f.shadowGood, f.shadowTotal = 0, nil, 0, 0
  f.idDone, f.interceptDone, f.escortMinuteCalled = false, false, 0
  local u = PlayerUnit(f.group)
  if u and u:InAir() then
    SetPhase(f, "VECTOR")
    QRA.Flight.PictureCall(f, "airborne tasking, ")
  else
    SetPhase(f, "SCRAMBLE")
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, SCRAMBLE, SCRAMBLE. Unknown track over the Barents Sea. Report airborne.",
      f.callsign, C.GCI.Callsign), 20)
  end
end

function QRA.Flight.RequestVector(f)
  if not f.probe then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, no tasking. Use Launch QRA.", f.callsign, C.GCI.Callsign))
    return
  end
  QRA.Flight.PictureCall(f)
end

function QRA.Flight.ReportID(f, nato)
  local p, u = f.probe, PlayerUnit(f.group)
  if not p or not u or not p.group:IsAlive() then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, no track assigned.", f.callsign, C.GCI.Callsign))
    return
  end
  if f.idDone then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, ID already copied.", f.callsign, C.GCI.Callsign))
    return
  end
  local range = Geometry(u, p.group)
  if not range or range > C.IDRangeNM then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, negative, you are not in visual range. Close within %.1f nm.",
      f.callsign, C.GCI.Callsign, C.IDRangeNM))
    return
  end
  f.idDone = true
  local correct = (nato == p.def.nato) or (p.escortDef and nato == p.escortDef.nato)
  if correct then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, copy %s, ID confirmed.", f.callsign, C.GCI.Callsign, nato))
    QRA.Flight.AddScore(f, C.Points.CorrectID, "correct visual ID (" .. nato .. ")")
  else
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, copy %s. Check again, intelligence expects a different type.",
      f.callsign, C.GCI.Callsign, nato))
    QRA.Flight.AddScore(f, C.Points.WrongID, "wrong visual ID (" .. nato .. ")")
  end
end

function QRA.Flight.Status(f)
  local lines = { string.format("%s  phase: %s  sortie score: %d", f.callsign, f.phase, f.score) }
  if f.phase == "ESCORT" then
    lines[#lines + 1] = string.format("Escort hold: %d of %d s", math.floor(f.escortAccum), C.Escort.RequiredMinutes * 60)
  end
  for _, l in ipairs(f.log) do lines[#lines + 1] = l end
  MESSAGE:New(table.concat(lines, "\n"), 20, "QRA"):ToGroup(f.group)
end

function QRA.Flight.ShowScoreboard(f)
  local list = {}
  for name, pts in pairs(QRA.Scoreboard) do list[#list + 1] = { name = name, pts = pts } end
  table.sort(list, function(a, b) return a.pts > b.pts end)
  local lines = { "QRA scoreboard" }
  for i, e in ipairs(list) do
    if i > 10 then break end
    lines[#lines + 1] = string.format("%2d. %-20s %d", i, e.name, e.pts)
  end
  if #list == 0 then lines[#lines + 1] = "No scores yet." end
  MESSAGE:New(table.concat(lines, "\n"), 20, "QRA"):ToGroup(f.group)
end

--- The probe passed the handoff line on the way home.
function QRA.Flight.Handoff(f)
  if f.phase ~= "ESCORT_OUT" then return end
  local u = PlayerUnit(f.group)
  local range = u and Geometry(u, f.probe.group)
  if range and range <= C.ShadowMaxRangeNM then
    QRA.Flight.AddScore(f, C.Points.EscortOut, "escorted the track to the handoff line")
  else
    QRA.Flight.AddScore(f, C.Points.EscortOutLost, "track reached the handoff line without you")
  end
  QRA.Comms.ToGroup(f.group, string.format("%s, %s, handoff complete, track is returning to Kola. Good work, RTB.",
    f.callsign, C.GCI.Callsign))
  SetPhase(f, "COMPLETE")
  f.probe = nil
end

function QRA.Flight.ProbeEnded(f, reason)
  if f.phase == "SHADOW" then
    local frac = f.shadowTotal > 0 and f.shadowGood / f.shadowTotal or 0
    QRA.Flight.AddScore(f, math.floor(C.Points.ShadowAggressive * frac + 0.5),
      string.format("shadowed the aggressive track %d%% of the time", math.floor(frac * 100)))
  end
  if f.phase ~= "COMPLETE" and f.phase ~= "IDLE" then
    QRA.Comms.ToGroup(f.group, string.format("%s, %s, %s. Tasking complete, RTB.", f.callsign, C.GCI.Callsign, reason or "track lost"))
  end
  f.probe = nil
  SetPhase(f, "COMPLETE")
end

--- Main per-flight state machine.
function QRA.Flight.Update(f)
  if not f.group:IsAlive() then return end
  local u = PlayerUnit(f.group)
  if not u then return end
  local pc = u:GetCoordinate()

  -- Russian territorial airspace, any phase
  if QRA.Airspace.InRussia12(pc) then
    if not f.inRussia then
      QRA.Comms.ToGroup(f.group, string.format("%s, %s, WARNING, you are inside Russian territorial airspace. Turn west immediately!",
        f.callsign, C.GCI.Callsign), 15)
    end
    f.inRussia = true
    Penalty(f, "russia", C.Points.RussianAirspace, "entered Russian territorial airspace")
  else
    f.inRussia = false
  end

  local p = f.probe
  if not p then return end
  if not p.group:IsAlive() then return end  -- probe update handles it

  local range, offNose, altDiff = Geometry(u, p.group)
  if not range then return end

  -- Safety checks in every close phase
  if range < UTILS.MetersToNM(C.UnsafeRangeM) then
    Penalty(f, "unsafe", C.Points.Unsafe, string.format("unsafe separation (%d m)", math.floor(UTILS.NMToMeters(range))))
  end
  if range < C.NoseCrossRangeNM and offNose < C.NoseCrossOffNoseDeg then
    Penalty(f, "nose", C.Points.NoseCross, "crossed in front of the bomber's nose")
  end

  local phase = f.phase

  if phase == "SCRAMBLE" then
    if u:InAir() then
      local mins = (Now() - f.scrambleTime) / 60
      if mins <= C.ScrambleTargetMinutes then
        QRA.Flight.AddScore(f, C.Points.ScrambleOnTime, string.format("airborne in %.1f min", mins))
      else
        QRA.Flight.AddScore(f, C.Points.ScrambleLate, string.format("airborne in %.1f min (late)", mins))
      end
      SetPhase(f, "VECTOR")
      QRA.Flight.PictureCall(f, "airborne copied, ")
    end

  elseif phase == "VECTOR" then
    if range <= C.InterceptRangeNM then
      if offNose >= 120 then
        QRA.Flight.AddScore(f, C.Points.InterceptStern, "intercept complete, stern conversion")
      elseif offNose >= 60 then
        QRA.Flight.AddScore(f, C.Points.InterceptBeam, "intercept complete, beam approach")
      else
        QRA.Flight.AddScore(f, C.Points.InterceptNose, "intercept complete, forward quarter")
      end
      SetPhase(f, "ESCORT")
      f.escortAccum, f.outOfPosSince = 0, nil
      QRA.Comms.ToGroup(f.group, string.format("%s, %s, judy copied. Report visual ID on F10, then take up close escort off the wing.",
        f.callsign, C.GCI.Callsign))
    elseif Now() - (f.lastPicture or 0) > C.GCI.PictureInterval then
      QRA.Flight.PictureCall(f)
    end

  elseif phase == "ESCORT" then
    local E = C.Escort
    local inPos = range >= E.MinRangeNM and range <= E.MaxRangeNM
      and offNose >= E.MinOffNoseDeg and offNose <= E.MaxOffNoseDeg
      and altDiff <= E.MaxAltDiffFt
    if inPos then
      if f.outOfPosSince and f.escortAccum > 0 then
        MESSAGE:New("Back in escort position.", 5, "QRA"):ToGroup(f.group)
      end
      f.outOfPosSince = nil
      f.escortAccum = f.escortAccum + C.UpdateInterval
      local minute = math.floor(f.escortAccum / 60)
      if minute > f.escortMinuteCalled then
        f.escortMinuteCalled = minute
        MESSAGE:New(string.format("Escort position held %d of %d min.", minute, E.RequiredMinutes), 8, "QRA"):ToGroup(f.group)
      end
      if f.escortAccum >= E.RequiredMinutes * 60 then
        QRA.Flight.AddScore(f, C.Points.EscortHeld, "close escort held")
        if QRA.Probe.TurnBack(p) or p.state == "INBOUND" then
          QRA.Comms.ToGroup(f.group, string.format("%s, %s, track is turning east toward Kola. Escort it out to the handoff line.",
            f.callsign, C.GCI.Callsign))
          SetPhase(f, "ESCORT_OUT")
          -- Other flights still holding on this probe move on too.
          for _, other in pairs(QRA.Flights) do
            if other ~= f and other.probe == p and other.phase == "ESCORT" then SetPhase(other, "ESCORT_OUT") end
          end
        else
          QRA.Comms.ToGroup(f.group, string.format("%s, %s, track is not responding to signals and holds course. Shadow it and keep safe separation.",
            f.callsign, C.GCI.Callsign))
          SetPhase(f, "SHADOW")
        end
      end
    else
      f.outOfPosSince = f.outOfPosSince or Now()
      if f.escortAccum > 0 and Now() - f.outOfPosSince > E.GraceSeconds then
        f.escortAccum, f.escortMinuteCalled = 0, 0
        MESSAGE:New("Escort position lost, hold timer reset.", 8, "QRA"):ToGroup(f.group)
      end
    end

  elseif phase == "ESCORT_OUT" or phase == "SHADOW" then
    f.shadowTotal = f.shadowTotal + C.UpdateInterval
    if range <= C.ShadowMaxRangeNM then
      f.shadowGood = f.shadowGood + C.UpdateInterval
    elseif Now() - (f.lastPicture or 0) > C.GCI.PictureInterval then
      QRA.Flight.PictureCall(f, "you are falling behind, ")
    end
  end
end

--- Create or reset the flight record and menus for a Blue player group.
function QRA.Flight.Ensure(group, reset)
  local name = group:GetName()
  local f = QRA.Flights[name]
  if f and not reset then return f end
  local u = PlayerUnit(group)
  if f and f.probe and reset then f.probe = nil end
  f = {
    group = group,
    callsign = FlightCallsign(group, u),
    phase = "IDLE",
    probe = nil,
    score = 0,
    log = {},
    penaltyTime = {},
    escortAccum = 0, escortMinuteCalled = 0,
    shadowGood = 0, shadowTotal = 0,
  }
  QRA.Flights[name] = f
  QRA.Flight.BuildMenu(f)
  return f
end

function QRA.Flight.BuildMenu(f)
  local g = f.group
  local root = MENU_GROUP:New(g, "QRA")
  if not root then return end
  -- Menu commands look the flight up by name, so a reset record is always used.
  local name = g:GetName()
  local function Call(fn, ...)
    local args = { ... }
    return function()
      local fl = QRA.Flights[name]
      if fl then fn(fl, unpack(args)) end
    end
  end
  MENU_GROUP_COMMAND:New(g, "Launch QRA (scramble)", root, Call(QRA.Flight.Scramble))
  MENU_GROUP_COMMAND:New(g, "Request vector", root, Call(QRA.Flight.RequestVector))
  local idMenu = MENU_GROUP:New(g, "Report visual ID", root)
  local seen = {}
  for _, list in ipairs({ C.ProbeTemplates, C.EscortTemplates }) do
    for _, d in ipairs(list) do
      if not seen[d.nato] then
        seen[d.nato] = true
        MENU_GROUP_COMMAND:New(g, d.nato, idMenu, Call(QRA.Flight.ReportID, d.nato))
      end
    end
  end
  MENU_GROUP_COMMAND:New(g, "Status and score", root, Call(QRA.Flight.Status))
  MENU_GROUP_COMMAND:New(g, "Scoreboard", root, Call(QRA.Flight.ShowScoreboard))
  if C.AdminMenu then
    local admin = MENU_GROUP:New(g, "Admin", root)
    MENU_GROUP_COMMAND:New(g, "Spawn probe now", admin, function() QRA.Probe.Spawn({}) end)
    MENU_GROUP_COMMAND:New(g, "Spawn probe with escort", admin, function() QRA.Probe.Spawn({ escort = true }) end)
    MENU_GROUP_COMMAND:New(g, "Spawn aggressive probe", admin, function() QRA.Probe.Spawn({ aggressive = true, escort = true }) end)
    MENU_GROUP_COMMAND:New(g, "Despawn all probes", admin, function()
      for i = #QRA.Probes, 1, -1 do QRA.Probe.Despawn(QRA.Probes[i], "exercise terminated") end
    end)
  end
end

-----------------------------------------------------------------------------------------------
-- EVENTS
-----------------------------------------------------------------------------------------------
QRA.Events = EVENTHANDLER:New()
QRA.Events:HandleEvent(EVENTS.PlayerEnterAircraft)
QRA.Events:HandleEvent(EVENTS.Hit)

function QRA.Events:OnEventPlayerEnterAircraft(EventData)
  local g = EventData.IniGroup
  if g and EventData.IniCoalition == coalition.side.BLUE then
    TIMER:New(function() if g:IsAlive() then QRA.Flight.Ensure(g, true) end end):Start(2)
  end
end

--- Firing on a non-hostile aircraft ends the sortie with a heavy penalty.
function QRA.Events:OnEventHit(EventData)
  local tg, ig = EventData.TgtGroup, EventData.IniGroup
  if not tg or not ig then return end
  for _, p in ipairs(QRA.Probes) do
    if tg:GetName() == p.group:GetName() or (p.escort and tg:GetName() == p.escort:GetName()) then
      local f = QRA.Flights[ig:GetName()]
      if f then
        Penalty(f, "fired", C.Points.FiredOnProbe, "fired on a non-hostile aircraft")
        QRA.Comms.ToBlue(string.format("%s: %s has fired on the track. Exercise terminated for that flight.", C.GCI.Callsign, f.callsign), 20)
        SetPhase(f, "COMPLETE")
        f.probe = nil
      end
    end
  end
end

-----------------------------------------------------------------------------------------------
-- MAIN LOOP
-----------------------------------------------------------------------------------------------
QRA.lastClientScan = 0

function QRA.Update()
  local ok, err = pcall(function()
    -- Pick up player groups (backup for the event handler, every 15 s)
    if Now() - QRA.lastClientScan > 15 then
      QRA.lastClientScan = Now()
      QRA.Clients:ForEachClient(function(client)
        if client:IsAlive() and client:GetPlayerName() then
          local g = client:GetGroup()
          if g then QRA.Flight.Ensure(g, false) end
        end
      end)
      -- Drop flights whose group is gone
      for name, f in pairs(QRA.Flights) do
        if not f.group:IsAlive() or not PlayerUnit(f.group) then QRA.Flights[name] = nil end
      end
    end

    -- Scheduled spawns
    if C.ScheduleEnabled and QRA.nextSpawnTime and Now() >= QRA.nextSpawnTime then
      QRA.nextSpawnTime = nil
      QRA.Probe.Spawn({ aggressive = math.random() < C.AggressiveChance })
    end

    -- Probes (iterate backwards, Update can remove)
    for i = #QRA.Probes, 1, -1 do QRA.Probe.Update(QRA.Probes[i]) end

    -- Flights
    for _, f in pairs(QRA.Flights) do QRA.Flight.Update(f) end
  end)
  if not ok then env.error("[KOLA QRA] update error: " .. tostring(err)) end
end

function QRA.Start()
  QRA.magvar = UTILS.GetMagneticDeclination() or 15
  QRA.Airspace.Init()
  QRA.Comms.Init()
  QRA.Clients = SET_CLIENT:New():FilterCoalitions("blue"):FilterCategories("plane"):FilterActive(true):FilterStart()
  QRA.ScheduleNext(C.FirstProbeDelay)
  QRA.timer = TIMER:New(QRA.Update):Start(5, C.UpdateInterval)
  Log("Kola QRA %s started. Magnetic declination %.1f deg.", QRA.version, QRA.magvar)
end

QRA.Start()
