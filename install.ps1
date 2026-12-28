# Installs the mod into FRACKED. Called by Install.bat.
# With -GameWin64, into that folder without searching (used by build\deploy.ps1).
param([string]$GameWin64 = "")

$ErrorActionPreference = "Stop"
$modName  = "Fracked_bhaptics"
$gameExe  = "Fracked-Win64-Shipping.exe"
$subDir   = "steamapps\common\Fracked\Black\Binaries\Win64"
$ue4ssUrl = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip"

$dir = $GameWin64
if (-not $dir) {
    # Libraries as listed by Steam, and the usual places
    $steam = @()
    foreach ($key in "HKCU:\Software\Valve\Steam", "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam") {
        $entry = Get-ItemProperty $key -ErrorAction SilentlyContinue
        if ($entry) { $steam += $entry.SteamPath; $steam += $entry.InstallPath }
    }
    $libraries = @($steam | Where-Object { $_ })
    foreach ($path in @($libraries)) {
        $list = "$path\steamapps\libraryfolders.vdf"
        if (Test-Path -LiteralPath $list) {
            $libraries += Select-String -LiteralPath $list -Pattern '"path"\s+"([^"]+)"' |
                ForEach-Object { $_.Matches[0].Groups[1].Value.Replace("\\", "\") }
        }
    }
    $libraries += "C:\Program Files (x86)\Steam"
    foreach ($drive in "C", "D", "E", "F", "G", "H", "I", "J", "K") {
        foreach ($folder in "SteamLibrary", "Steam", "Games\Steam", "Games\SteamLibrary") { $libraries += "${drive}:\$folder" }
    }
    $dir = $libraries | ForEach-Object { "$_\$subDir" } |
        Where-Object { Test-Path -LiteralPath "$_\$gameExe" } | Select-Object -First 1
    if (-not $dir) {
        Write-Host "Could not find the game. Please enter the full path of its Win64 folder,"
        Write-Host "for example D:\SteamLibrary\$subDir"
        $dir = "$(Read-Host 'Path (or just Enter to stop)')".Trim('" ')
        if (-not $dir) { exit 1 }
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $dir $gameExe))) { Write-Warning "$gameExe not found in $dir"; exit 1 }
Write-Host "Game: $dir"

if (-not (Test-Path -LiteralPath (Join-Path $dir "dwmapi.dll")) -or -not (Test-Path -LiteralPath (Join-Path $dir "UE4SS-settings.ini"))) {
    Write-Warning "UE4SS v3.0.1 is not installed there. Unzip this file into the folder and run the installer again:"
    Write-Host "  $ue4ssUrl"
    exit 1
}

$target = Join-Path (Join-Path (Join-Path $dir "Mods") $modName) "Scripts"
New-Item -ItemType Directory -Force $target | Out-Null
foreach ($file in "scripts/main.lua", "lib/bhaptics_library.dll", "lib/bhaptics_wrapper.dll", "lib/game_thread.dll", "lib/memory_reader.dll") {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $target -Force
}
& (Join-Path $PSScriptRoot "ue4ss/configure_ue4ss.ps1") -GameWin64 $dir

# Add the mod to mods.txt, before the Keybinds block, which UE4SS wants to stay last
$modsTxt = Join-Path (Join-Path $dir "Mods") "mods.txt"
$lines = @()
if (Test-Path -LiteralPath $modsTxt) { $lines = @(Get-Content -LiteralPath $modsTxt) }
if (-not ($lines -match "^\s*$modName\s*:")) {
    $before = @(); $after = @()
    foreach ($line in $lines) {
        if ($after.Count -gt 0 -or $line -match "Built-in keybinds") { $after += $line } else { $before += $line }
    }
    Set-Content -LiteralPath $modsTxt -Value ($before + "$modName : 1" + $after) -Encoding ASCII
}
Write-Host ""
Write-Host "Installed. Start the bHaptics Player, then launch the game normally and wait for the heartbeat."
exit 0
