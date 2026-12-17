# GPS jamming proof of concept

A mission script that simulates GPS jamming against GPS-guided weapons. It is a prototype to test in DCS before any of it becomes a MOOSE class.

DCS gives scripts no access to aircraft GPS receivers, so avionics and navigation are not affected. The script works on weapons only. When a GPS-guided weapon flies inside a jammer's radius, it is destroyed just before impact and an explosion of its warhead size goes off at a miss point.

## Files

| File | What it is |
| --- | --- |
| `GpsJamming_PoC.lua` | The mission script. Load it after MOOSE. |
| `tests/mock_test.lua` | Offline test with mocked DCS and MOOSE functions. Run `lua5.1 tests/mock_test.lua` from this folder. |

## Setting up a test mission

1. Place a red ground unit named `EW-1`. Any vehicle works as the jammer carrier, for example a truck or a radar.
2. Place a few blue targets inside 40 km of it, and a few more outside.
3. Add a blue client slot with JDAMs, for example an F-16C or F/A-18C.
4. Add three triggers at mission start, in this order:
   - DO SCRIPT FILE: `Moose.lua`
   - DO SCRIPT FILE: `GpsJamming_PoC.lua`
   - DO SCRIPT:
     ```lua
     GPSJAM_POC.Config.Debug = true
     GPSJAM_POC.AddJammer("EW-1", 40000, coalition.side.BLUE)
     ```
5. Fly in and drop on both sets of targets. With `Debug` on, each jammed weapon leaves two F10 marks: where it would have hit and where it did. `dcs.log` has a `[GPSJAM]` line for each one.
6. Kill `EW-1`. Within 5 seconds blue gets a "jammer destroyed" message and the circle disappears. Drops inside the old radius should then hit normally.

Call `GPSJAM_POC.LogStats()` from a trigger to write the counters to `dcs.log`.

## How a weapon is handled

1. On the shot event, the weapon counts as GPS guided if its DCS descriptor reports INS guidance, or its type name contains one of `Config.GpsTypes`. Anything in `Config.ExcludeTypes` is skipped. GBU-54 is excluded by default so that lasing still works.
2. It is only tracked if a jammer is active against the shooter's coalition.
3. The first time it is inside a jamming radius, its fate is rolled once. With probability `AntiJamChance` it is held and tracking stops. Otherwise it is lost with probability equal to the jamming strength (1 at the jammer, 0 at the edge), or degraded.
4. If its straight path to the ground misses every jamming radius, tracking stops and the real weapon hits.
5. When the predicted time to impact drops below `ReplaceTime` (0.3 s), the weapon is destroyed and the explosion is set off 20–60 m (degraded) or 100–400 m (lost) away in a random direction.

## Check rate

MOOSE's `WEAPON` checks a weapon every 0.01 s by default. This script sets the next check after a fifth of the predicted time to impact, between 0.05 s and 2 s. It stops as soon as a weapon cannot be affected. In the offline test, a 39 s JDAM fall needs 37 checks instead of about 3,900. 36 JDAMs dropped together need about 1,150 checks in total.

## Settings

All settings are in `GPSJAM_POC.Config` at the top of the script. Change them after loading the script.

## Known limits

- Kills from the replacement explosion have no shooter, so scoring and server stats don't credit the pilot.
- `trigger.action.explosion` has no penetration or fragmentation model, so hardened targets react differently from a real hit.
- The impact is predicted against terrain only. A weapon that hits a tall building or vehicle before the ground hits for real.
- A guided weapon that turns hard after release, such as a JSOW routing to an offset target, may leave tracking early if its current path misses every radius.
- The test uses flat terrain and drag-free bombs. Real DCS fall times are longer, which adds a few checks per weapon.
