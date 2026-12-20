# AsgardsWrath_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each side.

| Event | Plays when | Intensity, direction |
|---|---|---|
| `heartbeat` | Mod connected; every second below 25 % health | |
| `impact` | Player is hit | 0.5 - 1.0 by damage, angle if known |
| `knockback` | Player is thrown back | angle if known |
| `explosionnearby` | Explosion within 25 m, does not have to hurt | 1.0 - 0.3 by distance |
| `death` | Player dies | |
| `heal` | Health rises | |
| `statusfire`, `statusice`, `statusshock`, `statuspoison`, `statusbleed`, `statusbind`, `statuscurse` | Repeated while the status effect lasts | |
| `holsterhip_l/r`, `unholsterhip_l/r` | Weapon put into or drawn from the holster on that hip | |
| `holstershoulder_l/r`, `unholstershoulder_l/r` | Same for the shoulders | |
| `meleehit_l/r` | Held weapon or fist hits an enemy | |
| `block_l/r` | Weapon or shield meets an enemy's weapon; projectile caught with the shield | 1.0, projectile 0.8 |
| `parry_l/r` | Perfect parry, on top of `block` | |
| `throw_l/r`, `catch_l/r` | Weapon thrown, called back into the hand | |
| `special_l/r` | Special attack of axe, smuggler's sword or giant's fist activated or switched | |
| `shoot_l/r` | Bow, crossbow or staff fired, every hand that holds it | |
| `stomp` | Stomp | |
| `godmode`, `mortalmode` | Becoming god, becoming mortal | |
| `godsense` | Golden wave in god mode | |
| `crush_l/r` | Animal or enemy crushed in the hand | |
| `godhit_l/r` | God slaps an enemy or smashes the ground | |
| `convert` | Animal turned into a warrior | |
| `companion` | Companion appears | |
| `travel` | Another map is loaded, not after a death | |
| `questcomplete` | Main or side quest completed | |
| `loot` | Item added to the inventory | |

## How it works

Health, player mode, status effects, the companion and the items in the hands are read from the player pawn (`PlayerGodPawn_BP_C`, the same one for god and mortal). Everything else uses hooks, mostly on blueprint functions.

The golden wave and the explosions are recognized by the sound the game plays (`PlayEvent...` of FMOD).

Enemies use the same weapon classes as the player. The mod tells them apart by what the player's hands hold.

## Building

Open `AsgardsWrath_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `Mods\AsgardsWrath_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- adds the mod to `mods.txt` if needed
- creates `release\AsgardsWrath_bhaptics.zip`

For a release:
- `APP_ID` and `API_KEY` at the top of `scripts\main.lua` have to be set
- `MOD_VERSION` has to match the release tag
- `DEBUG` has to be `false`

## Debugging

With `DEBUG = true`, every hook registration, effect, game sound and controller rumble is written to `Win64\UE4SS.log`. Functions in the list `WATCH` are only logged, to find out when the game calls them.

Without `APP_ID` and `API_KEY`, the mod only logs its effects and doesn't connect to the bHaptics Player.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
