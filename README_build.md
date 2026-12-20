# AsgardsWrath_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each side.

| Event | Plays when | Intensity, direction |
|---|---|---|
| `heartbeat` | Mod connected; every second below 25 % health | |
| `impact` | Player is hit | 0.5 - 1.0 by damage, angle of the knockback or the closest enemy |
| `knockback` | Player is thrown back | angle if known |
| `death` | Player dies | |
| `heal` | Health rises | |
| `statusfire`, `statusice`, `statusshock`, `statuspoison`, `statusbleed`, `statusbind`, `statuscurse` | Repeated while the status effect lasts. Patterns longer than a second are stopped and start again, and they stop with the status effect | |
| `holsterhip_l/r`, `unholsterhip_l/r` | Weapon put into or drawn from the holster on that hip | |
| `holstershoulder_l/r`, `unholstershoulder_l/r` | Same for the shoulders | |
| `meleehit_l/r` | Held weapon or fist hits an enemy, or a swung weapon is stopped by something | |
| `block_l/r` | An enemy attack or projectile is stopped, or something hits the shield | |
| `parry_l/r` | Perfect parry, on top of `block` | |
| `throw_l/r`, `catch_l/r` | Anything thrown as a mortal, but not chests, doors, levers and ladders, weapon called back into the hand | |
| `special_l/r` | Special attack of axe, smuggler's sword or giant's fist activated or switched | |
| `shoot_l/r` | Bow, crossbow or staff fired, every hand that holds it | |
| `godmode`, `mortalmode` | Becoming god, becoming mortal | |
| `crush_l/r` | Animal or enemy crushed in the hand | |
| `convert` | Animal turned into a warrior | |
| `companion` | Companion appears | |
| `teleport` | The game moves the player to another place in the same level | |
| `travel` | Leaving a level or loading space appears, not after a death | |
| `questcomplete` | Main or side quest completed | |
| `loot` | Item goes into the inventory | |
| `explosionnearby` | The camera shakes, but not from a hit on the player, or a barrel explodes and hits an enemy | 0.5 for light shakes, 0.3 - 1.0 by distance for barrels |
| `godhit_l/r` | God hits an enemy with the hand | |
| `stomp` | God smashes the hand on the ground, mortal stomps | |
| `dash` | Mortal dashes | angle of the movement |

## How it works

The mod has no hooks. It reads the player, the hands and the weapons in them about 20 to 30 times per second and compares the values with the last pass.

**Level changes:** the player is taken from the engine's local player at every pass. The game's own functions are only called once the same player has been there for 3 seconds (`READY_MS`) and no loading screen is active. Until then, the mod only reads plain values. Version 0.2.0 didn't wait, and the game crashed when a level was loaded.

**Think twice before adding a hook:**
- As soon as there is one hook on a blueprint function, UE4SS 3.0.1 looks up the full name of every blueprint function that the game calls. On Unreal 4.19 that includes all calls between blueprints. Version 0.1.0 worked like that and froze the game on the calibration screen.
- Hooks on native functions (`/Script/...`) that are called by blueprints don't get the right parameters.
- `LoopAsync` and `ExecuteWithDelay` run in their own thread, but Lua isn't thread-safe. Each pass asks for the next one when it is done, so only one thread uses Lua at a time; a hook or a `LoopAsync` would break that.

**Worker threads:** in UE4SS 3.0.1, `ExecuteInGameThread` runs its callback at the next `ProcessEvent` call, and Unreal also makes those in worker threads, e.g. for animations. `lib\game_thread.dll` (source: `native\game_thread.c`) tells which thread it is, and the mod tries again if it is the wrong one. The `Timing` lines in the log show how often that happens.

**Closing the game:** UE4SS 3.0.1 can keep the game from ending after quitting. `game_thread.dll` tries to end the process then, see the comment in `native\game_thread.c`. So far this hasn't helped in the real game: the console window stayed open.

`configure_ue4ss.ps1` turns off the hooks of UE4SS itself and its sample mods. It keeps the original files as `*.bak`.

**Searching for objects** (`StaticFindObject`, `FindFirstOf`) takes up to 50 ms in a level, which drops several frames. The mod does it only at the start, for the local player, and reaches everything else from there.

**Property names** have to be fixed text in the code or in a table that stays. UE4SS 3.0.1 remembers the memory address of every name that is used as `object[name]`, and reads it again later. If the name was put together (`"Left" .. x`, `gmatch`, ...) and Lua has thrown it away by then, the game crashes after some minutes.

**Arrays:** never read an index outside of `1..GetArrayNum()`. UE4SS 3.0.1 makes the array of the game longer in that case.

**Hits** are read from the enemies in the game mode's unit lists: each one knows when and by what it was hit last.

Enemies use the same weapon classes as the player. The mod only looks at weapons that are or were in the player's hands.

## Building

Open `AsgardsWrath_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `Mods\AsgardsWrath_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- runs `ue4ss\configure_ue4ss.ps1`
- adds the mod to `mods.txt` if needed
- creates `release\AsgardsWrath_bhaptics.zip`

For a release:
- `APP_ID` and `API_KEY` at the top of `scripts\main.lua` have to be set
- `MOD_VERSION` has to match the release tag
- `DEBUG` has to be `false`

## Debugging

With `DEBUG = true`, effects, changed values and the time needed per pass (`Timing`) are written to `Win64\UE4SS.log`. With `WATCH = true` as well, there are also lines with `Watch`. These are values that might tell about effects that can't be detected yet. A value that changes very often is muted for a while.

Without `APP_ID` and `API_KEY`, the mod only logs its effects and doesn't connect to the bHaptics Player.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
