param(
    [string]$GameDir = "",
    [switch]$ForceConfig
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot

if (-not $GameDir) {
    $candidates = New-Object System.Collections.Generic.List[string]
    $steamPath = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
    if ($steamPath) {
        $steamPath = $steamPath -replace "/", "\"
        $candidates.Add((Join-Path $steamPath "steamapps\common\MonsterHunterWilds"))
        $vdf = Join-Path $steamPath "steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) {
            $text = Get-Content $vdf -Raw
            foreach ($m in [regex]::Matches($text, '"path"\s+"([^"]+)"')) {
                $lib = $m.Groups[1].Value -replace '\\\\', '\'
                $candidates.Add((Join-Path $lib "steamapps\common\MonsterHunterWilds"))
            }
        }
    }
    foreach ($p in $candidates) {
        if (Test-Path (Join-Path $p "MonsterHunterWilds.exe")) {
            $GameDir = $p
            break
        }
    }
}

if (-not $GameDir -or -not (Test-Path (Join-Path $GameDir "MonsterHunterWilds.exe"))) {
    throw "Could not find MonsterHunterWilds.exe. Pass -GameDir 'X:\Path\To\MonsterHunterWilds'."
}

$dllSrc = Join-Path $repoRoot "build\MHWildsSteamPresence.dll"
if (-not (Test-Path $dllSrc)) {
    $dllSrc = Join-Path $repoRoot "reframework\plugins\MHWildsSteamPresence.dll"
}
if (-not (Test-Path $dllSrc)) {
    throw "MHWildsSteamPresence.dll not found. Run scripts\build.ps1 first or download a release."
}

$pluginsDir = Join-Path $GameDir "reframework\plugins"
$autorunDir = Join-Path $GameDir "reframework\autorun"
$dataDir = Join-Path $GameDir "reframework\data\MHWildsSteamPresence"
New-Item -ItemType Directory -Force -Path $pluginsDir | Out-Null
New-Item -ItemType Directory -Force -Path $autorunDir | Out-Null
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null

Copy-Item $dllSrc (Join-Path $pluginsDir "MHWildsSteamPresence.dll") -Force
Copy-Item (Join-Path $repoRoot "reframework\autorun\MHWildsSteamPresence.lua") (Join-Path $autorunDir "MHWildsSteamPresence.lua") -Force

$iniDst = Join-Path $dataDir "MHWildsSteamPresence.ini"
if ($ForceConfig -or -not (Test-Path $iniDst)) {
    Copy-Item (Join-Path $repoRoot "reframework\plugins\MHWildsSteamPresence.ini") $iniDst -Force
    Write-Host "[OK] Installed default INI: $iniDst"
} else {
    Write-Host "[INFO] Preserved existing INI: $iniDst (use -ForceConfig to overwrite)"
}

Write-Host "[OK] Installed MHWildsSteamPresence into $GameDir"
if (-not (Test-Path (Join-Path $GameDir "dinput8.dll"))) {
    Write-Warning "REFramework (dinput8.dll) was not detected in $GameDir. Please install REFramework first."
}
