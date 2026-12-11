param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release",
    [switch]$System3,
    [switch]$XSystem35,
    [switch]$Rfvp,
    [switch]$N2System,
    [switch]$NativeOnly,
    [switch]$TestNative
)

$ErrorActionPreference = "Stop"

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or
    $env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    throw "The Flutter Windows build requires Windows and the Visual Studio x64 C++ toolchain."
}
if (-not $env:VCPKG_ROOT -or
    -not (Test-Path (Join-Path $env:VCPKG_ROOT "scripts/buildsystems/vcpkg.cmake"))) {
    throw "Set VCPKG_ROOT to a bootstrapped vcpkg checkout."
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "assets/godot") -PathType Container)) {
    throw "The shared Godot assets link is missing. Enable Windows Developer Mode and check out this repository with git core.symlinks=true."
}

function Invoke-BuildStep([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program exited with status $LASTEXITCODE."
    }
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
$nativeBuild = Join-Path $repoRoot "out/flutter-native/windows/x64"
$manifest = Join-Path $PSScriptRoot "native/windows"
$system3Enabled = if ($System3) { "ON" } else { "OFF" }
$xsystem35Enabled = if ($XSystem35) { "ON" } else { "OFF" }
$rfvpEnabled = if ($Rfvp) { "ON" } else { "OFF" }
$n2systemEnabled = if ($N2System) { "ON" } else { "OFF" }
$manifestFeatures = @()
$overlayPorts = @()
if ($XSystem35) { $manifestFeatures += "xsystem35" }
if ($N2System) {
    $manifestFeatures += "n2system"
    # The managed media bindings target FFmpeg 8. Use the bridge's existing ports.
    $overlayPorts += (Join-Path $repoRoot "vcpkg/ports/ffmpeg")
    $overlayPorts += (Join-Path $repoRoot "vcpkg/ports/openal-soft")
}
$platformFlags = @(
    "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
    "-DAETHERKIRI_ENABLE_ONSCRIPTER=ON",
    "-DAETHERKIRI_ENABLE_SYSTEM3=$system3Enabled",
    "-DAETHERKIRI_ENABLE_XSYSTEM35=$xsystem35Enabled",
    "-DAETHERKIRI_ENABLE_RFVP=$rfvpEnabled",
    "-DAETHERKIRI_ENABLE_N2SYSTEM=$n2systemEnabled",
    "-DAETHERKIRI_ENABLE_INTERNAL=OFF",
    "-DBUILD_NATIVE_HOST=ON",
    "-DBUILD_NATIVE_HOST_SHARED=ON",
    "-DBUILD_FLUTTER_WINDOWS_HOST=ON",
    "-DBUILD_GODOT_EXTENSION=OFF",
    "-DBUILD_TOOLS=OFF",
    "-DENABLE_TESTS=OFF",
    "-DVCPKG_MANIFEST_DIR=$manifest",
    "-DVCPKG_MANIFEST_FEATURES=$($manifestFeatures -join ';')",
    "-DVCPKG_OVERLAY_PORTS=$($overlayPorts -join ';')",
    "-DVCPKG_TARGET_TRIPLET=x64-windows-static-md",
    "-DVCPKG_HOST_TRIPLET=x64-windows"
)

if ($Rfvp) {
    $platformFlags += "-DAETHERKIRI_RFVP_RUST_TARGET=x86_64-pc-windows-msvc"
}

Invoke-BuildStep "cmake" (@("-S", $repoRoot, "-B", $nativeBuild,
    "-G", "Visual Studio 17 2022", "-A", "x64") + $platformFlags)
$build = @("--build", $nativeBuild, "--config", $Configuration, "--parallel")
Invoke-BuildStep "cmake" ($build + @("--target", "aether_native_host"))

$nativeHost = Join-Path $nativeBuild "bridge/native_host/$Configuration"
$n2systemStage = Join-Path $nativeHost "n2system-runtime"
if ($N2System) {
    $manifestFile = Join-Path $nativeBuild "n2system-runtime-publish-$Configuration.txt"
    $n2systemPublish = (Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestFile).Trim()
    foreach ($entry in @("aether_n2system.dll", "aether_n2system_media.dll", "OpenAL32.dll",
            "freetype.dll", "SDL3.dll", "swprintf.dll", "Fonts/aetherkiri-runtime-cjk.otf")) {
        if (-not $n2systemPublish -or -not (Test-Path -LiteralPath (Join-Path $n2systemPublish $entry) -PathType Leaf)) {
            throw "The N2System publish directory is missing $entry."
        }
    }
}
if (Test-Path -LiteralPath $n2systemStage) {
    Remove-Item -LiteralPath $n2systemStage -Recurse -Force
}
if ($N2System) {
    Copy-Item -LiteralPath $n2systemPublish -Destination $n2systemStage -Recurse
    $n2systemSource = Join-Path $repoRoot "packages/AetherN2System"
    $n2systemNotices = Join-Path $n2systemStage "licenses"
    $vcpkgShare = Join-Path $nativeBuild "vcpkg_installed/x64-windows-static-md/share"
    New-Item -ItemType Directory -Path $n2systemNotices -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $n2systemSource "LICENSE.TXT") -Destination (Join-Path $n2systemNotices "AetherN2System.txt")
    Copy-Item -LiteralPath (Join-Path $n2systemSource "THIRDPARTY.md") -Destination $n2systemNotices
    Copy-Item -LiteralPath (Join-Path $n2systemSource "third_party/FFmpeg.AutoGen/LICENSE.txt") -Destination (Join-Path $n2systemNotices "FFmpeg.AutoGen.txt")
    Copy-Item -LiteralPath (Join-Path $n2systemSource "third_party/OpenAL-CS/LICENSE") -Destination (Join-Path $n2systemNotices "OpenAL-CS.txt")
    foreach ($port in @("ffmpeg", "openal-soft")) {
        Copy-Item -LiteralPath (Join-Path $vcpkgShare "$port/copyright") -Destination (Join-Path $n2systemNotices "$port.txt")
    }
}

if ($TestNative) {
    Invoke-BuildStep "cmake" ($build + @("--target", "aether-runtime-playback-contract"))
    $contract = Join-Path $nativeBuild "bridge/native_host/$Configuration/aether-runtime-playback-contract.exe"
    $script = Join-Path $repoRoot "tests/fixtures/onscripter_smoke/interactive/0.txt"
    $font = Join-Path $repoRoot "apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf"
    $previousPath = $env:PATH
    try {
        $env:PATH = "$(Join-Path $nativeBuild "abi/$Configuration");$previousPath"
        Invoke-BuildStep $contract @($script, $font)
        Invoke-BuildStep "cmake" ($build + @("--target", "aether-n2system-playback-contract"))
        $n2systemContract = Join-Path $nativeHost "aether-n2system-playback-contract.exe"
        $n2systemFixture = Join-Path $repoRoot "tests/fixtures/n2system_smoke"
        $n2systemScratch = Join-Path ([IO.Path]::GetTempPath()) ("aether-n2system-" + [Guid]::NewGuid().ToString("N"))
        try {
            if ($N2System) {
                Invoke-BuildStep $n2systemContract @("write", $n2systemScratch, $n2systemFixture, $font)
                Invoke-BuildStep $n2systemContract @("restore", $n2systemScratch, $n2systemFixture, $font)
            } else {
                Invoke-BuildStep $n2systemContract @("off", $n2systemScratch, $n2systemFixture, $font)
            }
        } finally {
            if (Test-Path -LiteralPath $n2systemScratch) {
                Remove-Item -LiteralPath $n2systemScratch -Recurse -Force
            }
        }
        if ($Rfvp) {
            Invoke-BuildStep "cmake" ($build + @("--target", "aether-rfvp-playback-contract"))
            $rfvpContract = Join-Path $nativeBuild "bridge/native_host/$Configuration/aether-rfvp-playback-contract.exe"
            $scratch = Join-Path ([IO.Path]::GetTempPath()) ("aether-rfvp-" + [Guid]::NewGuid().ToString("N"))
            try {
                Invoke-BuildStep $rfvpContract @("write", $scratch, $font)
                Invoke-BuildStep $rfvpContract @("restore", $scratch, $font)
                $fixture = Get-ChildItem -LiteralPath $scratch -Filter "input.hcb" -File -Recurse
                Copy-Item -LiteralPath $fixture.FullName -Destination (Join-Path $nativeBuild "rfvp-input-fixture.hcb")
            } finally {
                if (Test-Path -LiteralPath $scratch) {
                    Remove-Item -LiteralPath $scratch -Recurse -Force
                }
            }
        }
    } finally {
        $env:PATH = $previousPath
    }
}

if (-not $NativeOnly) {
    $flutterProgram = "flutter"
    if ($env:FLUTTER_BIN) { $flutterProgram = $env:FLUTTER_BIN }
    Push-Location $PSScriptRoot
    try {
        Invoke-BuildStep $flutterProgram @("build", "windows", "--$($Configuration.ToLowerInvariant())")
    } finally {
        Pop-Location
    }
}
