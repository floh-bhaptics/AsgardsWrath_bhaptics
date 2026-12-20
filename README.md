# AsgardsWrath_bhaptics
bhaptics support for Asgard's Wrath

This is for the first game on PC (Rift store), not for Asgard's Wrath 2 on Quest.

## Installation
1. Download [UE4SS v3.0.1](https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip) and unzip the contents into the folder `Software\sanzaru-games-inc-wrath\WindowsNoEditor\WrathGame\Binaries\Win64` of your Oculus library. You should then have `dwmapi.dll`, `UE4SS.dll` and a folder `Mods` next to `WrathGame-Win64-Shipping.exe`.
2. Download the [latest release](https://github.com/floh-bhaptics/AsgardsWrath_bhaptics/releases/latest/download/AsgardsWrath_bhaptics.zip) of the mod, unzip it anywhere and run `Install.bat`. It finds the game (or asks you for the folder) and copies the mod into it.
3. Start the bHaptics Player, then the game. There should be a heartbeat on startup to show you that the mod is working.

## Supported effects
- **Damage:** hits and knockbacks with direction, death
- **Health:** heartbeat at low health, healing
- **Status effects:** fire, ice, shock, poison, bleeding, binding, curse
- **Melee:** hitting, blocking, perfect parries
- **Weapons:** throwing and catching, special attacks, bows, crossbows and staffs
- **Holsters:** hips and shoulders, drawing and putting away
- **God mode:** becoming god or mortal, crushing, turning animals into warriors
- **Movement:** dashing, stomping, being teleported
- **Surroundings:** explosions and earthquakes nearby
- **Adventure:** summoning a companion, traveling with the map, completing quests, collecting loot
