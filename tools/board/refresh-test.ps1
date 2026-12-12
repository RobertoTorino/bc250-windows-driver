# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Tries to bring back a black screen by switching the refresh rate for a few seconds and back, the way Bazzite's
# BC-250 CEC Manager restarts the picture. A new mode makes the GPU driver set up the DisplayPort link again.
# Run it over SSH from another PC when the board started without a picture:
#
#   powershell -ExecutionPolicy Bypass -File refresh-test.ps1 status          GPU, display and signed-in user
#   powershell -ExecutionPolicy Bypass -File refresh-test.ps1 modes           the current mode and the modes offered
#   powershell -ExecutionPolicy Bypass -File refresh-test.ps1 switch          another refresh rate for 4 seconds, then back
#   powershell -ExecutionPolicy Bypass -File refresh-test.ps1 switch -Hz 50 -Seconds 8
#   powershell -ExecutionPolicy Bypass -File refresh-test.ps1 restart-gpu     restart the GPU device, then the modes
#
# Windows changes the mode only for a program in the desktop session, not for SSH. So modes and switch run through
# a one-time scheduled task in the signed-in user's session, which needs the user signed in on the board. At the
# sign-in screen, sign in without seeing it first. The switch is not saved: a restart brings back the saved mode.
# A restart of the GPU device makes the driver look for the display again, for a start where Windows offers none of
# the display's modes. Only restart-gpu needs an administrator.
# Each run is appended to %LOCALAPPDATA%\bc250-windows-driver\refresh-test\refresh-test.log.
# Windows PowerShell 5.1.
param([Parameter(Position=0)][ValidateSet('status', 'modes', 'switch', 'restart-gpu', 'run-modes', 'run-switch')][string]$Action = 'status',
      [int]$Hz = 0,
      [int]$Seconds = 4,
      [string]$Device = '')
$ErrorActionPreference = 'Stop'
$TaskName = 'bc250 refresh test'
$Folder = Join-Path $env:LOCALAPPDATA 'bc250-windows-driver\refresh-test'
$Log = Join-Path $Folder 'refresh-test.log'

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Bc250Display {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE dm);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr param);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern int ChangeDisplaySettingsEx(string device, IntPtr dm, IntPtr hwnd, int flags, IntPtr param);
  // The primary display is a null device name. PowerShell would pass $null as an empty string, so the null stays here.
  // Mode -1 is the current mode. Null when Windows has no mode with that number.
  public static object Mode(int mode) {
    DEVMODE dm = new DEVMODE();
    dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettings(null, mode, ref dm)) return null;
    return dm;
  }
  // Not saved in the registry: the mode lasts until Reset or a restart.
  public static int Change(DEVMODE dm) { return ChangeDisplaySettingsEx(null, ref dm, IntPtr.Zero, 0, IntPtr.Zero); }
  // Back to the mode saved in the registry.
  public static int Reset() { return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
}
'@

$Results = @{ 0 = 'done'; 1 = 'needs a restart'; -1 = 'failed'; -2 = 'mode not supported'; -3 = 'not saved';
              -4 = 'bad flags'; -5 = 'bad parameter'; -6 = 'bad dual view' }

function Write-Log([string]$text) {
  New-Item -ItemType Directory -Force $Folder | Out-Null
  $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
  Add-Content -Path $Log -Value $line -Encoding UTF8
  $line
}

function Format-Mode($dm) { '{0}x{1} {2} Hz {3} bit' -f $dm.dmPelsWidth, $dm.dmPelsHeight, $dm.dmDisplayFrequency, $dm.dmBitsPerPel }

function Get-CurrentMode {
  $dm = [Bc250Display]::Mode(-1)
  if ($null -eq $dm) { throw 'Windows reports no current display mode' }
  $dm
}

function Get-Modes {
  $list = @()
  for ($i = 0; ; $i++) {
    $dm = [Bc250Display]::Mode($i)
    if ($null -eq $dm) { break }
    $list += $dm
  }
  $list
}

function Get-ConsoleUser {
  $line = (quser 2>$null) | Where-Object { $_ -match '\sconsole\s' -and $_ -match '\sActive' }
  if ($line) { ($line -replace '^>?\s*', '' -split '\s+')[0] }
}

# Runs this script once more in the signed-in user's session, waits for it and prints what it logged.
function Invoke-InSession([string]$inner) {
  if (-not (Get-ConsoleUser)) { throw 'nobody is signed in on the board: sign in first, also when the screen is black' }
  New-Item -ItemType Directory -Force $Folder | Out-Null
  $before = if (Test-Path $Log) { (Get-Content $Log).Count } else { 0 }
  $arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`" $inner -Hz $Hz -Seconds $Seconds"
  $task = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments
  $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive
  Register-ScheduledTask -TaskName $TaskName -Action $task -Principal $principal -Force | Out-Null
  try {
    Start-ScheduledTask -TaskName $TaskName
    # The task's first result is 267011 (not run yet), then 267009 while it runs.
    $deadline = (Get-Date).AddSeconds($Seconds + 30)
    do {
      Start-Sleep -Milliseconds 500
      $result = (Get-ScheduledTaskInfo -TaskName $TaskName).LastTaskResult
    } while ($result -in 267009, 267011 -and (Get-Date) -lt $deadline)
    if ($result -in 267009, 267011) { Write-Warning 'the task has not finished in the time it should need' }
    elseif ($result -ne 0) { Write-Warning "the task ended with code $result" }
  } finally {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  }
  if (Test-Path $Log) { Get-Content $Log | Select-Object -Skip $before }
}

switch ($Action) {
  'status' {
    Get-PnpDevice -Class Display | Format-Table -AutoSize Status, FriendlyName
    Get-CimInstance -Namespace root\wmi WmiMonitorID -ErrorAction SilentlyContinue |
      ForEach-Object { 'Display: ' + (-join [char[]]($_.UserFriendlyName -ne 0)) }
    $user = Get-ConsoleUser
    if ($user) { "Signed in on the board: $user" } else { 'Nobody is signed in on the board: sign in first, also when the screen is black' }
  }
  'modes' { Invoke-InSession 'run-modes' }
  'restart-gpu' {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
      [Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { throw 'restart-gpu needs an administrator' }
    # The GPU is a display device on the PCI bus. Microsoft's Basic Display Adapter is not.
    $gpus = @(Get-PnpDevice -Class Display -PresentOnly | Where-Object { $_.InstanceId -like 'PCI\*' })
    if ($Device) { $gpus = @($gpus | Where-Object { $_.InstanceId -eq $Device }) }
    if ($gpus.Count -ne 1) {
      $gpus | Format-Table -AutoSize Status, FriendlyName, InstanceId | Out-String | Write-Host
      throw $(if ($gpus.Count) { 'more than one GPU: pick one with -Device <instance ID>' } else { 'no GPU found' })
    }
    $id = $gpus[0].InstanceId
    Write-Log ("restart GPU $id, state before: " + $gpus[0].Status)
    $output = & pnputil /restart-device $id 2>&1 | Out-String
    Write-Log ("pnputil: exit $LASTEXITCODE, " + ($output.Trim() -replace '\s+', ' '))
    $deadline = (Get-Date).AddSeconds(30)
    do {
      Start-Sleep -Seconds 1
      $state = (Get-PnpDevice -InstanceId $id).Status
    } while ($state -ne 'OK' -and (Get-Date) -lt $deadline)
    Write-Log "GPU state after: $state"
    if (Get-ConsoleUser) { Invoke-InSession 'run-modes' }
    else { 'Nobody is signed in on the board, so the modes are not shown: sign in, then run modes' }
  }
  'switch' { Invoke-InSession 'run-switch' }
  'run-modes' {
    $now = Get-CurrentMode
    Write-Log ('current mode: ' + (Format-Mode $now)) | Out-Null
    $rates = Get-Modes | Where-Object { $_.dmBitsPerPel -eq $now.dmBitsPerPel } |
      Group-Object { '{0}x{1}' -f $_.dmPelsWidth, $_.dmPelsHeight } |
      ForEach-Object { '{0}: {1} Hz' -f $_.Name, (($_.Group.dmDisplayFrequency | Sort-Object -Unique) -join ', ') }
    foreach ($r in $rates) { Write-Log ('offered ' + $r) | Out-Null }
  }
  'run-switch' {
    try {
      $now = Get-CurrentMode
      $same = Get-Modes | Where-Object { $_.dmPelsWidth -eq $now.dmPelsWidth -and $_.dmPelsHeight -eq $now.dmPelsHeight -and
                                         $_.dmBitsPerPel -eq $now.dmBitsPerPel -and $_.dmDisplayFrequency -ne $now.dmDisplayFrequency }
      if ($Hz) { $target = $same | Where-Object { $_.dmDisplayFrequency -eq $Hz } | Select-Object -First 1 }
      else { $target = $same | Sort-Object { [math]::Abs($_.dmDisplayFrequency - $now.dmDisplayFrequency) } | Select-Object -First 1 }
      if (-not $target) {
        Write-Log ('no other refresh rate at ' + (Format-Mode $now) + $(if ($Hz) { ", $Hz Hz is not offered" })) | Out-Null
        return
      }
      $target.dmFields = 0x40000 -bor 0x80000 -bor 0x100000 -bor 0x400000
      Write-Log ('switch from ' + (Format-Mode $now) + ' to ' + (Format-Mode $target) + " for $Seconds s") | Out-Null
      $r = [Bc250Display]::Change($target)
      Write-Log ("switch: $($Results[$r]) ($r), now " + (Format-Mode (Get-CurrentMode))) | Out-Null
      Start-Sleep -Seconds $Seconds
      $r = [Bc250Display]::Reset()
      Write-Log ("back: $($Results[$r]) ($r), now " + (Format-Mode (Get-CurrentMode))) | Out-Null
    } catch {
      Write-Log ('error: ' + $_.Exception.Message) | Out-Null
    }
  }
}
