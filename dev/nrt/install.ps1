# SPDX-License-Identifier: GPL-3.0-or-later
# Installs GPU Driver Release Tool for the current user: a Start-menu entry and a Desktop shortcut that start
# run.ps1 in this checkout. Nothing is copied, so the app always runs the checkout's own code. Moving the checkout
# needs install.ps1 again. This installs the release tool on the development computer. It never installs or touches
# the driver.
#
#   powershell -ExecutionPolicy Bypass -File dev\nrt\install.ps1                          # Start menu and Desktop
#   powershell -ExecutionPolicy Bypass -File dev\nrt\install.ps1 --no-desktop-shortcut    # Start-menu entry only
#   powershell -ExecutionPolicy Bypass -File dev\nrt\install.ps1 --uninstall              # remove them; the checkout, log and settings stay
#   powershell -ExecutionPolicy Bypass -File dev\nrt\install.ps1 --uninstall --purge      # also remove the log and the settings
#
# Run it as your own user, not as administrator. The shortcuts start run.ps1 in a hidden PowerShell window, with the
# icon written to %LOCALAPPDATA%\bc250-windows-driver\gpu-driver-release-tool, where the command log and the settings
# go too. Nothing goes in the registry.
$ErrorActionPreference = 'Stop'

$AppId = 'gpu-driver-release-tool'
$AppName = 'GPU Driver Release Tool'
$Project = 'bc250-windows-driver'
$App = $PSScriptRoot
$Repo = (Resolve-Path (Join-Path $App '..\..')).Path
$ProjectHome = Join-Path $env:LOCALAPPDATA $Project
$DataDir = Join-Path $ProjectHome $AppId
$Icon = Join-Path $DataDir "$AppId.ico"
$MenuEntry = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\$AppName.lnk"
$DesktopIcon = Join-Path ([Environment]::GetFolderPath('Desktop')) "$AppName.lnk"

function Info($text) { Write-Host '==> ' -ForegroundColor Magenta -NoNewline; Write-Host $text }
function Die($text) { Write-Host "ERROR: $text" -ForegroundColor Red; exit 1 }
function Usage { Get-Content -LiteralPath $PSCommandPath | Select-Object -Skip 1 -First 10 | ForEach-Object { $_ -replace '^# ?', '' } }

function Elevated {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Remove-IfThere($path) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}

function Remove-IfEmpty($folder) {
    if ((Test-Path -LiteralPath $folder) -and -not (Get-ChildItem -LiteralPath $folder -Force)) {
        Remove-Item -LiteralPath $folder -Force
    }
}

# A .lnk takes its icon from an .ico: one that holds the app's 128 px PNG as it is (Windows reads PNG in an .ico).
function Write-Icon($png, $ico) {
    $bytes = [IO.File]::ReadAllBytes($png)
    $stream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($stream)
    $writer.Write([UInt16]0); $writer.Write([UInt16]1); $writer.Write([UInt16]1)      # an icon with one image
    $writer.Write([Byte]128); $writer.Write([Byte]128); $writer.Write([Byte]0); $writer.Write([Byte]0)
    $writer.Write([UInt16]1); $writer.Write([UInt16]32); $writer.Write([UInt32]$bytes.Length); $writer.Write([UInt32]22)
    $writer.Write($bytes)
    $writer.Flush()
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ico) | Out-Null
    [IO.File]::WriteAllBytes($ico, $stream.ToArray())
}

function New-Shortcut($link) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $link) | Out-Null
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $App 'run.ps1')`""
    $shortcut.WorkingDirectory = $App
    $shortcut.WindowStyle = 7                                   # minimized: no console shows while it starts
    $shortcut.IconLocation = "$Icon,0"
    $shortcut.Description = "A release of bc250-windows-driver, step by step ($Repo)"
    $shortcut.Save()
}

$DesktopShortcut = $true
$Uninstall = $false
$Purge = $false
foreach ($arg in $args) {
    switch -CaseSensitive ($arg) {
        '--no-desktop-shortcut' { $DesktopShortcut = $false }
        '--uninstall' { $Uninstall = $true }
        '--purge' { $Purge = $true }
        { $_ -in '-h', '--help' } { Usage; exit 0 }
        default { Die "Unknown option: $arg (use --help)." }
    }
}
if ($Purge -and -not $Uninstall) { Die '--purge only goes with --uninstall.' }

if (Elevated) { Die 'Run this as your own user, not as administrator.' }

if ($Uninstall) {
    $left = @($MenuEntry, $DesktopIcon, $Icon)
    if ($Purge) { $left += @($DataDir) }
    if (-not ($left | Where-Object { Test-Path -LiteralPath $_ })) {
        Info "$AppName is not installed: nothing to remove."
        exit 0
    }
    Info 'Removing the Start-menu entry, the Desktop shortcut and the icon'
    Remove-IfThere $MenuEntry
    Remove-IfThere $DesktopIcon
    Remove-IfThere $Icon
    if ($Purge) {
        Info 'Removing the command log and the settings'
        Remove-IfThere $DataDir
        Remove-IfEmpty $ProjectHome
        Info "$AppName is uninstalled. The checkout stays."
    } else {
        Remove-IfEmpty $DataDir
        Remove-IfEmpty $ProjectHome
        Info "$AppName is uninstalled. The checkout, the command log and the settings stay."
    }
    exit 0
}

if (-not (Test-Path -LiteralPath (Join-Path $Repo '.venv-windows\Scripts\python.exe'))) {
    Info 'Note: no .venv-windows yet. Create it from the repository''s root before you start the app:'
    Write-Host '  py -m venv .venv-windows; .venv-windows\Scripts\python.exe -m pip install -r requirements-dev.txt'
}

Write-Icon (Join-Path $App 'images\nexus-release-tool-128.png') $Icon
Info 'Adding the Start-menu entry'
New-Shortcut $MenuEntry
if ($DesktopShortcut) {
    Info 'Adding the Desktop shortcut'
    New-Shortcut $DesktopIcon
} else {
    Remove-IfThere $DesktopIcon
}
Info "Done. Start `"$AppName`" from the Start menu$(if ($DesktopShortcut) { ' or the Desktop' }), or run dev\nrt\run.ps1"
