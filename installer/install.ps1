# NEEDLE CREW - co-op for Find The Needle (based on NEEDLE PARTY by Luna and Lolfa) - installer
# Based on AleDev11's FindTheNeedle-Coop-Mod (MIT). Unofficial mod.
#
#   install.ps1              install / update
#   install.ps1 -Uninstall   remove this mod (old mods stay in the backup folder)
#   install.ps1 -GameDir X   use this game folder instead of looking it up
#
# Old multiplayer mods are not destroyed: they are moved to
# <game>\mods_backup\<date>\ together with a copy of override.cfg.
param(
    [switch]$Uninstall,
    [string]$GameDir = "",
    [switch]$NoPause,
    [switch]$SkipRunningCheck   # for testing on a copy of the game folder
)
$ErrorActionPreference = "Stop"
$ModName   = "needle_party"
$Autoload  = 'MPMod="*mods/needle_party/mp.gd"'
$AppId     = "5160800"
$Here      = Split-Path -Parent $MyInvocation.MyCommand.Path
$Src       = Join-Path (Split-Path -Parent $Here) "mods\$ModName"
# the version comes from the mod itself, so the texts below never go stale
$ModVersion = "?"
try {
    $vm = Select-String -LiteralPath (Join-Path $Src "mp.gd") -Pattern 'const VERSION := "([^"]+)"' | Select-Object -First 1
    if ($vm) { $ModVersion = $vm.Matches[0].Groups[1].Value }
} catch {}
# Smart App Control / WDAC machines run this script in Constrained Language Mode: no
# .NET objects or methods. Every such step has a plain PowerShell fallback (see Read-Lines / Write-Text).
$Utf8      = $null
try { $Utf8 = New-Object System.Text.UTF8Encoding $false } catch { $Utf8 = $null }
$Clm       = $ExecutionContext.SessionState.LanguageMode -ne "FullLanguage"

function Read-Lines([string]$path) {
    if (-not $Clm) { try { return [IO.File]::ReadAllLines($path) } catch { } }
    return @(Get-Content -LiteralPath $path -Encoding UTF8)
}

function Write-Text([string]$path, [string]$text) {
    if (-not $Clm -and $Utf8 -ne $null) {
        try { [IO.File]::WriteAllText($path, $text, $Utf8); return } catch { }
    }
    # no .NET: UTF-8 without a byte order mark is not possible with Set-Content in Windows PowerShell 5,
    # so plain ASCII (override.cfg is ASCII; anything else becomes "?")
    Set-Content -LiteralPath $path -Value $text -Encoding ASCII -NoNewline
}

function Say($msg, $color = "Gray") {
    # something to say in the middle of a step: it goes on its own line
    if ($script:StepOpen) { Write-Host ""; $script:StepOpen = $false }
    Write-Host $msg -ForegroundColor $color
}
# ---------------------------------------------------------------- how it looks
function Pause-Art($ms) { if (-not $NoPause) { Start-Sleep -Milliseconds $ms } }

function Show-Art($lines, $colors) {
    for ($i = 0; $i -lt $lines.Count; $i++) {
        Write-Host $lines[$i] -ForegroundColor $colors[$(if ($i -lt $colors.Count - 1) { $i } else { $colors.Count - 1 })]
        Pause-Art 22
    }
}

function Show-Band($color = "DarkYellow") { Say "  ══════════════════════════════════════════════════════════════════" $color }

function Show-Banner {
    try { if (-not $NoPause) { Clear-Host } } catch {}
    Say ""
    Show-Band
    Say ""
    Show-Art @(
        '     ███╗   ██╗███████╗███████╗██████╗ ██╗     ███████╗',
        '     ████╗  ██║██╔════╝██╔════╝██╔══██╗██║     ██╔════╝',
        '     ██╔██╗ ██║█████╗  █████╗  ██║  ██║██║     █████╗  ',
        '     ██║╚██╗██║██╔══╝  ██╔══╝  ██║  ██║██║     ██╔══╝  ',
        '     ██║ ╚████║███████╗███████╗██████╔╝███████╗███████╗',
        '     ╚═╝  ╚═══╝╚══════╝╚══════╝╚═════╝ ╚══════╝╚══════╝',
        '               ██████╗██████╗ ███████╗██╗    ██╗',
        '              ██╔════╝██╔══██╗██╔════╝██║    ██║',
        '              ██║     ██████╔╝█████╗  ██║ █╗ ██║',
        '              ██║     ██╔══██╗██╔══╝  ██║███╗██║',
        '              ╚██████╗██║  ██║███████╗╚███╔███╔╝',
        '               ╚═════╝╚═╝  ╚═╝╚══════╝ ╚══╝╚══╝ '
    ) @("Yellow", "Yellow", "Yellow", "DarkYellow", "DarkYellow", "DarkGray", "White", "White", "Yellow", "Yellow", "DarkYellow", "DarkGray")
    Say ""
}

# A box 66 wide: the first line bright, the rest dimmer, each centred and cut to fit.
function Show-Title([string[]]$lines) {
    Say "  ╔══════════════════════════════════════════════════════════════════╗" "Yellow"
    $first = $true
    foreach ($t in $lines) {
        if ($t.Length -gt 64) { $t = $t.Substring(0, 64) }
        Say ("  ║" + $t.PadLeft(33 + [int]($t.Length / 2)).PadRight(66) + "║") $(if ($first) { "Yellow" } else { "DarkYellow" })
        $first = $false
    }
    Say "  ╚══════════════════════════════════════════════════════════════════╝" "Yellow"
    Say ""
}

$script:StepNo = 0
$script:StepOpen = $false

# A step's bar fills when the work behind it is really done.
function Close-Step {
    if (-not $script:StepOpen) { return }
    $script:StepOpen = $false
    Write-Host " [" -NoNewline -ForegroundColor DarkGray
    for ($i = 0; $i -lt 16; $i++) { Write-Host "█" -NoNewline -ForegroundColor Yellow; Pause-Art 14 }
    Write-Host "] " -NoNewline -ForegroundColor DarkGray
    Write-Host "OK" -ForegroundColor Green
}

function Step($text) {
    Close-Step
    $script:StepNo++
    Write-Host "  [$($script:StepNo)/3] " -NoNewline -ForegroundColor Yellow
    Write-Host $text.PadRight(32) -NoNewline -ForegroundColor White
    $script:StepOpen = $true
}

function Show-Finish($title, $color) {
    Close-Step
    Say ""
    Say "   *    .        +        .    *       .       +     .        *    ." "Yellow"
    Say "  ╔══════════════════════════════════════════════════════════════════╗" $color
    Say ("  ║" + $title.PadLeft(33 + [int]($title.Length / 2)).PadRight(66) + "║") $color
    Say "  ╚══════════════════════════════════════════════════════════════════╝" $color
    Say "   .    +        *        .    +       *       .     +        .    *" "Yellow"
    Say ""
}

function Done($code) { if (-not $NoPause) { Read-Host "Press Enter to close" | Out-Null }; exit $code }

function Find-Game {
    if ($GameDir -ne "") { return $GameDir }
    # run from inside the game folder?
    foreach ($d in @($Here, (Split-Path -Parent $Here))) {
        if (Test-Path -LiteralPath (Join-Path $d "FindTheNeedle.exe")) { return $d }
    }
    $roots = @()
    foreach ($key in @("HKCU:\Software\Valve\Steam", "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam")) {
        try {
            $p = Get-ItemProperty $key -ErrorAction Stop
            foreach ($v in @($p.SteamPath, $p.InstallPath)) { if ($v) { $roots += ($v -replace "/", "\") } }
        } catch {}
    }
    $roots += "${env:ProgramFiles(x86)}\Steam"
    $libs = @()
    # (Join-Path stops the script on a drive that is not there, an unplugged disk with a library on it)
    foreach ($r in ($roots | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        $libs += $r
        $vdf = Join-Path $r "steamapps\libraryfolders.vdf"
        if (Test-Path -LiteralPath $vdf) {
            # (no [regex]: Constrained Language Mode)
            foreach ($vl in (Get-Content -LiteralPath $vdf -Encoding UTF8)) {
                if ($vl -match '"path"\s+"([^"]+)"') { $libs += ($Matches[1] -replace "\\\\", "\") }
            }
        }
    }
    foreach ($lib in ($libs | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $lib)) { continue }
        $acf = Join-Path $lib "steamapps\appmanifest_$AppId.acf"
        if (Test-Path -LiteralPath $acf) {
            if ((Get-Content -LiteralPath $acf -Raw) -match '"installdir"\s+"([^"]+)"') {
                $d = Join-Path $lib ("steamapps\common\" + $Matches[1])
                if (Test-Path -LiteralPath (Join-Path $d "FindTheNeedle.exe")) { return $d }
            }
        }
    }
    return ""
}

# An old multiplayer mod: any folder in mods\ that carries an mp.gd, or whose
# name says multiplayer / coop / mp and whose scripts do.
function Test-OldMpMod($dir) {
    if ($dir.Name -eq $ModName) { return $false }
    if ($dir.Name -match '(?i)(^|[^a-z])(multi(player)?|co-?op|mp|netplay|online)([^a-z]|$)|(?-i)(Multi[pP]layer|Co-?[oO]p|Net[pP]lay|Online)([^a-z]|$)' -and
        (Get-ChildItem -LiteralPath $dir.FullName -Recurse -Filter "*.gd" -ErrorAction SilentlyContinue | Select-String -Pattern 'multiplayer|@rpc' -List | Select-Object -First 1)) { return $true }
    return [bool](Get-ChildItem -LiteralPath $dir.FullName -Recurse -Filter "mp.gd" -ErrorAction SilentlyContinue | Select-Object -First 1)
}

# override.cfg as an ordered list of sections, each a list of lines.
function Read-Cfg($path) {
    $sections = @()
    $cur = @{ name = ""; lines = @() }
    $sections += $cur
    if (Test-Path -LiteralPath $path) {
        foreach ($line in (Read-Lines $path)) {
            if ($line -match '^\s*\[([^\]]+)\]\s*$') {
                $cur = @{ name = $Matches[1]; lines = @() }
                $sections += $cur
            } else {
                $cur.lines += $line
            }
        }
    }
    return ,$sections
}

# The game reads every section of that name and the last value wins: the later ones go into the first.
function Get-Section($sections, $name) {
    $first = $null
    foreach ($s in $sections) {
        if ($s.name -ne $name) { continue }
        if ($null -eq $first) { $first = $s } else { $first.lines += $s.lines; $s.lines = @() }
    }
    if ($null -ne $first) { return $first }
    $s = @{ name = $name; lines = @() }
    $script:sections += $s   # the caller's list (script scope: plain arrays, no ArrayList in Constrained Language Mode)
    return $s
}

function Write-Cfg($sections, $path) {
    $out = @()
    foreach ($s in $sections) {
        $all = @($s.lines | ForEach-Object { $_ })
        $n = $all.Count
        while ($n -gt 0 -and $all[$n - 1].Trim() -eq "") { $n-- }
        $first = 0
        while ($first -lt $n -and $all[$first].Trim() -eq "") { $first++ }
        $body = @(); if ($n -gt $first) { $body = @($all[$first..($n - 1)]) }
        if ($body.Count -eq 0) { continue }
        if ($out.Count -gt 0) { $out += "" }
        if ($s.name -ne "") { $out += ("[" + $s.name + "]"); $out += "" }
        foreach ($l in $body) { $out += $l }
    }
    Write-Text $path (($out -join "`r`n") + "`r`n")
}

# ---------------------------------------------------------------- main
Show-Banner
Show-Title @("NEEDLE CREW  v$ModVersion  -  co-op for Find The Needle", "made by HyperVize", "based on NEEDLE PARTY by Luna and Lolfa", "and AleDev11's co-op mod (MIT)")

$game = Find-Game
if ($game -eq "" -or -not (Test-Path -LiteralPath (Join-Path $game "FindTheNeedle.exe"))) {
    Say "Could not find Find The Needle. Put this folder next to FindTheNeedle.exe" "Red"
    Say "or run:  install.bat -GameDir ""C:\path\to\the\game""" "Red"
    Done 1
}
Say "  Game folder: $game" "DarkGray"
Say ""

if (-not $SkipRunningCheck -and (Get-Process -Name "FindTheNeedle" -ErrorAction SilentlyContinue)) {
    Say "The game is running. Close it first, then run the installer again." "Red"
    Done 1
}

$mods   = Join-Path $game "mods"
$cfg    = Join-Path $game "override.cfg"
$stamp  = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$backup = Join-Path $game "mods_backup\$stamp"

if (-not $Uninstall -and -not (Test-Path -LiteralPath (Join-Path $Src "mp.gd"))) {
    Say "Mod files not found at $Src - keep the installer folder next to the mods folder." "Red"
    Done 1
}

# the zip unpacked straight into the game folder: the mod is in its place already, nothing to move or copy
$target  = Join-Path $mods $ModName
$inPlace = -not $Uninstall -and (Test-Path -LiteralPath $target) -and ((Get-Item -LiteralPath $target).FullName -eq (Get-Item -LiteralPath $Src).FullName)

$moved = @()   # [from, to] pairs, for the rollback
$copied = $false
try {
    New-Item -ItemType Directory -Force $backup | Out-Null
    if (Test-Path -LiteralPath $cfg) { Copy-Item -LiteralPath $cfg (Join-Path $backup "override.cfg") }
} catch {
    Say "This folder cannot be written: $($_.Exception.Message)" "Red"
    Say "Nothing was changed." "Yellow"
    Done 1
}

try {
    Step $(if ($Uninstall) { "Moving the mod to the backup" } else { "Clearing out old versions" })
    # 1. old multiplayer mods (and our own older copy, so an update starts
    #    clean) go to the backup, never straight to the bin
    $removed = @()
    if (Test-Path -LiteralPath $mods) {
        foreach ($d in Get-ChildItem -LiteralPath $mods -Directory) {
            $isOurs = $d.Name -eq $ModName
            if ($isOurs -and $inPlace) { continue }
            if ($isOurs -or (-not $Uninstall -and (Test-OldMpMod $d))) {
                $dest = Join-Path $backup ("mods\" + $d.Name)
                New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
                Move-Item -LiteralPath $d.FullName $dest
                $moved += ,@($d.FullName, $dest)
                if (-not $isOurs) { $removed += $d.Name; Say "  removed old multiplayer mod: mods\$($d.Name)  (kept in backup)" "DarkGray" }
            }
        }
    }
    # older demo versions wrote this next to the exe
    $appidTxt = Join-Path $game "steam_appid.txt"
    if (Test-Path -LiteralPath $appidTxt) {
        Move-Item -LiteralPath $appidTxt (Join-Path $backup "steam_appid.txt")
        $moved += ,@($appidTxt, (Join-Path $backup "steam_appid.txt"))
        Say "  removed old steam_appid.txt" "DarkGray"
    }

    Step "Setting up the game"
    # 2. override.cfg: drop every multiplayer autoload, add ours; keep the
    #    game's own settings (graphics etc.) exactly as they are
    $sections = Read-Cfg $cfg
    $auto = Get-Section $sections "autoload"
    $keep = @()
    foreach ($l in $auto.lines) {
        $t = $l.Trim()
        if ($t -eq "") { continue }
        $drop = $false
        # ours, a multiplayer mod's we have just moved, or one's whose folder somebody has deleted by hand
        if ($t -match '^MPMod\s*=' -and (-not $Uninstall -or $t -match "mods/$ModName/")) { $drop = $true }
        elseif (-not $Uninstall -and $t -match '(?i)"\*?(res://)?mods/mp\.gd"') { $drop = $true }
        elseif (-not $Uninstall -and $t -match '(?i)"\*?(?:res://)?(mods/[^"]*(?:multi|co-?op|/mp)[^"]*)"' -and -not (Test-Path -LiteralPath (Join-Path $game $Matches[1]))) { $drop = $true }
        else { foreach ($r in $removed) { if ($t.ToLower().Contains(("mods/$r/").ToLower())) { $drop = $true } } }
        if ($drop) { if ($t -notmatch 'needle_party') { Say "  removed autoload: $t" "DarkGray" } } else { $keep += $l }
    }
    if (-not $Uninstall) { $keep += $Autoload }
    $auto.lines = $keep

    # script call stacks, so a log says which script an error or a crash came from.
    # Uninstalling takes it out.
    $debug = Get-Section $sections "debug"
    $dk = @()
    foreach ($l in $debug.lines) { if ($l.Trim() -notmatch '^settings/gdscript/always_track_call_stacks\s*=') { $dk += $l } }
    if (-not $Uninstall) { $dk += "settings/gdscript/always_track_call_stacks=true" }
    $debug.lines = $dk

    $steam = Get-Section $sections "steam"
    $sk = @()
    foreach ($l in $steam.lines) { if ($l.Trim() -notmatch '^multiplayer_peer/max_channels\s*=') { $sk += $l } }
    # GodotSteam defaults to 4 channels; the mod uses more (see mp_steam.gd)
    if (-not $Uninstall) { $sk += "multiplayer_peer/max_channels=16" }
    $steam.lines = $sk
    Write-Cfg $sections $cfg

    Step $(if ($Uninstall) { "Finishing" } else { "Copying NEEDLE CREW" })
    # 3. copy the mod
    if (-not $Uninstall -and -not $inPlace) {
        New-Item -ItemType Directory -Force $mods | Out-Null
        $copied = $true
        Copy-Item -LiteralPath $Src (Join-Path $mods $ModName) -Recurse -Force
    }
} catch {
    Say ""
    Say "Something went wrong: $($_.Exception.Message)" "Red"
    Say "Putting everything back the way it was..." "Yellow"
    if ($copied) { Remove-Item -LiteralPath (Join-Path $mods $ModName) -Recurse -Force -ErrorAction SilentlyContinue }
    for ($k = $moved.Count - 1; $k -ge 0; $k--) {
        try { Move-Item -LiteralPath $moved[$k][1] $moved[$k][0] -Force } catch { Say "  could not restore $($moved[$k][0])" "Red" }
    }
    $bcfg = Join-Path $backup "override.cfg"
    if (Test-Path -LiteralPath $bcfg) { Copy-Item -LiteralPath $bcfg $cfg -Force } elseif (Test-Path -LiteralPath $cfg) { Remove-Item -LiteralPath $cfg -Force }
    Say "Nothing was changed. Backup folder: $backup" "Yellow"
    Done 1
}

# no binary stays in the mod folder (test builds had some)
if (-not $Uninstall) {
    Remove-Item -LiteralPath (Join-Path $mods "$ModName/native") -Recurse -Force -ErrorAction SilentlyContinue
}

if ($Uninstall) {
    Show-Finish "UNINSTALLED  -  your saves are untouched" "Green"
    Say "  Backup: $backup" "DarkGray"
    Say ""
    Done 0
}
Show-Finish "INSTALLED  -  TIME TO FIND THE NEEDLE!" "Green"
Say "  NEEDLE CREW installed - smooth belts on" "Green"
Say "  >> Start the game FROM STEAM: the main menu shows NEEDLE CREW." "White"
Say "  >> Everyone in the session needs this same version ($ModVersion)." "White"
Say "  >> F9 in the game opens the panel." "White"
Say ""
Say "  Game updates can reset override.cfg - just run install.bat again." "DarkGray"
Say "  Backup of anything replaced: $backup" "DarkGray"
Say ""
Done 0