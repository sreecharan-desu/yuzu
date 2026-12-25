# Installs yuzu for the current user. No administrator rights required.
# usage: powershell -ExecutionPolicy Bypass -File install.ps1
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$prefix = Join-Path $env:LOCALAPPDATA "Programs\Yuzu"
New-Item -ItemType Directory -Path $prefix -Force | Out-Null
Copy-Item (Join-Path $here "yuzu.exe") (Join-Path $prefix "yuzu.exe") -Force
Get-ChildItem $here -Filter "*.dll" | ForEach-Object {
    Copy-Item $_.FullName (Join-Path $prefix $_.Name) -Force
}

$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not $userPath) { $userPath = "" }
$parts = $userPath.Split(";", [System.StringSplitOptions]::RemoveEmptyEntries)
if ($parts -notcontains $prefix) {
    $next = if ($userPath.Trim().Length -eq 0) { $prefix } else { "$userPath;$prefix" }
    [Environment]::SetEnvironmentVariable("Path", $next, "User")
    Write-Host "added $prefix to your user PATH. Open a new terminal to run yuzu."
} else {
    Write-Host "yuzu is already on your user PATH."
}

$sendTo = Join-Path $env:APPDATA "Microsoft\Windows\SendTo"
New-Item -ItemType Directory -Path $sendTo -Force | Out-Null
$shortcutPath = Join-Path $sendTo "Convert with Yuzu.lnk"
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = Join-Path $prefix "yuzu.exe"
$shortcut.Arguments = "pick"
$shortcut.WorkingDirectory = $prefix
$shortcut.WindowStyle = 1
$shortcut.Description = "Convert files with Yuzu"
$shortcut.Save()

Write-Host "installed yuzu to $prefix\yuzu.exe"
Write-Host "right-click files and choose Send to > Convert with Yuzu"
Write-Host "LibreOffice, ImageMagick, FFmpeg, Pandoc and Poppler are optional. yuzu doctor shows what is installed."
& (Join-Path $prefix "yuzu.exe") doctor
if ($LASTEXITCODE -ne 0) { exit 0 }
