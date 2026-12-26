# Builds the Windows yuzu.exe and packs dist/yuzu-<version>-windows-<arch>.zip
# usage: powershell -File scripts/build-windows.ps1 [-SkipTests]
param(
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

# Git for Windows checks symlinks out as links when Developer Mode is on. If a checkout
# left the link target as file text, copy the real shared sources into place for this build.
foreach ($name in @("ArchiveRules.swift", "Markdown.swift", "OutputNamer.swift")) {
    $shared = Join-Path "linux\Sources\YuzuLinuxCore\Shared" $name
    $source = Join-Path "Yuzu\Jobs" $name
    $text = Get-Content $shared -Raw -ErrorAction SilentlyContinue
    if (-not $text -or $text -notmatch "import Foundation") {
        Copy-Item $source $shared -Force
    }
}

function Find-Swift {
    $cmd = Get-Command swift -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $roots = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Swift"),
        "C:\Library\Developer\Toolchains",
        (Join-Path ${env:ProgramFiles} "Swift")
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $hit = Get-ChildItem $root -Recurse -Filter swift.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match "\\usr\\bin\\swift.exe$" } |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    throw "swift.exe was not found. Install the Swift toolchain from https://www.swift.org/install/windows/"
}

$swift = Find-Swift
$swiftDir = Split-Path $swift -Parent
$runtimeBin = Get-ChildItem (Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes") -Recurse -Filter swiftCore.dll -ErrorAction SilentlyContinue |
    Select-Object -First 1 -ExpandProperty DirectoryName
$env:PATH = "$swiftDir;$runtimeBin;$env:PATH"

# The Swift installer writes SDKROOT to the user environment. A shell opened before
# install, and some CI steps, do not see it yet.
if (-not $env:SDKROOT) {
    $userSdk = [Environment]::GetEnvironmentVariable("SDKROOT", "User")
    if ($userSdk) { $env:SDKROOT = $userSdk }
}
if (-not $env:SDKROOT) {
    $sdk = Get-ChildItem (Join-Path $env:LOCALAPPDATA "Programs\Swift\Platforms") -Recurse -Directory -Filter "Windows.sdk" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($sdk) { $env:SDKROOT = $sdk.FullName }
}
if ($env:SDKROOT) { $env:SDKROOT = $env:SDKROOT.Trim().TrimEnd('\') }
if (-not $env:SDKROOT -or -not (Test-Path $env:SDKROOT)) { throw "SDKROOT is not set. Reinstall the Swift toolchain." }

# Swift's linker needs the Visual Studio LIB, INCLUDE and PATH. Importing `set` into
# PowerShell drops values, so re-launch this script from a developer prompt.
if (-not (Get-Command link.exe -ErrorAction SilentlyContinue)) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) { throw "Visual Studio C++ build tools were not found." }
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    $dev = Join-Path $vs "Common7\Tools\VsDevCmd.bat"
    if (-not (Test-Path $dev)) { throw "VsDevCmd.bat was not found." }
    $skip = if ($SkipTests) { "-SkipTests" } else { "" }
    $sdk = $env:SDKROOT.Trim().TrimEnd('\')
    $inner = "call `"$dev`" -arch=amd64 && set `"SDKROOT=$sdk`" && powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $skip"
    cmd /c $inner
    exit $LASTEXITCODE
}

$yml = Get-Content project.yml -Raw
if ($yml -notmatch 'MARKETING_VERSION: "([^"]+)"') { throw "MARKETING_VERSION missing from project.yml" }
$version = $Matches[1]
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }

if (-not $SkipTests) {
    & $swift test
    if ($LASTEXITCODE -ne 0) { throw "swift test failed" }
}

& $swift build -c release --static-swift-stdlib --product yuzu
if ($LASTEXITCODE -ne 0) { throw "swift build failed" }

$binDir = (& $swift build -c release --static-swift-stdlib --show-bin-path).Trim()
$exe = Join-Path $binDir "yuzu.exe"
if (-not (Test-Path $exe)) { throw "yuzu.exe was not produced at $exe" }

$stageName = "yuzu-$version-windows-$arch"
$stage = Join-Path "build\windows" $stageName
if (Test-Path "build\windows") { Remove-Item "build\windows" -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null
New-Item -ItemType Directory -Path dist -Force | Out-Null

$stagedExe = Join-Path $stage "yuzu.exe"
Copy-Item $exe $stagedExe
$strip = Join-Path $swiftDir "llvm-strip.exe"
if (Test-Path $strip) { & $strip $stagedExe }
Copy-Item "windows\packaging\install.ps1" $stage
Copy-Item "LICENSE" $stage
Copy-Item "docs\windows.md" (Join-Path $stage "README.txt")

# The static Swift runtime still needs the Visual C++ library. Ship the DLLs next to the exe
# so a PC without the redistributable can start yuzu.
foreach ($dll in @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll")) {
    $src = Join-Path $env:SystemRoot "System32\$dll"
    if (Test-Path $src) { Copy-Item $src $stage }
}

$cli = & (Join-Path $stage "yuzu.exe") --version
Write-Host $cli
if ($cli -notmatch [regex]::Escape($version)) { throw "cli version '$cli' does not match project.yml $version" }

$zip = Join-Path "dist" "$stageName.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path $stage -DestinationPath $zip

$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $stageName.zip" | Set-Content -Path "dist\yuzu-windows.sha256" -Encoding ascii
Get-ChildItem dist | Format-Table Name, Length
