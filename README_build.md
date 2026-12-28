# Fracked_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each side. Events that are missing in the portal are skipped.

| Event | Plays when | Suggested length | Intensity, direction |
|---|---|---|---|
| `heartbeat` | Mod connected; below 35 % health, every 2 s at first, every second near death | under 1000 ms | |
| `bullethit` | Damage that comes from a direction | 200 - 400 ms | 0.4 - 1.0 by damage, angle |
| `explosionhit` | Damage right after an explosion within 12 m | 300 - 500 ms | 0.4 - 1.0 by damage, angle |
| `impact` | Damage without a direction | 200 - 400 ms | 0.4 - 1.0 by damage |
| `death` | Player dies | any | |
| `heal` | **Repeats** every second while health rises, not in the first 2 s after a hit | 1000 ms | 0.7 |
| `explosionnearby` | Explosion within 50 m | 500 - 1000 ms | 1.0 - 0.25 by distance, angle |
| `recoil_l/r` | Gun fired | 100 ms | SMG 0.6, pistol 0.7, flare gun 0.9, revolver and others up to 1.0 |
| `reload_l/r` | Magazine goes into the gun in that hand | 100 - 200 ms | |
| `guncock_l/r` | Gun is cocked, on the hand that pulls (not the one with the gun) | 100 - 200 ms | |
| `climbgrab_l/r` | Hand grabs something to climb on | 100 - 200 ms | |
| `covergrab_l/r` | Hand grabs the edge of a cover | 100 - 200 ms | |
| `grab_l/r` | Hand grabs anything else (guns, levers, ...) | 50 - 100 ms | |
| `zipline_l/r` | **Repeats** every 480 ms while hanging on a zipline with that hand | 500 ms | 0.4 - 1.0 by speed |
| `skiing` | **Repeats** every 480 ms while skiing on the ground | 500 ms | 0.15 - 0.6 by speed |
| `skiturn_l/r` | **Repeats** every 480 ms during a turn to that side | 500 ms | 0.4 - 1.0 by sharpness |
| `land` | Landing after a jump on skis | 200 - 300 ms | 0.4 - 1.0 by time in the air |
| `skicrash` | A collision on skis that hurts | 300 - 500 ms | |
| `hallucination` | The strange fruit is eaten, or shows enemies through walls | 1000 - 2000 ms | |
| `rumble` | Camera shake without an explosion | 500 ms | scale of the shake |

Directional patterns should be drawn on the **front** of the vest; the mod rotates them.

## How it works

The mod has no hooks. The blueprints of this game are compiled to C++, and that code calls its functions directly, so UE4SS wouldn't notice most of the calls. The mod reads the game's objects many times per second instead and compares the values with the last pass.

- **Player:** `BP_BlackPawn_C`. In the pause menu, the player controls a different pawn.
- **Hands:** `CurrentPartners` of both hand couplers. The outer of a partner is the thing that is held. `BlackPlayerClimbingInventory` tells if it can be climbed on.
- **Recoil:** bullets in the magazine and the chamber together, unless the other hand holds the gun to cock it. For guns that never run out, `bFiredLastFrame`.
- **Hits:** `CurrentHealth`. The compiled blueprint keeps the arguments of its last health event as properties (`K2Node_ComponentBoundEvent_SourceDirection`), which tell the direction. It isn't documented if that points to the shooter or away from him, so the mod compares it with the enemies in combat until it is clear.
- **Explosions:** `IsDestroyed` of the barrels, impacts of the player's grenades, dead snowmobiles, mines and grenades that disappear, and particle systems with "Explosi" or "Grenade" in their name. Two within 5 m and 0.7 s count as one.
- **Skiing:** `BP_VehicleSkisV2_C`, the "vehicle" of the player while skiing. Turns are the average of the tilt of the head and the change of the direction of travel; `NormalisedTurnSharpness` is always 0.
- **Hallucination:** a `BP_MushroomCap_C` with `bHasBeenPickedFromPlant` leaves the hand, or `bBattlefieldIntuitionEnabled` of the game instance's manager turns on.
- **Healing:** rising `CurrentHealth`. `IsHealing` is already set by the hit.

`lib\game_thread.dll` (source: `native\game_thread.c`) is the one of PhantomCovertOps_bhaptics, but also recognizes the game's code in memory, because the exe of FRACKED is encrypted. It runs the mod in the game thread and writes what it finds to `game_thread.log` next to `main.lua`.

`lib\memory_reader.dll` (source: `native\memory_reader.c`) is the same as in RedMatter2_bhaptics. It only reads, and is needed for explosions: UE4SS can't list the actors of a level or the engine's particle systems. The offsets are at "Memory" in `main.lua`; after a game update, only these could be wrong. It includes [Lua 5.4](https://www.lua.org/) (MIT license).

**Property names** have to be fixed text in the code. UE4SS 3.0.1 remembers the memory address of every name that is used as `object[name]`.

**Object references** are never kept between passes, because a stale one can crash the game.

## Building

Open `Fracked_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `Mods\Fracked_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- runs `ue4ss\configure_ue4ss.ps1`, which turns off the hooks, the GUI console and the sample mods of UE4SS and keeps the original files as `*.bak`
- adds the mod to `mods.txt` if needed
- creates `release\Fracked_bhaptics.zip`

For a release, `MOD_VERSION` in `scripts\main.lua` has to match the release tag and `DEBUG` has to be `false`.

With `DEBUG = true`, effects and changed values are written to `Win64\UE4SS.log`.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
