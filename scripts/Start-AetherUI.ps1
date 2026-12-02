[CmdletBinding()]
param(
    [string]$GameRoot = "",
    [string]$GodotExe = "",
    [string]$PatchDir = "",
    [switch]$AutoLaunch,
    [switch]$Silent
)
$ErrorActionPreference = "Stop"
$aetherRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$projectPath = Join-Path $aetherRoot "apps/godot_app"
$extensionPath = Join-Path $projectPath "bin/windows/release/aether_kiri_godot.dll"
if (!(Test-Path -LiteralPath $extensionPath -PathType Leaf)) { throw "Build the Release aether_kiri_godot target before starting this UI." }
if (!$GodotExe) {
    $nativeHost = Join-Path $aetherRoot "out/godot/windows/release/Aether.exe"
    if (Test-Path -LiteralPath $nativeHost) {
        $GodotExe = $nativeHost
    } elseif ($env:GODOT_BIN) {
        $GodotExe = $env:GODOT_BIN
    } else {
        $GodotExe = (Get-Command godot -ErrorAction Stop).Source
    }
}
$godotPath = (Resolve-Path -LiteralPath $GodotExe).Path
$gamePath = if ($GameRoot) { (Resolve-Path -LiteralPath $GameRoot).Path } elseif ($AutoLaunch) { (Resolve-Path -LiteralPath "D:/ollama/WA2/game/WHITE ALBUM2").Path }
if ($gamePath -and !(Test-Path -LiteralPath (Join-Path $gamePath "script.pak") -PathType Leaf)) { throw "GameRoot must contain the installed game script.pak." }
$previousPatch = $env:AETHER_WA2_PATCH_DIR
$previousSilent = $env:AETHER_WA2_SILENT
try {
    if ($PatchDir) { $env:AETHER_WA2_PATCH_DIR = (Resolve-Path -LiteralPath $PatchDir).Path }
    if ($Silent) { $env:AETHER_WA2_SILENT = "1" }
    $launchArgs = @("--path", $projectPath, "--rendering-method", "gl_compatibility", "--resolution", "1280x720")
    if ($gamePath) { $launchArgs += @("--", "--wa2-game-root", $gamePath) }
    if ($AutoLaunch) { $launchArgs += "--wa2-auto-launch" }
    Write-Host "Opening the Aether library UI."
    & $godotPath @launchArgs
    $launchCode = $LASTEXITCODE
} finally {
    $env:AETHER_WA2_PATCH_DIR = $previousPatch
    $env:AETHER_WA2_SILENT = $previousSilent
}
exit $launchCode
