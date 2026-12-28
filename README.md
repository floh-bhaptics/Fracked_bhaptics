# Fracked_bhaptics
bhaptics support for FRACKED (Steam version)

## Installation
1. Download [UE4SS v3.0.1](https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip) and unzip the contents into the folder `Black\Binaries\Win64` in your game folder (in Steam, right-click the game and go to "Manage" → "Browse local files"). You should then have `dwmapi.dll` next to `Fracked-Win64-Shipping.exe`.
2. Download the [latest release](https://github.com/floh-bhaptics/Fracked_bhaptics/releases/latest/download/Fracked_bhaptics.zip) of the mod, unzip it anywhere and run `Install.bat`. It finds the game (or asks you for the folder) and copies the mod into it.
3. Start the bHaptics Player, then the game. There should be a heartbeat on startup to show you that the mod is working.

## Supported effects
- **Weapons:** recoil, reloading, cocking
- **Damage:** hits with direction, heartbeat at low health, healing, death
- **Explosions nearby**
- **Hands:** climbing, grabbing cover, ziplines, everything else you grab
- **Skiing:** speed, turning, landing, crashing
