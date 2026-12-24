# SPDX-License-Identifier: GPL-3.0-or-later
# For a reset of Windows on the board (Reset this PC, Keep my files). It saves what the reset removes to another
# drive first, and it puts the SSH server back afterward. Run it in an administrator PowerShell.
#
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 save <folder on another drive>
#       before the reset. Copies the driver library, the driver's settings and data, C:\bc250, the suite's data and
#       settings, the SSH server's folder and your own .ssh folder to <folder>\<time>-before-reset. It checks every
#       copy against its file. Beside them it writes manifest.json, programs.txt, ssh-state.json, bitlocker.txt,
#       way-back.txt and a copy of this script. It changes nothing on the board. A file that cannot be copied is
#       listed, and the run goes on.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 check <saved folder>
#       checks every saved file against manifest.json. It changes nothing.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 ssh [<saved folder>]
#       after the reset. Without a folder it takes the folder this script is in. It installs Windows' OpenSSH Server
#       when it is missing, puts the saved server keys, its settings and the allowed keys back, starts the service,
#       sets it to start with Windows and opens port 22 in the firewall. A file that was in C:\ProgramData\ssh is
#       kept in C:\bc250\backup first.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 ssh-off
#       the undo of ssh: stops the service and sets it to start by hand. The files stay.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 way-back
#       prints the way back for a Windows that does not start with the Secure Boot answer of bc250-sbl.efi on.
#
# The saved folder holds the board's SSH server keys and your allowed keys: keep that drive to yourself.
# ssh and ssh-off write what they print to C:\bc250\logs. Windows PowerShell 5.1.
param([Parameter(Position = 0)][string]$Action = '', [Parameter(Position = 1)][string]$Value = '')
$ErrorActionPreference = 'Stop'
# Started from PowerShell 7, Windows PowerShell gets its module folders, and then misses its own commands.
$env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
$Utf8 = New-Object Text.UTF8Encoding $false
$Sources = @(
  @('driver-library', (Join-Path $env:ProgramData 'bc250-windows-driver-library')),
  @('driver-settings', (Join-Path $env:ProgramData 'bc250-windows-driver-settings')),
  @('driver-data', (Join-Path $env:ProgramData 'bc250-windows-driver')),
  @('bc250', (Join-Path $env:SystemDrive 'bc250')),
  @('suite-data', (Join-Path $env:LOCALAPPDATA 'bc250-windows-suite')),
  @('suite-settings', (Join-Path $env:APPDATA 'bc250-windows-suite')),
  @('ssh-server', (Join-Path $env:ProgramData 'ssh')),
  @('ssh-user', (Join-Path $env:USERPROFILE '.ssh')))
$SshDir = Join-Path $env:ProgramData 'ssh'
$SshKey = 'HKLM:\SOFTWARE\OpenSSH'
$Rule = 'OpenSSH-Server-In-TCP'                      # the rule Windows adds with OpenSSH Server
$BackupRoot = Join-Path $env:SystemDrive 'bc250\backup'
$LogDir = Join-Path $env:SystemDrive 'bc250\logs'
$Failed = $false
$SavedDir = ''

# ---- copies and their list ---------------------------------------------------------------------------------------
function Get-Sha256([string]$Path) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $s = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite'); try { return ([BitConverter]::ToString($sha.ComputeHash($s)) -replace '-', '') } finally { $s.Dispose() } }
  finally { $sha.Dispose() }
}
# Copies the folder $From to $To\$Name, file by file, and checks each copy against its file. A file that cannot be
# copied, or that changed while it was copied, is tried once more and then listed. The copy goes on.
function Copy-Tree([string]$Name, [string]$From, [string]$To) {
  $files = New-Object System.Collections.Generic.List[object]; $bad = New-Object System.Collections.Generic.List[string]
  $there = [IO.Directory]::Exists($From)
  if ($there) {
    $base = $From.TrimEnd('\')
    foreach ($f in @(Get-ChildItem -LiteralPath $base -Recurse -File -Force -ErrorAction SilentlyContinue)) {
      $rel = $f.FullName.Substring($base.Length + 1); $dest = Join-Path (Join-Path $To $Name) $rel; $why = ''
      foreach ($try in 1, 2) {
        try {
          [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
          Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
          $sum = Get-Sha256 $dest
          if ((Get-Sha256 $f.FullName) -ne $sum) { throw 'the file changed while it was copied' }
          $files.Add([pscustomobject]@{ file = (Join-Path $Name $rel); bytes = (New-Object IO.FileInfo $dest).Length; sha256 = $sum }); $why = ''; break
        } catch { $why = $_.Exception.Message }
      }
      if ($why) { $bad.Add("$($f.FullName): $why") }
    }
  }
  [pscustomobject]@{ name = $Name; from = $From; there = $there; files = $files.ToArray(); not_copied = $bad.ToArray() }
}
# What is wrong with a saved folder, as lines: a file of manifest.json that is missing or differs. No line: all right.
function Test-Saved([string]$Dir) {
  $m = Join-Path $Dir 'manifest.json'
  if (-not [IO.File]::Exists($m)) { "no manifest.json in $Dir"; return }
  $record = [IO.File]::ReadAllText($m) | ConvertFrom-Json
  foreach ($f in @($record.files)) {
    $p = Join-Path $Dir $f.file
    if (-not [IO.File]::Exists($p)) { "missing: $($f.file)" }
    elseif ((Get-Sha256 $p) -ne $f.sha256) { "differs from its checksum: $($f.file)" }
  }
}
function Get-Megabytes($Files) { [Math]::Round([double](@($Files) | Measure-Object bytes -Sum).Sum / 1MB, 1) }
# The way back, as text. save writes it into the saved folder, and docs\board-tests.md holds the same commands.
function Get-WayBack {
  @'
THE WAY BACK: Windows does not start, and the Secure Boot answer of bc250-sbl.efi is on
=======================================================================================

What is going on. The file \EFI\bc250\secure.on on the EFI partition makes bc250-sbl.efi tell Windows that
Secure Boot is on. Delete that file, and at the next start the board is a board without Secure Boot again.
Nothing else has to change. One of these two ways does it.

Way 1: Windows' own repair screen (Windows RE)
----------------------------------------------
1. Get to the blue repair screen. It comes by itself after Windows failed to start two or three times.
   Else: switch the board on, and hold its power button until it is off when the Windows logo shows. Do that
   three times in a row.
   Else: start from a Windows 11 USB stick and choose "Repair your computer".
2. Choose Troubleshoot, then Advanced options, then Command Prompt.
   If it asks for a BitLocker recovery key, choose "Skip this drive": the EFI partition is not encrypted.
3. Type these lines, each followed by Enter:

       mountvol S: /s
       del S:\EFI\bc250\secure.on
       del S:\EFI\bc250\secure.once
       dir S:\EFI\bc250

   "Could not find" after a del is fine: that file was not there.
   The list of dir must show no secure.on and no secure.once.
4. If mountvol gives an error, give the EFI partition its letter with diskpart instead:

       diskpart
       list volume
       select volume <the number of the volume with Fs FAT32 and Info System>
       assign letter=S
       exit

   Then type the del lines and the dir line of step 3.
5. Type exit, and choose Continue.

Way 2: a Linux USB stick (the Bazzite stick, or any live Linux)
---------------------------------------------------------------
1. Start the board from the stick, and open a terminal.
2. Type these lines. The second one is an example: take the vfat partition of the board's own drive from the
   list that the first line prints.

       lsblk -f
       sudo mount /dev/nvme0n1p1 /mnt
       sudo rm -f /mnt/EFI/bc250/secure.on /mnt/EFI/bc250/secure.once
       ls /mnt/EFI/bc250
       sudo umount /mnt

3. Take the stick out and restart.

After it
--------
Windows starts without Secure Boot. With test signing off it does not load our GPU driver then. The picture
comes from Microsoft's basic display driver, at a low resolution. That is expected.
If Windows asks for a BitLocker recovery key at that start: it is in your Microsoft account, at
https://aka.ms/myrecoverykey.
Then, in an administrator PowerShell, in the sbl folder of the driver bundle:

       powershell -ExecutionPolicy Bypass -File install.ps1 status

It says what is on the EFI partition now. Change nothing more before that is read.

This way back has not been tried on a board yet.
'@ -split "\r?\n"
}

# ---- the SSH server ----------------------------------------------------------------------------------------------
function Test-Admin { (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Test-Port22 { $c = New-Object Net.Sockets.TcpClient; try { $c.Connect('127.0.0.1', 22); return $c.Connected } catch { return $false } finally { $c.Close() } }
function Get-SshState {
  $cap = $null; try { $cap = @(Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction Stop)[0] } catch { }
  $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
  $reg = Get-ItemProperty -LiteralPath $SshKey -ErrorAction SilentlyContinue
  $rule = Get-NetFirewallRule -Name $Rule -ErrorAction SilentlyContinue
  [pscustomobject]@{ capability = $(if ($cap) { [string]$cap.Name } else { '' }); capability_state = $(if ($cap) { [string]$cap.State } else { 'not read' })
    service = $(if ($svc) { [string]$svc.Status } else { 'not there' }); start_type = $(if ($svc) { [string]$svc.StartType } else { '' })
    default_shell = $(if ($reg -and $reg.DefaultShell) { [string]$reg.DefaultShell } else { '' })
    default_shell_option = $(if ($reg -and $reg.DefaultShellCommandOption) { [string]$reg.DefaultShellCommandOption } else { '' })
    firewall_rule = $(if ($rule) { [string]$rule.Enabled } else { 'not there' }) }
}
function Format-SshState($s) {
  $shell = $(if ($s.default_shell) { $s.default_shell } else { 'the one of Windows' })
  "OpenSSH Server: $($s.capability_state), service sshd: $($s.service)$(if ($s.start_type) { ", starts $($s.start_type)" }), firewall rule: $($s.firewall_rule), default shell: $shell"
}

function Invoke-Save([string]$Folder) {
  if (-not $Folder) { throw 'give a folder on another drive. Nothing changed.' }
  $full = [IO.Path]::GetFullPath($Folder)
  if ([IO.Path]::GetPathRoot($full) -eq [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($env:SystemDrive + '\'))) {
    throw "the folder $full is on the drive of Windows, which the reset works on. Give a folder on another drive. Nothing changed."
  }
  if (-not [IO.Directory]::Exists([IO.Path]::GetPathRoot($full))) { throw "the drive of $full is not connected. Nothing changed." }
  if (-not (Test-Admin)) { 'NOT an administrator: the SSH server''s private keys cannot be read then' }
  $dir = Join-Path $full ((Get-Date).ToString('yyyyMMdd-HHmmss') + '-before-reset')
  [void][IO.Directory]::CreateDirectory($dir)
  $script:SavedDir = $dir
  "saving to $dir"
  $all = @(); $bad = @(); $parts = @()
  foreach ($s in $Sources) {
    $r = Copy-Tree $s[0] $s[1] $dir
    $all += @($r.files); $bad += @($r.not_copied)
    $parts += [pscustomobject]@{ name = $r.name; from = $r.from; there = $r.there; files = @($r.files).Count; not_copied = @($r.not_copied).Count }
    if (-not $r.there) { "  $($r.name): $($r.from) is not there" }
    else { "  $($r.name): $(@($r.files).Count) files, $(Get-Megabytes $r.files) MB, from $($r.from)$(if (@($r.not_copied).Count) { ", $(@($r.not_copied).Count) NOT copied" })" }
  }
  $programs = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
    Sort-Object DisplayName | ForEach-Object { "$($_.DisplayName) | $($_.DisplayVersion) | $($_.InstallLocation)" })
  [IO.File]::WriteAllLines((Join-Path $dir 'programs.txt'), [string[]]$programs, $Utf8)
  "  programs.txt: $($programs.Count) installed programs"
  $ssh = Get-SshState
  [IO.File]::WriteAllText((Join-Path $dir 'ssh-state.json'), ($ssh | ConvertTo-Json), $Utf8)
  "  $(Format-SshState $ssh)"
  $lock = 'not read'
  try { $lock = (@(Get-BitLockerVolume -ErrorAction Stop | ForEach-Object { "$($_.MountPoint) $($_.VolumeStatus), protection $($_.ProtectionStatus)" }) -join '; ') } catch { $lock = "not read ($($_.Exception.Message))" }
  [IO.File]::WriteAllText((Join-Path $dir 'bitlocker.txt'), $lock + [Environment]::NewLine, $Utf8)
  "  drive encryption: $lock"
  [IO.File]::WriteAllLines((Join-Path $dir 'way-back.txt'), [string[]]@(Get-WayBack), $Utf8)
  foreach ($tool in 'reset-kit.ps1', 'capture.ps1') {
    $t = Join-Path $PSScriptRoot $tool
    if ([IO.File]::Exists($t)) { Copy-Item -LiteralPath $t -Destination (Join-Path $dir $tool) -Force; "  $($tool): a copy is in the saved folder, for after the reset" }
  }
  $record = [pscustomobject]@{ schema = 1; time = (Get-Date).ToString('o'); administrator = [bool](Test-Admin); sources = $parts; not_copied = @($bad); files = @($all) }
  [IO.File]::WriteAllText((Join-Path $dir 'manifest.json'), ($record | ConvertTo-Json -Depth 4), $Utf8)
  $wrong = @(Test-Saved $dir)
  foreach ($b in $bad) { "  NOT copied: $b" }
  foreach ($w in $wrong) { "  $w" }
  "saved: $(@($all).Count) files, $(Get-Megabytes $all) MB, each checked against its file. Not copied: $($bad.Count). Wrong: $($wrong.Count)."
  "The way back is in $(Join-Path $dir 'way-back.txt'). Read it before the reset, and keep it where you can read it without the board."
  if ($bad.Count -or $wrong.Count) { $script:Failed = $true }
}

function Invoke-Check([string]$Dir) {
  if (-not $Dir -or -not [IO.Directory]::Exists($Dir)) { throw "the saved folder '$Dir' is not there." }
  $wrong = @(Test-Saved $Dir)
  foreach ($w in $wrong) { "  $w" }
  $m = Join-Path $Dir 'manifest.json'
  $n = $(if ([IO.File]::Exists($m)) { @(([IO.File]::ReadAllText($m) | ConvertFrom-Json).files).Count } else { 0 })
  "$($Dir): $n files in the list, $($wrong.Count) wrong"
  if ($wrong.Count) { $script:Failed = $true }
}

function Invoke-Ssh([string]$Dir) {
  if (-not (Test-Admin)) { throw 'run this in an administrator PowerShell. Nothing changed.' }
  if (-not $Dir -or -not [IO.Directory]::Exists($Dir)) { throw "the saved folder '$Dir' is not there. Nothing changed." }
  $wrong = @(Test-Saved $Dir)
  if ($wrong.Count) { throw "the saved folder is not whole: $($wrong -join ', '). Nothing changed." }
  $from = Join-Path $Dir 'ssh-server'
  if (-not [IO.File]::Exists((Join-Path $from 'sshd_config'))) { throw 'the saved folder holds no ssh-server\sshd_config. Nothing changed.' }
  $state = Join-Path $Dir 'ssh-state.json'
  $was = $(if ([IO.File]::Exists($state)) { [IO.File]::ReadAllText($state) | ConvertFrom-Json } else { $null })
  $now = Get-SshState
  "before: $(Format-SshState $now)"
  if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
    if (-not $now.capability) { throw 'Windows does not list OpenSSH Server among its optional features. Nothing changed.' }
    "installing $($now.capability): Windows downloads it, which can take minutes"
    Add-WindowsCapability -Online -Name $now.capability | Out-Null
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) { throw 'the service sshd is not there after the install of OpenSSH Server.' }
    'OpenSSH Server is installed'
  }
  if ((Get-Service -Name sshd).Status -ne 'Stopped') { Stop-Service -Name sshd -Force }
  [void][IO.Directory]::CreateDirectory($SshDir)
  $keep = Join-Path $BackupRoot ("ssh-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
  foreach ($f in @(Get-ChildItem -LiteralPath $from -File -Force | Where-Object { $_.Name -notlike '*.log' -and $_.Name -notlike '*.pid' })) {
    $to = Join-Path $SshDir $f.Name; $kept = ''
    if ([IO.File]::Exists($to)) {
      if ((Get-Sha256 $to) -eq (Get-Sha256 $f.FullName)) { "  $($f.Name): the same already"; continue }
      [void][IO.Directory]::CreateDirectory($keep); Copy-Item -LiteralPath $to -Destination (Join-Path $keep $f.Name) -Force; $kept = ", the one that was there is kept in $keep"
    }
    Copy-Item -LiteralPath $f.FullName -Destination $to -Force
    "  $($f.Name): put back$kept"
  }
  # A private server key and the administrators' allowed keys are for the administrators and Windows itself only:
  # sshd refuses them otherwise. The two groups go by their fixed numbers, which no language of Windows changes.
  foreach ($f in @(Get-ChildItem -LiteralPath $SshDir -File -Force | Where-Object { $_.Name -like 'ssh_host_*_key' -or $_.Name -eq 'administrators_authorized_keys' })) {
    $out = & (Join-Path $env:SystemRoot 'System32\icacls.exe') $f.FullName /inheritance:r /grant '*S-1-5-32-544:F' '*S-1-5-18:F' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "the rights of $($f.Name) could not be set: $out" }
    "  $($f.Name): for the administrators and Windows only"
  }
  $mine = Join-Path $env:USERPROFILE '.ssh'; $saved = Join-Path $Dir 'ssh-user'
  if ([IO.Directory]::Exists($saved)) {
    [void][IO.Directory]::CreateDirectory($mine)
    foreach ($f in @(Get-ChildItem -LiteralPath $saved -File -Force)) {
      if ([IO.File]::Exists((Join-Path $mine $f.Name))) { continue }
      Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $mine $f.Name); "  your .ssh\$($f.Name): put back"
    }
  }
  if ($was -and $was.default_shell) {
    if (-not (Test-Path -LiteralPath $SshKey)) { New-Item -Path $SshKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $SshKey -Name DefaultShell -Value $was.default_shell -PropertyType String -Force | Out-Null
    if ($was.default_shell_option) { New-ItemProperty -LiteralPath $SshKey -Name DefaultShellCommandOption -Value $was.default_shell_option -PropertyType String -Force | Out-Null }
    "  default shell: $($was.default_shell)"
  }
  Set-Service -Name sshd -StartupType Automatic
  Start-Service -Name sshd
  if (Get-NetFirewallRule -Name $Rule -ErrorAction SilentlyContinue) { Enable-NetFirewallRule -Name $Rule }
  else {
    New-NetFirewallRule -Name $Rule -DisplayName 'OpenSSH SSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
    "  firewall rule $Rule made"
  }
  "after: $(Format-SshState (Get-SshState))"
  $open = [bool](Test-Port22)
  "port 22 on this board: $(if ($open) { 'answers' } else { 'does NOT answer' })"
  $addresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | ForEach-Object { $_.IPAddress })
  "addresses of this board: $($addresses -join ', ')"
  'To undo: reset-kit.ps1 ssh-off.'
  if (-not $open) { $script:Failed = $true }
}

function Invoke-SshOff {
  if (-not (Test-Admin)) { throw 'run this in an administrator PowerShell. Nothing changed.' }
  $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
  if (-not $svc) { 'the service sshd is not there: nothing to stop'; return }
  if ($svc.Status -ne 'Stopped') { Stop-Service -Name sshd -Force }
  Set-Service -Name sshd -StartupType Manual
  "now: $(Format-SshState (Get-SshState))"
  "The files in $SshDir and the firewall rule stay. To turn it on again: reset-kit.ps1 ssh <saved folder>."
}

if ($Action -eq 'selftest-load') { return }          # tools\tests\test_reset_kit.py loads the functions above and stops here

# What an action prints goes to the screen and to a file: beside the copies for save, in C:\bc250\logs for the others.
function Write-Lines([string]$File, [string[]]$Lines) { try { [void][IO.Directory]::CreateDirectory((Split-Path -Parent $File)); [IO.File]::WriteAllLines($File, $Lines, $Utf8) } catch { "the log $File was not written: $($_.Exception.Message)" | Out-Host } }
$LogFile = Join-Path $LogDir ("reset-kit-{0}-{1}.log" -f $Action, (Get-Date -Format 'yyyyMMdd-HHmmss'))
$Lines = New-Object System.Collections.Generic.List[string]
try {
  switch ($Action) {
    'save'     { Invoke-Save $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'check'    { Invoke-Check $Value | Out-Host }
    'ssh'      { if (-not $Value -and [IO.File]::Exists((Join-Path $PSScriptRoot 'manifest.json'))) { $Value = $PSScriptRoot }
                 Invoke-Ssh $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'ssh-off'  { Invoke-SshOff | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'way-back' { Get-WayBack | Out-Host }
    default    { Get-Content -LiteralPath $PSCommandPath -TotalCount 24 | Select-Object -Skip 1 | Out-Host; exit 1 }
  }
} catch { $Lines.Add("STOPPED: $($_.Exception.Message)"); throw }
finally {
  if ($Action -eq 'save' -and $SavedDir) { Write-Lines (Join-Path $SavedDir 'save-log.txt') $Lines.ToArray() }
  elseif ($Action -in 'ssh', 'ssh-off') { Write-Lines $LogFile $Lines.ToArray() }
}
if ($Failed) { exit 1 }
