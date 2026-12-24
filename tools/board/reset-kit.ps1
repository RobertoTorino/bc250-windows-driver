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
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 reset [-Force]
#       the reset itself: Reset this PC with Keep my files, started by Windows' own reset method. Nobody clicks
#       through Settings. It refuses unless a saved copy of the last 6 hours is on the backup drive, Windows' repair
#       screen is on, drive encryption is off and the steps 1 to 3 of the checklist are done. -Force passes the steps
#       only. It asks for a yes first. It removes every installed program and game. There is no undo.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 after-reset [<saved folder>]
#       the first step after the reset: ssh, a capture of the logs that the reset left, and the checklist. The file
#       AFTER-THE-RESET.cmd beside the saved folder starts it with a double-click.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 ssh [<saved folder>]
#       after the reset. Without a folder it takes the folder this script is in. It installs Windows' OpenSSH Server
#       when it is missing, puts the saved server keys, its settings and the allowed keys back, starts the service,
#       sets it to start with Windows and opens port 22 in the firewall. A file that was in C:\ProgramData\ssh is
#       kept in C:\bc250\backup first.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 ssh-off
#       the undo of ssh: stops the service and sets it to start by hand. The files stay.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 way-back
#       prints the way back for a Windows that does not start with the Secure Boot answer of bc250-sbl.efi on.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 menu
#       the five points below as a list to choose from, with save, the reset and the way back.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 checks
#       reads the five points: memory integrity, drive encryption, Windows' repair screen, test signing and the
#       backup drive. Above them it says whether this Windows fits: Windows 11, version 24H2 or later, and not
#       Home. It changes nothing.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 steps
#       the checklist: what must be right before a step, and the steps to a start without test signing, each
#       with its proof read off the board. It names the next step. It changes nothing.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 holds
#       after a start or a change: whether the board works as before, and whether anything is left of an older
#       install. It changes nothing, writes its lines to C:\bc250\logs and ends with 1 when a line is open.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 sound
#       plays three beeps on Windows' default output and measures the signal there. It changes no setting, and
#       ends with 1 when the signal was not there. It cannot hear: listen whether the beeps come out of the display.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 starts
#       every end of Windows and the start after it: restarts, power offs and ends without a close, with the
#       restarts that froze and what our programs did before each. It adds the new ones to
#       C:\bc250\logs\starts.csv. holds does that too.
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 memory-integrity on|off
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 drive-encryption off
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 repair-screen on|off
#   powershell -ExecutionPolicy Bypass -File reset-kit.ps1 test-signing on|off [-Force]
#       the four switches. Each says what was, what is and its undo, and writes that to C:\bc250\logs. Memory
#       integrity and test signing change at the next restart. Drive encryption has no on. test-signing off is
#       refused unless Secure Boot is on and the policy 'BC-250 driver trust' is listed as signed, enforced and
#       authorized. -Force passes that. Without a backup drive connected no switch works: the menu then shows the
#       settings in gray under the red line "No drive connected, tool not available." The backup drive is the
#       fifth switch of the menu. Nobody turns it: it is on when a drive is connected. Choosing it, or drive
#       encryption on, shows why it does not turn.
#
# The saved folder holds the board's SSH server keys and your allowed keys: keep that drive to yourself.
# ssh, ssh-off, holds, sound, reset and after-reset write what they print to C:\bc250\logs. reset and after-reset
# write it to reset-log.txt in the saved folder too. Windows PowerShell 5.1.
param([Parameter(Position = 0)][string]$Action = '', [Parameter(Position = 1)][string]$Value = '', [switch]$Force)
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

# ---- the five points of the menu ---------------------------------------------------------------------------------
# Memory integrity, drive encryption, Windows' repair screen, test signing and the backup drive. Each has a reading,
# and the first four have a switch. No switch works without a backup drive connected.
$TrustPolicyName = 'BC-250 driver trust'             # the policy that install.ps1 looks for, by the same name
$HvciKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
$ReAgent = Join-Path $env:SystemRoot 'System32\Recovery\ReAgent.xml'
$NoDrive = 'No drive connected, tool not available.'
$EncryptionOn = 'Drive encryption cannot be turned on here. An encrypted drive asks for its recovery key when the Secure Boot answer changes, and that blocks the way back.'
$CurrentEntry = '{fa926493-6f1c-4193-a414-58f0b2456d1e}'      # the boot entry of this start, by its fixed name
$TestSigningElement = [uint32]0x16000049

# One point: what it is in this start (now), what it is set to for the next start (next), and what the start
# without test signing needs. now and next are 'on', 'off' or 'unknown'.
function New-Point([string]$Key, [string]$Name, [string]$Now, [string]$Next, [string]$Needed, [string]$Note) {
  [pscustomobject]@{ key = $Key; name = $Name; now = $Now; next = $Next; needed = $Needed; note = $Note }
}
# $Running: the numbers of the security services that run, 2 is memory integrity. $null when Windows did not say.
# $Enabled: the registry's setting for the next start. A missing value is off.
function Get-MemoryIntegrity($Running, $Enabled) {
  $now = $(if ($null -eq $Running) { 'unknown' } elseif (@($Running) -contains 2) { 'on' } else { 'off' })
  New-Point 'memory-integrity' 'Memory integrity' $now $(if ([string]$Enabled -eq '1') { 'on' } else { 'off' }) 'off' ''
}
# $Xml: the text of Windows' file ReAgent.xml. Its InstallState is 1 when the repair screen is on.
function Get-RepairScreen([string]$Xml) {
  $now = 'unknown'
  if ($Xml -match '<InstallState\s+state="([0-9]+)"') { $now = $(if ($Matches[1] -eq '1') { 'on' } else { 'off' }) }
  New-Point 'repair-screen' 'Windows repair screen' $now $now 'on' ''
}
# $Volumes: each with MountPoint and VolumeStatus. $null when Windows did not say. Off is every drive fully decrypted.
function Get-DriveEncryption($Volumes) {
  if ($null -eq $Volumes) { return (New-Point 'drive-encryption' 'Drive encryption' 'unknown' 'unknown' 'off' '') }
  $busy = @(@($Volumes) | Where-Object { [string]$_.VolumeStatus -ne 'FullyDecrypted' })
  $now = $(if ($busy.Count) { 'on' } else { 'off' })
  New-Point 'drive-encryption' 'Drive encryption' $now $now 'off' (@($busy | ForEach-Object { "$($_.MountPoint) $($_.VolumeStatus)" }) -join ', ')
}
# $Next is $true, $false, or $null when the boot configuration could not be read.
function Get-TestSigning([bool]$Now, $Next) {
  $n = $(if ($null -eq $Next) { 'unknown' } elseif ($Next) { 'on' } else { 'off' })
  New-Point 'test-signing' 'Test signing' $(if ($Now) { 'on' } else { 'off' }) $n '' 'off only after the reset, with our policy active'
}
# Why Windows would not load the GPU driver with test signing off. No line: it would.
function Get-TestSigningProblems($SecureBoot, $Policies) {
  $problems = @()
  if ($SecureBoot -ne $true) { $problems += 'Secure Boot is not on.' }
  $good = @(@($Policies) | Where-Object { $_ -and [string]$_.FriendlyName -eq $TrustPolicyName -and $_.IsSignedPolicy -eq $true -and $_.IsEnforced -eq $true -and $_.IsAuthorized -eq $true })
  if (-not $good.Count) { $problems += "No code integrity policy named '$TrustPolicyName' is listed as signed, enforced and authorized." }
  return $problems
}
# The drives a save can go to: a letter that is not Windows' own, a file system, and a disk or a stick.
function Get-BackupDrives($Volumes, [string]$SystemLetter) {
  $own = $SystemLetter.TrimEnd(':')
  @(@($Volumes) | Where-Object { $l = ([string]$_.DriveLetter).Trim([char]0, [char]32); $l -and $l -ne $own -and $_.FileSystem -and ([string]$_.DriveType -in 'Fixed', 'Removable') -and [int64]$_.Size -gt 0 } |
    ForEach-Object { [pscustomobject]@{ letter = ([string]$_.DriveLetter).Trim([char]0, [char]32); label = [string]$_.FileSystemLabel; free_gb = [Math]::Round([int64]$_.SizeRemaining / 1GB, 1) } })
}
# The Windows that runs here, against what the start without test signing needs. Microsoft: custom kernel signers
# work on an AMD64 system with Windows 11, version 24H2 or later, with the April 2026 update or a later one, on every
# edition but Home. We tried Windows 11 Pro, build 26300. done is $true when this Windows fits, $false when it cannot
# work, and $null when that is not known. The registry's product name still says Windows 10, so the build decides.
$EditionNames = @{ Professional = 'Pro'; ProfessionalN = 'Pro N'; ProfessionalWorkstation = 'Pro for Workstations'; ProfessionalEducation = 'Pro Education'
  Education = 'Education'; Enterprise = 'Enterprise'; EnterpriseS = 'Enterprise LTSC'; IoTEnterprise = 'IoT Enterprise'; IoTEnterpriseS = 'IoT Enterprise LTSC'
  CloudEdition = 'SE'; Core = 'Home'; CoreN = 'Home N'; CoreSingleLanguage = 'Home Single Language'; CoreCountrySpecific = 'Home' }
function Get-WindowsFit([string]$Edition, [int]$Build, [int]$Revision, [string]$Version, [string]$Arch, $NewestUpdate) {
  $kind = $(if ($EditionNames.ContainsKey($Edition)) { $EditionNames[$Edition] } else { $Edition })    # not $edition: that is the parameter
  $name = "$(if ($Build -lt 22000) { 'Windows' } else { 'Windows 11' }) $kind $Version, build $Build.$Revision"
  $say = { param($done, $detail) [pscustomobject]@{ text = 'Windows 11 of an edition that takes our policy'; done = $done; detail = $detail; name = $name } }
  if ($Build -lt 22000) { return (& $say $false "$name is older than Windows 11. It cannot work.") }
  if ($Build -lt 26100) { return (& $say $false "$name is older than Windows 11, version 24H2. It cannot work.") }
  if ($Edition -like 'Core*') { return (& $say $false "$name does not take our policy. It needs another edition.") }
  if ($Arch -ne 'AMD64') { return (& $say $null "$name on $($Arch): only an AMD64 system was tried.") }
  $tried = ($Build -ge 26300 -and $Build -lt 27000)                            # the build family we tried ourselves
  if (-not $tried -and -not ($NewestUpdate -and $NewestUpdate -ge [datetime]'2026-05-01')) {
    $newest = $(if ($NewestUpdate) { 'of ' + $NewestUpdate.ToString('dd-MM-yyyy') } else { 'not listed' })
    return (& $say $null "$($name): it needs the April 2026 update or a later one. The newest update here is $newest.")
  }
  if ($Edition -ne 'Professional') { return (& $say $null "$($name): Microsoft says every edition but Home works. We tried Pro only.") }
  return (& $say $true $name)
}
# The five points as lines with a color. The fifth, the backup drive, is a switch that nobody turns: it is on when a
# drive is connected. Without one: the red line first, and the four settings in gray.
function Get-CheckLines($Points, $Drives, $Windows) {
  $lines = New-Object System.Collections.Generic.List[object]
  $have = [bool]@($Drives).Count
  if (-not $have) { $lines.Add([pscustomobject]@{ text = $NoDrive; color = 'Red' }); $lines.Add([pscustomobject]@{ text = ''; color = 'Gray' }) }
  if ($Windows) {
    $fit = $(if ($null -eq $Windows.done) { $Windows.detail } elseif ($Windows.done) { "$($Windows.name), fits" } else { $Windows.detail })
    $lines.Add([pscustomobject]@{ text = ("   {0,-24}{1}" -f 'Windows', $fit); color = $(if ($null -eq $Windows.done) { 'Yellow' } elseif ($Windows.done) { 'Green' } else { 'Red' }) })
  }
  $n = 0
  foreach ($p in @($Points)) {
    $n++
    $state = $p.now + $(if ($p.next -ne $p.now -and $p.next -ne 'unknown') { ", $($p.next) at the next start" })
    $hint = $(if ($p.needed) { "needed: $($p.needed)" } else { $p.note })
    $color = $(if (-not $have) { 'DarkGray' } elseif (-not $p.needed) { 'Gray' } elseif ($p.next -eq $p.needed) { 'Green' } else { 'Yellow' })
    $lines.Add([pscustomobject]@{ text = ("{0}  {1,-24}{2,-28}{3}" -f $n, $p.name, $state, $hint); color = $color })
    if ($p.needed -and $p.note) { $lines.Add([pscustomobject]@{ text = ("   {0,-24}{1}" -f '', $p.note); color = $color }) }
  }
  $names = @(@($Drives) | ForEach-Object { "$($_.letter): $(if ($_.label) { $_.label + ', ' })$($_.free_gb) GB free" })
  if ($have) { $lines.Add([pscustomobject]@{ text = ("5  {0,-24}{1,-28}{2}" -f 'Backup drive', 'on', $names[0]); color = 'Green' }) }
  else { $lines.Add([pscustomobject]@{ text = ("5  {0,-24}{1,-28}{2}" -f 'Backup drive', 'off', 'on by itself when a drive is connected'); color = 'Red' }) }
  foreach ($more in @($names | Select-Object -Skip 1)) { $lines.Add([pscustomobject]@{ text = ("   {0,-52}{1}" -f '', $more); color = 'Green' }) }
  return $lines.ToArray()
}
# What a choice of the menu does. kind is 'quit', 'read', 'way-back', 'steps', 'holds', 'sound', 'message' with a text to show, or 'run' with a
# question to ask first and the arguments for this script. Two switches only explain themselves: drive encryption
# when it would go on, and the backup drive, which is on by itself when a drive is connected.
function Get-MenuAction([string]$Answer, $Points, $Drives) {
  $a = $Answer.Trim().ToUpper()
  $say = { param($kind, $text, $color, $question, $arguments) [pscustomobject]@{ kind = $kind; text = [string]$text; color = [string]$color; question = [string]$question; arguments = @($arguments) } }
  if ($a -eq 'Q') { return (& $say 'quit') }
  if ($a -eq 'R' -or -not $a) { return (& $say 'read') }
  if ($a -eq 'W') { return (& $say 'way-back') }
  if ($a -eq 'T') { return (& $say 'steps') }
  if ($a -eq 'H') { return (& $say 'holds') }
  if ($a -eq 'P') { return (& $say 'sound') }
  if ($a -eq 'L') { return (& $say 'starts') }
  if ($a -eq '5') {
    if (@($Drives).Count) { return (& $say 'message' 'The backup drive switch is on by itself, because a drive is connected. It goes off when the drive is taken away.' 'Gray') }
    return (& $say 'message' 'The backup drive switch cannot be turned by hand. It goes on by itself when a disk or a stick with its own drive letter is connected. Connect one, then choose R.' 'Yellow')
  }
  if ($a -notin '1', '2', '3', '4', 'S', 'X') { return (& $say 'message' "'$a' is not in the list" 'Gray') }
  if (-not @($Drives).Count) { return (& $say 'message' $NoDrive 'Red') }
  if ($a -eq 'S') { $to = "$(@($Drives)[0].letter):\bc250-reset"; return (& $say 'run' '' '' "Save the board to $($to)? It changes nothing on the board." @('save', $to)) }
  if ($a -eq 'X') { return (& $say 'run' '' '' 'Reset Windows now, with Keep my files? Every installed program and game goes. There is no undo.' @('reset', 'yes')) }
  $p = @($Points)[[int]$a - 1]
  if ($p.next -eq 'unknown') { return (& $say 'message' "$($p.name): its state could not be read, so it is not switched here." 'Yellow') }
  $to = Get-Other $p.next
  if ($p.key -eq 'drive-encryption' -and $to -eq 'on') { return (& $say 'message' $EncryptionOn 'Yellow') }
  return (& $say 'run' '' '' "$($p.name): switch it $($to.ToUpper())? This changes the board." @($p.key, $to))
}

# ---- reading the board for them ------------------------------------------------------------------------------------
function Invoke-Exe([string]$File, [string[]]$Arguments) {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = @(& $File @Arguments 2>&1 | ForEach-Object { "$_" }); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $old }
  [pscustomobject]@{ code = $code; text = ($out -join ' '); lines = $out }
}
function Read-BackupDrives { Get-BackupDrives (Get-Volume) $env:SystemDrive }
function Read-MemoryIntegrity {
  $running = $null
  try { $running = @((Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop).SecurityServicesRunning) } catch { }
  Get-MemoryIntegrity $running (Get-ItemProperty -LiteralPath $HvciKey -ErrorAction SilentlyContinue).Enabled
}
function Read-RepairScreen { Get-RepairScreen $(if ([IO.File]::Exists($ReAgent)) { [IO.File]::ReadAllText($ReAgent) } else { '' }) }
function Read-DriveEncryption {
  $v = $null
  try { $v = @(Get-BitLockerVolume -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ MountPoint = [string]$_.MountPoint; VolumeStatus = [string]$_.VolumeStatus } }) } catch { }
  Get-DriveEncryption $v
}
# Test signing for the next start, from Windows' boot configuration. bcdedit prints its values in the language of
# Windows, so this asks the configuration itself. An element that is not there is the default, off.
function Read-TestSigningNext {
  try {
    $st = (Invoke-CimMethod -Namespace root\WMI -ClassName BcdStore -MethodName OpenStore -Arguments @{ File = '' }).Store
    $o = (Invoke-CimMethod -InputObject $st -MethodName OpenObject -Arguments @{ Id = $CurrentEntry }).Object
    try { return [bool](Invoke-CimMethod -InputObject $o -MethodName GetElement -Arguments @{ Type = $TestSigningElement }).Element.Boolean }
    catch { if ("$($_.FullyQualifiedErrorId)" -match '0xd0000225') { return $false } else { throw } }
  } catch { return $null }
}
function Read-TestSigning {
  $o = [string](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions -ErrorAction SilentlyContinue).SystemStartOptions
  Get-TestSigning ($o -match 'TESTSIGNING') (Read-TestSigningNext)
}
function Read-WindowsFit {
  $v = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
  $newest = $null
  try { $newest = @(Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn | Select-Object -Last 1 | ForEach-Object { $_.InstalledOn })[0] } catch { }
  Get-WindowsFit ([string]$v.EditionID) ([int]$v.CurrentBuild) ([int]$v.UBR) ([string]$v.DisplayVersion) ([string]$env:PROCESSOR_ARCHITECTURE) $newest
}
function Read-Points { @((Read-MemoryIntegrity), (Read-DriveEncryption), (Read-RepairScreen), (Read-TestSigning)) }
function Read-SecureBoot { try { return [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { return $null } }
function Read-CiPolicies {
  $tool = Join-Path $env:SystemRoot 'System32\CiTool.exe'
  if (-not [IO.File]::Exists($tool)) { return @() }
  try { return @(((Invoke-Exe $tool @('-lp', '-json')).text | ConvertFrom-Json -ErrorAction Stop).Policies | Where-Object { $_ -and $_.PolicyID }) } catch { return @() }
}

# ---- the four switches ---------------------------------------------------------------------------------------------
function Get-Wanted([string]$To) { if ($To -notin 'on', 'off') { throw 'say on or off. Nothing changed.' }; return $To }
function Get-Other([string]$To) { if ($To -eq 'on') { 'off' } else { 'on' } }
function Assert-Switch {
  if (-not (Test-Admin)) { throw 'run this in an administrator PowerShell. Nothing changed.' }
  if (-not @(Read-BackupDrives).Count) { throw "$NoDrive Nothing changed." }
}
function Set-MemoryIntegrity([string]$To) {
  $To = Get-Wanted $To; Assert-Switch
  $was = Read-MemoryIntegrity
  "before: memory integrity is $($was.now) in this start, and set $($was.next) for the next start"
  if ($was.next -eq $To) { "memory integrity is set $To for the next start already. Nothing changed."; return }
  if (-not (Test-Path -LiteralPath $HvciKey)) { New-Item -Path $HvciKey -Force | Out-Null }
  New-ItemProperty -LiteralPath $HvciKey -Name Enabled -Value $(if ($To -eq 'on') { 1 } else { 0 }) -PropertyType DWord -Force | Out-Null
  if ((Read-MemoryIntegrity).next -ne $To) { throw "memory integrity did not take the setting $To." }
  "after: memory integrity is set $To for the next start. Restart the board for it."
  if ($To -eq 'on') { 'With memory integrity on, Windows may refuse the GPU driver.' }
  "To undo: reset-kit.ps1 memory-integrity $(Get-Other $To)."
}
function Set-DriveEncryption([string]$To) {
  $To = Get-Wanted $To
  if ($To -eq 'on') { throw "$EncryptionOn Nothing changed." }
  Assert-Switch
  $was = Read-DriveEncryption
  if ($was.now -eq 'unknown') { throw 'Windows does not say whether a drive is encrypted. Nothing changed.' }
  if ($was.now -eq 'off') { 'drive encryption is off already. Nothing changed.'; return }
  "before: $($was.note)"
  foreach ($v in @(Get-BitLockerVolume | Where-Object { [string]$_.VolumeStatus -ne 'FullyDecrypted' })) {
    Disable-BitLocker -MountPoint $v.MountPoint | Out-Null
    "decrypting $($v.MountPoint): it runs on by itself and can take hours. 'checks' shows when it is done."
  }
  'There is no undo here: drive encryption is turned on in the Settings of Windows.'
}
function Set-RepairScreen([string]$To) {
  $To = Get-Wanted $To; Assert-Switch
  $was = Read-RepairScreen
  if ($was.now -eq $To) { "Windows' repair screen is $To already. Nothing changed."; return }
  $r = Invoke-Exe (Join-Path $env:SystemRoot 'System32\reagentc.exe') @($(if ($To -eq 'on') { '/enable' } else { '/disable' }))
  if ($r.code -ne 0 -or (Read-RepairScreen).now -ne $To) { throw "reagentc did not turn Windows' repair screen $To (exit code $($r.code)): $($r.text)" }
  "Windows' repair screen was $($was.now) and is $To now."
  if ($To -eq 'off') { 'Without it, the way back from the repair screen needs a Windows 11 USB stick.' }
  "To undo: reset-kit.ps1 repair-screen $(Get-Other $To)."
}
function Set-TestSigning([string]$To, [bool]$Forced) {
  $To = Get-Wanted $To; Assert-Switch
  $was = Read-TestSigning
  "before: test signing is $($was.now) in this start, and set $($was.next) for the next start"
  if ($was.next -eq $To) { "test signing is set $To for the next start already. Nothing changed."; return }
  if ($To -eq 'off') {
    $problems = @(Get-TestSigningProblems (Read-SecureBoot) (Read-CiPolicies))
    $fit = Read-WindowsFit; if ($fit.done -eq $false) { $problems = @($fit.detail) + $problems }
    if ($problems.Count -and -not $Forced) { throw "with test signing off, Windows would not load the GPU driver at the next start. $($problems -join ' ') Nothing changed. -Force turns it off all the same." }
    foreach ($p in $problems) { "forced past: $p" }
  }
  $r = Invoke-Exe (Join-Path $env:SystemRoot 'System32\bcdedit.exe') @('/set', '{current}', 'testsigning', $To)
  $is = (Read-TestSigning).next
  if ($r.code -ne 0 -or ($is -ne 'unknown' -and $is -ne $To)) { throw "bcdedit did not set test signing $To (exit code $($r.code)): $($r.text)" }
  "after: test signing is set $To for the next start$(if ($is -eq 'unknown') { ', by bcdedit''s own word: it could not be read back' }). Restart the board for it."
  "To undo: reset-kit.ps1 test-signing $(Get-Other $To)."
}

# ---- the checklist: what must be right before a step, and each step with its proof ---------------------------------
$SblGuid = '{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}'
$EspType = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'

# One line of the checklist. done is $true, $false, or $null when the board did not say.
function New-Check([string]$Text, $Done, [string]$Detail) { [pscustomobject]@{ text = $Text; done = $Done; detail = $Detail } }
# Whether a point is as wanted, in this start and for the next one. $null when it could not be read.
function Test-Point($Point, [string]$Want) {
  if (-not $Point -or $Point.now -eq 'unknown') { return $null }
  return ($Point.now -eq $Want -and $Point.next -in $Want, 'unknown')
}
# The whole checklist from one set of readings. Nothing here reads the board: Read-Board does that.
# next names the first step that still has an open line.
function Get-Steps($R) {
  $p = @{}; foreach ($x in @($R.points)) { $p[$x.key] = $x }
  $s = $R.saved
  $policy = -not @(Get-TestSigningProblems $true $R.policies).Count           # Secure Boot has a line of its own
  $keys = @($R.keys)
  $off = $(if ($p['test-signing']) { $p['test-signing'].now -eq 'off' } else { $null })
  $sections = @(
    [pscustomobject]@{ step = 0; title = 'Before a step'; checks = @(
      $(if ($R.windows) { New-Check $R.windows.text $R.windows.done $R.windows.detail } else { New-Check 'Windows 11 of an edition that takes our policy' $null 'not read' })
      (New-Check 'A backup drive is connected' ([bool]@($R.drives).Count) (@(@($R.drives) | ForEach-Object { "$($_.letter):" }) -join ', '))
      (New-Check 'A saved copy of the board is on it' ([bool]$s) $(if ($s) { "$($s.folder), $($s.files) files, of $($s.time.ToString('dd-MM-yyyy HH:mm'))$(if ($s.not_copied) { ", $($s.not_copied) NOT copied" })" } else { "make it with 'save'" }))
      (New-Check 'A restore point of the last 24 hours is there' ([bool]($R.restore -and $R.restore.time -gt $R.now.AddHours(-24))) $(if ($R.restore) { "$($R.restore.time.ToString('dd-MM-yyyy HH:mm')) $($R.restore.text)" } else { 'none' }))
      (New-Check 'Windows repair screen is on' (Test-Point $p['repair-screen'] 'on') '')
      (New-Check 'Drive encryption is off' (Test-Point $p['drive-encryption'] 'off') $(if ($p['drive-encryption']) { $p['drive-encryption'].note }))
      (New-Check 'Memory integrity is off, also for the next start' (Test-Point $p['memory-integrity'] 'off') '')
      (New-Check 'The bundle of this script is whole' $(if ($R.bundle) { $R.bundle.wrong -eq 0 } else { $null }) $(if ($R.bundle) { "$($R.bundle.version), $($R.bundle.files) files, $($R.bundle.wrong) wrong" } else { "not read: run this from the bundle's board folder" }))) }
    [pscustomobject]@{ step = 1; title = 'Step 1: the new bc250-sbl.efi'; checks = @(
      (New-Check 'This start went through bc250-sbl.efi' ([bool]$R.sbl_line) $R.sbl_line)
      (New-Check 'The program on the EFI partition knows the Secure Boot answer' $(if ($R.esp) { [bool]$R.sbl_knows } else { $null }) '')) }
    [pscustomobject]@{ step = 2; title = 'Step 2: the keys, and one start with the answer'; checks = @(
      (New-Check 'pk.esl, kek.esl and db.esl are on the EFI partition' $(if ($R.esp) { $keys.Count -eq 3 } else { $null }) ($keys -join ', '))
      (New-Check 'bc250-sbl.efi gave the Secure Boot answer in this start' ([string]$R.secure_line -like '*state=on*') $R.secure_line)
      (New-Check 'Windows says that Secure Boot is on' $(if ($null -eq $R.secure_boot) { $false } else { [bool]$R.secure_boot }) $(if ($null -eq $R.secure_boot) { 'Windows gives no answer: this firmware has no Secure Boot of its own' }))) }
    [pscustomobject]@{ step = 3; title = 'Step 3: the policy, and the answer at every start'; checks = @(
      (New-Check 'Our policy file is on the EFI partition' $(if ($R.esp) { [bool]@($R.policy_files).Count } else { $null }) (@($R.policy_files) -join ', '))
      (New-Check 'secure.on is on the EFI partition' $(if ($R.esp) { [bool]$R.secure_on } else { $null }) '')
      (New-Check "Windows lists '$TrustPolicyName' as signed, enforced and authorized" $policy '')) }
    [pscustomobject]@{ step = 4; title = 'Step 4: Reset this PC'; checks = @(
      (New-Check 'Windows was installed after the saved copy was made' $(if ($s -and $R.installed) { $R.installed -gt $s.time } else { $null }) $(if ($R.installed) { "installed $($R.installed.ToString('dd-MM-yyyy HH:mm'))" }))) }
    [pscustomobject]@{ step = 5; title = 'Step 5: after the reset'; checks = @(
      (New-Check 'The SSH server runs' ($R.sshd -eq 'Running') $R.sshd)
      (New-Check 'Test signing is off in this start' $off '')
      (New-Check 'Windows can load the driver by the policy' ([bool]($off -and $R.secure_boot -eq $true -and $policy)) '')
      (New-Check 'The GPU runs our driver' ([bool]($R.gpu_service -eq 'Running' -and [string]$R.gpu -like '*bc250-windows-driver*')) "$($R.gpu), service $($R.gpu_service)")) })
  $open = @($sections | Where-Object { $_.step -gt 0 -and @($_.checks | Where-Object { $_.done -ne $true }).Count } | Select-Object -First 1)
  [pscustomobject]@{ sections = $sections; next = $(if ($open.Count) { $open[0].title } else { '' }) }
}
# The checklist as lines with a color: [x] done, [ ] open, [?] not read.
function Get-SectionLines($Sections) {
  $lines = New-Object System.Collections.Generic.List[object]
  foreach ($sec in @($Sections)) {
    $lines.Add([pscustomobject]@{ text = $sec.title; color = 'White' })
    foreach ($c in @($sec.checks)) {
      $mark = $(if ($null -eq $c.done) { '[?]' } elseif ($c.done) { '[x]' } else { '[ ]' })
      $lines.Add([pscustomobject]@{ text = "  $mark $($c.text)"; color = $(if ($null -eq $c.done) { 'DarkGray' } elseif ($c.done) { 'Green' } else { 'Yellow' }) })
      if ($c.detail) { $lines.Add([pscustomobject]@{ text = "        $($c.detail)"; color = 'DarkGray' }) }
    }
    $lines.Add([pscustomobject]@{ text = ''; color = 'Gray' })
  }
  return $lines.ToArray()
}
function Get-StepLines($Steps) {
  $lines = New-Object System.Collections.Generic.List[object]
  foreach ($l in @(Get-SectionLines $Steps.sections)) { $lines.Add($l) }
  $lines.Add([pscustomobject]@{ text = 'Step 6: the three game series. Not read here: Win Game Benchmark has the reports.'; color = 'Gray' })
  $lines.Add([pscustomobject]@{ text = $(if ($Steps.next) { "Next: $($Steps.next)" } else { 'Every step that can be read here is done.' }); color = 'White' })
  return $lines.ToArray()
}

# ---- reading the board for the checklist ---------------------------------------------------------------------------
function Initialize-Firmware {
  if ('KitFw' -as [type]) { return }
  Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class KitFw {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern uint GetFirmwareEnvironmentVariableW(string name, string guid, byte[] buf, uint size);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValueW(string sys, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TP { public uint Count; public long Luid; public uint Attr; }
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TP tp, uint len, IntPtr prev, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  public static int Enable() { IntPtr t; if (!OpenProcessToken(GetCurrentProcess(), 0x28, out t)) return Marshal.GetLastWin32Error();
    TP tp = new TP(); tp.Count = 1; tp.Attr = 2; if (!LookupPrivilegeValueW(null, "SeSystemEnvironmentPrivilege", out tp.Luid)) return Marshal.GetLastWin32Error();
    AdjustTokenPrivileges(t, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero); return Marshal.GetLastWin32Error(); }
  public static byte[] Get(string name, string guid) { byte[] b = new byte[65536]; uint n = GetFirmwareEnvironmentVariableW(name, guid, b, (uint)b.Length);
    if (n == 0) return null; byte[] r = new byte[n]; Array.Copy(b, r, n); return r; }
}
'@
}
# A text that bc250-sbl.efi left for this start. Empty when it is not there or cannot be read.
function Read-FirmwareText([string]$Name) {
  try { Initialize-Firmware; [void][KitFw]::Enable(); $b = [KitFw]::Get($Name, $SblGuid); if ($null -eq $b) { return '' }; return [Text.Encoding]::ASCII.GetString($b).Trim([char]0, [char]32) }
  catch { return '' }
}
# The EFI partition by its volume name, so it gets no drive letter. Empty when it is not found.
function Get-EspRoot {
  try { return [string](@(Get-Partition -ErrorAction Stop | Where-Object { $_.GptType -eq $EspType } | Select-Object -First 1 | ForEach-Object { $_.AccessPaths } | Where-Object { $_ -like '\\?\Volume*' })[0]) }
  catch { return '' }
}
# The newest saved copy on a backup drive: in a drive's own folder or one folder deeper.
function Read-Saved($Drives) {
  $best = $null
  foreach ($d in @($Drives)) {
    $top = "$($d.letter):\"
    foreach ($r in @($top) + @(Get-ChildItem -LiteralPath $top -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })) {
      foreach ($f in @(Get-ChildItem -LiteralPath $r -Directory -Filter '*-before-reset' -ErrorAction SilentlyContinue)) {
        try { $j = [IO.File]::ReadAllText((Join-Path $f.FullName 'manifest.json')) | ConvertFrom-Json; $t = [datetime]$j.time } catch { continue }
        if (-not $best -or $t -gt $best.time) { $best = [pscustomobject]@{ folder = $f.FullName; time = $t; files = @($j.files).Count; not_copied = @($j.not_copied).Count } }
      }
    }
  }
  return $best
}
function Read-RestorePoint {
  try {
    $r = @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object SequenceNumber | Select-Object -Last 1)
    if ($r.Count) { return [pscustomobject]@{ time = [Management.ManagementDateTimeConverter]::ToDateTime($r[0].CreationTime); text = [string]$r[0].Description } }
  } catch { }
  return $null
}
# The bundle this script is in: every file of bundle.json against its checksum. $null outside a bundle.
function Read-Bundle {
  $f = $(if ($PSScriptRoot) { Join-Path (Split-Path -Parent $PSScriptRoot) 'bundle.json' } else { '' })
  if (-not $f -or -not [IO.File]::Exists($f)) { return $null }
  try {
    $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json; $root = Split-Path -Parent $f
    $wrong = @(@($j.files) | Where-Object { $x = Join-Path $root $_.path; -not [IO.File]::Exists($x) -or (Get-Sha256 $x) -ne [string]$_.sha256 })
    return [pscustomobject]@{ version = [string]$j.version; files = @($j.files).Count; wrong = $wrong.Count }
  } catch { return $null }
}
function Read-Board {
  $drives = @(Read-BackupDrives); $esp = Get-EspRoot
  $there = { param($rel) [bool]($esp -and [IO.File]::Exists($esp + $rel)) }
  $knows = $false
  if (& $there 'EFI\bc250\bc250-sbl.efi') {
    $bytes = [IO.File]::ReadAllBytes($esp + 'EFI\bc250\bc250-sbl.efi')
    $knows = [Text.Encoding]::Unicode.GetString($bytes).Contains('secure.on') -or [Text.Encoding]::Unicode.GetString($bytes, 1, $bytes.Length - 1).Contains('secure.on')
  }
  $ids = @(); if (& $there 'EFI\bc250\policy.txt') { $ids = @([IO.File]::ReadAllLines($esp + 'EFI\bc250\policy.txt') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
  $gpu = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.DeviceClass -eq 'DISPLAY' } | ForEach-Object { "$($_.DeviceName) $($_.DriverVersion)" })
  $svc = Get-CimInstance Win32_SystemDriver -Filter "Name='bc250kmd'" -ErrorAction SilentlyContinue
  $sshd = Get-Service -Name sshd -ErrorAction SilentlyContinue
  [pscustomobject]@{ now = (Get-Date); board = (Read-BoardName); windows = (Read-WindowsFit); drives = $drives; saved = (Read-Saved $drives); restore = (Read-RestorePoint); points = @(Read-Points); bundle = (Read-Bundle)
    esp = [bool]$esp; sbl_line = (Read-FirmwareText 'Bc250AcpiFix'); sbl_knows = [bool]$knows
    keys = @('pk.esl', 'kek.esl', 'db.esl' | Where-Object { & $there ('EFI\bc250\keys\' + $_) })
    secure_line = (Read-FirmwareText 'Bc250Secure'); secure_boot = (Read-SecureBoot); secure_on = (& $there 'EFI\bc250\secure.on')
    policy_files = @($ids | Where-Object { & $there ('EFI\Microsoft\Boot\CiPolicies\Active\' + $_ + '.cip') }); policies = @(Read-CiPolicies)
    installed = (Get-CimInstance Win32_OperatingSystem).InstallDate; sshd = $(if ($sshd) { [string]$sshd.Status } else { 'not there' })
    gpu = ($gpu -join ', '); gpu_service = $(if ($svc) { [string]$svc.State } else { 'not there' }) }
}

# ---- the reset itself, and the first step after it ------------------------------------------------------------------
# Windows has a program way to "Reset this PC, Keep my files": the method doWipePersistUserData of its reset provider
# (the RemoteWipe CSP). It answers to Windows' own account only, so a task of that account calls it once.
# No other method of that provider is named in this script: the others remove the user's files too.
$ResetTask = 'bc250-reset-kit-reset'
$ResetMethod = 'doWipePersistUserDataMethod'
$SavedMaxHours = 6                                   # a saved copy older than this does not count for the reset
$AfterName = 'AFTER-THE-RESET.cmd'
$BoardName = 'BC-250'                                # the reset starts on this board only
$ResetCode = @'
$ErrorActionPreference = 'Stop'
try {
  $n = 'root\cimv2\mdm\dmmap'
  $i = Get-CimInstance -Namespace $n -ClassName 'MDM_RemoteWipe' -Filter "ParentID='./Vendor/MSFT' and InstanceID='RemoteWipe'"
  $p = New-Object Microsoft.Management.Infrastructure.CimMethodParametersCollection
  $p.Add([Microsoft.Management.Infrastructure.CimMethodParameter]::Create('param', '', 'String', 'In'))
  $r = (New-CimSession).InvokeMethod($n, $i, 'RESET-METHOD', $p)
  [IO.File]::WriteAllText('RESET-ANSWER', 'returned ' + $r.ReturnValue.Value)
} catch { [IO.File]::WriteAllText('RESET-ANSWER', 'failed: ' + $_.Exception.Message) }
'@

# Why the reset must not start. Empty when it may. A line with steps = $true is one that -Force passes.
function Get-ResetProblems($R) {
  $p = @{}; foreach ($x in @($R.points)) { $p[$x.key] = $x }
  $say = { param($text, $steps) [pscustomobject]@{ text = [string]$text; steps = [bool]$steps } }
  $out = @()
  if ([string]$R.board -notlike "*$BoardName*") { $out += (& $say "This computer is not a $($BoardName): '$($R.board)'.") }
  if ($R.windows -and $R.windows.done -eq $false) { $out += (& $say $R.windows.detail) }
  if (-not @($R.drives).Count) { $out += (& $say 'No backup drive is connected.') }
  elseif (-not $R.saved) { $out += (& $say "No saved copy of the board is on the backup drive. Make it with 'save'.") }
  elseif ($R.saved.time -lt $R.now.AddHours(-$SavedMaxHours)) { $out += (& $say "The saved copy is of $($R.saved.time.ToString('dd-MM-yyyy HH:mm')), older than $SavedMaxHours hours. Make a new one with 'save'.") }
  elseif ($R.saved.not_copied) { $out += (& $say "The saved copy misses $($R.saved.not_copied) files. Make a new one with 'save'.") }
  if ((Test-Point $p['repair-screen'] 'on') -ne $true) { $out += (& $say "Windows' repair screen is not on. The reset runs in it: reset-kit.ps1 repair-screen on.") }
  if ((Test-Point $p['drive-encryption'] 'off') -ne $true) { $out += (& $say 'Drive encryption is not off: reset-kit.ps1 drive-encryption off.') }
  foreach ($sec in @((Get-Steps $R).sections | Where-Object { $_.step -in 1, 2, 3 })) {
    if (@($sec.checks | Where-Object { $_.done -ne $true }).Count) { $out += (& $say "'$($sec.title)' is not done. Without it the reset does not make Windows trust our policy." $true) }
  }
  return $out
}
# What the owner reads before the yes.
function Get-ResetPlan($R) {
  @("This starts Reset this PC with Keep my files, by Windows' own reset method. Nobody clicks through Settings."
    'What goes: every installed program and game, the drivers they brought, the settings of Windows and the SSH server.'
    "What stays, by Microsoft's word: your own files in C:\Users. The EFI partition stays too: bc250-sbl.efi, the keys and the policy."
    "The saved copy: $($R.saved.folder), $($R.saved.files) files, of $($R.saved.time.ToString('dd-MM-yyyy HH:mm'))."
    'Windows prepares the reset and restarts by itself, more than once. That can take an hour or two. Do not switch the board off.'
    "After it: sign in, open $(Split-Path -Parent $R.saved.folder) in Explorer and double-click $AfterName. Choose Yes."
    'There is no undo. The saved copy and a new download of the games bring back what is gone.')
}
function Read-BoardName { $b = Get-CimInstance Win32_BaseBoard -ErrorAction SilentlyContinue; return "$($b.Manufacturer) $($b.Product)".Trim() }
function Invoke-Capture([string[]]$Arguments) {
  $c = Join-Path $PSScriptRoot 'capture.ps1'
  if (-not [IO.File]::Exists($c)) { return 'capture.ps1 is not beside this script: no capture was taken' }
  $r = Invoke-Exe (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $c) + $Arguments)
  return [string](@($r.lines) | Select-Object -Last 1)
}
# The starter for after the reset, beside the saved folder: a double-click, a yes, and after-reset runs.
function Get-AfterCmd([string]$FolderName) {
  @('@echo off'
    'rem Made by reset-kit.ps1 reset. Start it after the reset of Windows, with a double-click.'
    'rem It asks for administrator rights. Then it puts the SSH server back, saves the logs of the reset and shows the checklist.'
    ('powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList ''-NoProfile'',''-ExecutionPolicy'',''Bypass'',''-NoExit'',''-File'',''\"%~dp0' + $FolderName + '\reset-kit.ps1\"'',''after-reset''"'))
}
# Calls Windows' reset method from a task of Windows' own account, and gives its answer. 'returned 0' means taken.
function Start-WindowsReset([string]$AnswerFile) {
  $b = Get-CimInstance Win32_BaseBoard -ErrorAction SilentlyContinue                    # read here once more, on purpose
  if ("$($b.Manufacturer) $($b.Product)" -notlike "*$BoardName*") { throw "this computer is not a $BoardName. Nothing changed." }
  Remove-Item -LiteralPath $AnswerFile -Force -ErrorAction SilentlyContinue
  $code = $ResetCode.Replace('RESET-METHOD', $ResetMethod).Replace('RESET-ANSWER', $AnswerFile)
  $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $action = New-ScheduledTaskAction -Execute $shell -Argument ('-NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code)))
  Register-ScheduledTask -TaskName $ResetTask -Action $action -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest) -Force | Out-Null
  Start-ScheduledTask -TaskName $ResetTask
  for ($i = 0; $i -lt 60 -and -not [IO.File]::Exists($AnswerFile); $i++) { Start-Sleep -Seconds 2 }
  if (-not [IO.File]::Exists($AnswerFile)) { return 'no answer within 2 minutes' }
  Unregister-ScheduledTask -TaskName $ResetTask -Confirm:$false -ErrorAction SilentlyContinue
  return [IO.File]::ReadAllText($AnswerFile).Trim()
}
function Write-ResetLine([string]$File, [string]$Text) {
  try { [IO.File]::AppendAllText($File, $Text + [Environment]::NewLine, $Utf8) } catch { }
  $Text
}
function Invoke-Reset([string]$Answer, [bool]$Forced) {
  if (-not (Test-Admin)) { throw 'run this in an administrator PowerShell. Nothing changed.' }
  $R = Read-Board
  $problems = @(Get-ResetProblems $R)
  $stop = @($problems | Where-Object { -not ($Forced -and $_.steps) })
  if ($stop.Count) { throw "the reset does not start. $(@($stop | ForEach-Object { $_.text }) -join ' ') Nothing changed.$(if (@($stop | Where-Object { -not $_.steps }).Count -eq 0) { ' -Force starts it all the same.' })" }
  $dir = $R.saved.folder; $log = Join-Path $dir 'reset-log.txt'
  Write-ResetLine $log "reset-kit.ps1 reset, $((Get-Date).ToString('dd-MM-yyyy HH:mm:ss'))"
  foreach ($p in $problems) { Write-ResetLine $log "forced past: $($p.text)" }
  foreach ($l in @(Get-ResetPlan $R)) { Write-ResetLine $log $l }
  if ($Answer -ne 'yes') { $Answer = ([string](Read-Host 'Type yes to start the reset of Windows')).Trim().ToLower() }
  if ($Answer -ne 'yes') { Write-ResetLine $log 'No yes was given. Nothing changed.'; return }
  foreach ($tool in 'reset-kit.ps1', 'capture.ps1') {
    $t = Join-Path $PSScriptRoot $tool
    if ([IO.File]::Exists($t) -and $PSScriptRoot -ne $dir) { Copy-Item -LiteralPath $t -Destination (Join-Path $dir $tool) -Force }
  }
  $after = Join-Path (Split-Path -Parent $dir) $AfterName
  [IO.File]::WriteAllLines($after, [string[]]@(Get-AfterCmd (Split-Path -Leaf $dir)), (New-Object Text.ASCIIEncoding))
  Write-ResetLine $log "for after the reset: $after, and this script in $dir"
  Write-ResetLine $log (Invoke-Capture @('before-reset', '-Folder', (Join-Path $dir 'capture')))
  Write-ResetLine $log "asking Windows for the reset, $((Get-Date).ToString('HH:mm:ss'))"
  $answer = Start-WindowsReset (Join-Path $LogDir 'reset-answer.txt')
  Write-ResetLine $log "Windows' answer: $answer"
  if ($answer -eq 'returned 0') { Write-ResetLine $log 'Windows took the reset. It restarts by itself: leave the board alone until it asks you to sign in.'; return }
  $script:Failed = $true
  Write-ResetLine $log "Windows did not confirm the reset. If the board does not restart within 10 minutes, nothing was changed.$(if ($answer -like 'no answer*') { " The task $ResetTask is still there. It has no trigger and starts only by hand." })"
}
function Invoke-AfterReset([string]$Dir) {
  if (-not $Dir -or -not [IO.Directory]::Exists($Dir)) { throw "the saved folder '$Dir' is not there. Nothing changed." }
  $log = Join-Path $Dir 'reset-log.txt'
  Write-ResetLine $log "reset-kit.ps1 after-reset, $((Get-Date).ToString('dd-MM-yyyy HH:mm:ss'))"
  foreach ($l in @(Invoke-Ssh $Dir)) { Write-ResetLine $log ([string]$l) }
  Write-ResetLine $log (Invoke-Capture @('after-reset', '-Reset', '-Hours', '48'))
  Write-ResetLine $log ''
  foreach ($l in @(Get-StepLines (Get-Steps (Read-Board)))) { Write-ResetLine $log $l.text }
}

# ---- does the board still hold -------------------------------------------------------------------------------------
# What a BC-250 with our driver shows after every start and every change, and what must not be left of an older
# install. The values are here, in one place.
$Expect = [pscustomobject]@{ threads = 16; cus = 38; gpu_limit = 1800; memory = 8192; width = 1920; height = 1080; hertz = 60
  problems = @('PCI Encryption/Decryption Controller', 'Standard PS/2 Keyboard', 'Microsoft PS/2 Mouse') }
# Every file that bc250-sbl.efi and its installer write in \EFI\bc250. Another file there is a leftover.
$EspKnown = @('bc250-sbl.efi', 'bc250-sbl-test.efi', 'bc250-sbl-previous.efi', 'cores.on', 'highestmode.set', 'vram.mb', 'vram.txt', 'secure.on', 'secure.once', 'policy.txt',
  'keys\pk.esl', 'keys\kek.esl', 'keys\db.esl', 'keys\dbx.esl')
$DriverCli = Join-Path $env:ProgramFiles 'amdgpu-wddm\tools\bc250kmd_cli.exe'

function Get-StatusField([string]$Line, [string]$Name) { if ($Line -match "(?:^| )$([regex]::Escape($Name))=(\S+)") { return $Matches[1] }; return '' }
# The newest count in the driver's own log, and the newest clock limit in its power report. $null when there is none.
function Get-CuCount($Log) { $n = $null; foreach ($l in @($Log)) { if ([string]$l -match 'cumode: applied \d+ CUs \((\d+) counted\)') { $n = [int]$Matches[1] } }; return $n }
function Get-GpuLimit($Dpm) { $n = $null; foreach ($l in @($Dpm)) { if ([string]$l -match ' cap (\d+) max \d+') { $n = [int]$Matches[1] } }; return $n }
# The version a bc250-sbl.efi says: a text of its own between two zero bytes.
function Get-ProgramVersion([byte[]]$Bytes) { $m = [regex]::Match([Text.Encoding]::GetEncoding(28591).GetString($Bytes), '\x00(\d+\.\d+\.\d+)\x00'); if ($m.Success) { return $m.Groups[1].Value }; return '' }
# The files that the boot entries start, from what bcdedit prints. No label is read: bcdedit translates them.
function Get-BootPaths($Lines) { @(@($Lines) | ForEach-Object { if ([string]$_ -match '^\S+\s+(\\EFI\\\S.*?)\s*$') { $Matches[1] } }) }
# The file a command line starts, and the file of a driver's service.
function Get-Target([string]$Command) {
  $s = [Environment]::ExpandEnvironmentVariables($Command).Trim()
  if ($s -match '^"([^"]+)"') { return $Matches[1] }
  if ($s -match '^(.+?\.(exe|dll|sys|cmd|bat|msi|ps1))(\s|,|$)') { return $Matches[1] }
  return $s
}
function Get-DriverFile([string]$ImagePath) {
  $p = $ImagePath.Trim()
  if ($p -like '\??\*') { $p = $p.Substring(4) }
  if ($p -like '\SystemRoot\*') { $p = Join-Path $env:SystemRoot $p.Substring(12) }
  if ($p -like 'System32\*') { $p = Join-Path $env:SystemRoot $p }
  return (Get-Target $p)
}
# Whether a file a command names is gone. A command without a full path names nothing that can be checked.
function Test-Gone([string]$Target) { return ($Target -match '^[A-Za-z]:\\' -and -not [IO.File]::Exists($Target) -and -not [IO.Directory]::Exists($Target)) }

# The two lists from one set of readings. Nothing here reads the board: Read-Holds does that. A reading that is
# $null was not read: its line is neither done nor open, and the board does not count as holding.
function Get-Holds($R) {
  $line = [string]$R.sbl_line; $b = $R.bundle_facts
  $none = { param($items) if ($null -eq $items) { $null } else { -not @($items).Count } }
  $some = { param($items) if ($null -eq $items) { 'not read' } else { (@($items) | Select-Object -First 6) -join ', ' } }
  $version = Get-StatusField $line 'version'; $uma = Get-StatusField $line 'uma'
  $pic = $R.picture; $snd = $R.sound
  # Not $(if ...): that turns an empty list into nothing, and nothing means not read.
  $others = $null; if ($null -ne $R.problems) { $others = @(@($R.problems) | Where-Object { $_ -notin $Expect.problems }) }
  $strange = $null; if ($R.esp -and $null -ne $R.esp_files) { $strange = @(@($R.esp_files) | Where-Object { $_ -notin $EspKnown }) }
  $entries = $R.boot_entries
  $ours = @(@($entries) | Where-Object { $_.path -like '\EFI\bc250\*' }); $lost = @(@($entries) | Where-Object { -not $_.there })
  $marks = $null; if ($null -ne $R.certificates) { $marks = @(@($R.certificates) | Sort-Object -Unique) }
  $in = $R.installed
  $works = @(
    (New-Check 'bc250-sbl.efi ran in this start, without an error' ([bool]($line -match '(^| )bc250=1( |$)' -and $line -match '(^| )err=0x0( |$)')) $(if ($line) { "version $version, cores=$(Get-StatusField $line 'cores'), err=$(Get-StatusField $line 'err')" } else { 'this start did not go through it' }))
    (New-Check 'It is the bc250-sbl.efi of this bundle' $(if (-not $b -or -not $R.esp) { $null } else { [bool]($R.sbl_hash -and $R.sbl_hash -eq $b.sbl_hash -and $version -eq $b.sbl_version) }) $(if ($b) { "on the board $version $(([string]$R.sbl_hash + '        ').Substring(0, 8).Trim()), in the bundle $($b.sbl_version) $(([string]$b.sbl_hash + '        ').Substring(0, 8).Trim())" } else { "not read: run this from the bundle's board folder" }))
    (New-Check "The processor has $($Expect.threads) threads, with our power tables" $(if ($null -eq $R.threads) { $null } else { [bool]($R.threads -eq $Expect.threads -and (Get-StatusField $line 'pm') -eq '1' -and (Get-StatusField $line 'stub') -eq '1') }) "$($R.threads) threads, tables pm=$(Get-StatusField $line 'pm') stub=$(Get-StatusField $line 'stub')")
    (New-Check 'The GPU runs the driver that was installed' $(if (-not $in) { $null } else { [bool]($R.gpu_status -eq 'OK' -and $R.gpu_service -eq 'Running' -and $R.gpu_hash -and $R.gpu_hash -eq $in.sys_hash) }) "$($R.gpu), device $($R.gpu_status), service $($R.gpu_service)$(if ($in) { ", build $($in.version)" } else { ', the record of the install was not read' })$(if ($b -and $R.gpu_hash -and $R.gpu_hash -ne $b.sys_hash) { '. This bundle holds another build of the driver: not installed.' })")
    (New-Check "The driver counted $($Expect.cus) CUs" $(if ($null -eq $R.cus) { $null } else { $R.cus -eq $Expect.cus }) $(if ($null -eq $R.cus) { "not read: the driver's own tool gave no count" } else { "$($R.cus) counted" }))
    (New-Check "The GPU clock limit is $($Expect.gpu_limit) MHz" $(if ($null -eq $R.gpu_limit) { $null } else { $R.gpu_limit -eq $Expect.gpu_limit }) $(if ($null -eq $R.gpu_limit) { "not read: the driver's own tool gave no limit" } else { "$($R.gpu_limit) MHz" }))
    (New-Check "The memory for the GPU is $($Expect.memory) MB" $(if (-not $uma) { $null } else { $uma -eq [string]$Expect.memory }) $(if ($uma) { "$uma MB" } else { 'not read: bc250-sbl.efi gave no split' }))
    (New-Check "The picture is $($Expect.width)x$($Expect.height) at $($Expect.hertz) Hz" $(if (-not $pic) { $null } else { [bool]($pic.width -eq $Expect.width -and $pic.height -eq $Expect.height -and $pic.hertz -eq $Expect.hertz) }) $(if ($pic) { "$($pic.width)x$($pic.height) at $($pic.hertz) Hz" } else { 'not read' }))
    (New-Check 'Sound over the display cable is ready' $(if (-not $snd -or $null -eq $snd.driver) { $null } else { [bool]($snd.device -eq 'OK' -and @($snd.outputs).Count -and $snd.driver) }) $(if ($snd) { "device $(if ($snd.device) { $snd.device } else { 'not there' }), output: $(if (@($snd.outputs).Count) { @($snd.outputs) -join ', ' } else { 'none' }), the driver's part $(if ($null -eq $snd.driver) { 'not read' } elseif ($snd.driver) { 'ready' } else { 'not ready' }). Whether you hear it is not read here." } else { 'not read' }))
    (New-Check 'No device has a problem, apart from the three that always have one' (& $none $others) (& $some $others)))
  $left = @(
    (New-Check 'The EFI partition holds no file of an older install' (& $none $strange) (& $some $strange))
    (New-Check 'Every boot entry starts a file that is there, and one entry is ours' $(if ($null -eq $entries) { $null } else { [bool](-not $lost.Count -and $ours.Count -eq 1) }) $(if ($null -eq $entries) { 'not read' } else { "ours: $(if ($ours.Count) { @($ours | ForEach-Object { $_.path }) -join ', ' } else { 'none' })$(if ($lost.Count) { '; file gone: ' + (@($lost | ForEach-Object { $_.path }) -join ', ') })" }))
    (New-Check 'The driver store holds one driver for the GPU: ours' $(if ($null -eq $R.gpu_packages) { $null } else { [bool](@($R.gpu_packages).Count -eq 1 -and [string]@($R.gpu_packages)[0] -like 'bc250kmd.inf *') }) (& $some $R.gpu_packages))
    (New-Check 'One signing certificate of ours is trusted: the one of this bundle' $(if (-not $b -or $null -eq $marks) { $null } else { [bool]($marks.Count -eq 1 -and $marks[0] -eq $b.thumbprint) }) $(if ($null -eq $marks) { 'not read' } elseif ($marks.Count) { $marks -join ', ' } else { 'none' }))
    (New-Check 'No service starts a file that is gone' (& $none $R.dead_services) (& $some $R.dead_services))
    (New-Check 'No installed program points to a folder that is gone' (& $none $R.dead_programs) (& $some $R.dead_programs))
    (New-Check 'No start-up entry or task starts a file that is gone' (& $none $R.dead_startup) (& $some $R.dead_startup))
    (New-Check 'No firewall rule is for a program that is gone' (& $none $R.dead_rules) (& $some $R.dead_rules))
    (New-Check 'Nothing waits for a restart' $(if ($null -eq $R.pending) { $null } else { -not $R.pending }) $(if ($null -eq $R.pending) { 'not read' } else { [string]$R.pending })))
  $sections = @([pscustomobject]@{ title = 'The board works as before'; checks = $works }, [pscustomobject]@{ title = 'Nothing is left of an older install'; checks = $left })
  $all = @($works) + @($left)
  [pscustomobject]@{ sections = $sections; total = $all.Count; open = @($all | Where-Object { $_.done -eq $false }).Count; unread = @($all | Where-Object { $null -eq $_.done }).Count }
}
function Get-HoldLines($Holds) {
  $lines = New-Object System.Collections.Generic.List[object]
  foreach ($l in @(Get-SectionLines $Holds.sections)) { $lines.Add($l) }
  if (-not $Holds.open -and -not $Holds.unread) { $lines.Add([pscustomobject]@{ text = "The board holds: $($Holds.total) of $($Holds.total) lines."; color = 'Green' }) }
  else { $lines.Add([pscustomobject]@{ text = "The board does NOT hold: $($Holds.open) of $($Holds.total) lines are open, $($Holds.unread) could not be read."; color = $(if ($Holds.open) { 'Red' } else { 'Yellow' }) }) }
  return $lines.ToArray()
}

# ---- reading the board for it --------------------------------------------------------------------------------------
# What this bundle holds: the checksums and the certificate the board is compared with. $null outside a bundle.
function Read-BundleFacts {
  $f = $(if ($PSScriptRoot) { Join-Path (Split-Path -Parent $PSScriptRoot) 'bundle.json' } else { '' })
  if (-not $f -or -not [IO.File]::Exists($f)) { return $null }
  try {
    $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json; $sbl = Join-Path (Split-Path -Parent $f) 'sbl\bc250-sbl.efi'
    return [pscustomobject]@{ sys_hash = ([string]$j.sys_sha256).ToLower(); thumbprint = ([string]$j.certificate_thumbprint).ToUpper()
      sbl_hash = $(if ([IO.File]::Exists($sbl)) { Get-Sha256 $sbl } else { '' }); sbl_version = $(if ([IO.File]::Exists($sbl)) { Get-ProgramVersion ([IO.File]::ReadAllBytes($sbl)) } else { '' }) }
  } catch { return $null }
}
# The driver build the installer recorded, with the checksum of its driver file from the library. $null when there is none.
function Read-Installed {
  try {
    $v = [string]([IO.File]::ReadAllText((Join-Path $env:ProgramData 'bc250-windows-driver\record.json')) | ConvertFrom-Json).version
    $j = [IO.File]::ReadAllText((Join-Path (Join-Path (Join-Path $env:ProgramData 'bc250-windows-driver-library') $v) 'bundle.json')) | ConvertFrom-Json
    return [pscustomobject]@{ version = $v; sys_hash = ([string]$j.sys_sha256).ToLower() }
  } catch { return $null }
}
function Read-DriverTool([string]$What) {
  if (-not [IO.File]::Exists($DriverCli)) { return $null }
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { return @(& $DriverCli $What 2>&1 | ForEach-Object { "$_" }) } catch { return $null } finally { $ErrorActionPreference = $old }
}
function Read-Holds {
  $r = @{ sbl_line = (Read-FirmwareText 'Bc250AcpiFix'); bundle_facts = (Read-BundleFacts); installed = (Read-Installed) }
  $esp = Get-EspRoot; $dir = $esp + 'EFI\bc250'; $r.esp = [bool]$esp
  $r.esp_files = $null; $r.sbl_hash = ''; $r.boot_entries = $null
  if ($esp) {
    try { $r.esp_files = @(if ([IO.Directory]::Exists($dir)) { [IO.Directory]::GetFiles($dir, '*', 'AllDirectories') | ForEach-Object { $_.Substring($dir.Length + 1) } }) } catch { $r.esp_files = $null }
    if ([IO.File]::Exists($dir + '\bc250-sbl.efi')) { $r.sbl_hash = Get-Sha256 ($dir + '\bc250-sbl.efi') }
    $bcd = Invoke-Exe (Join-Path $env:SystemRoot 'System32\bcdedit.exe') @('/enum', 'firmware')
    if ($bcd.code -eq 0) { $r.boot_entries = @(Get-BootPaths ($bcd.lines) | ForEach-Object { [pscustomobject]@{ path = $_; there = [IO.File]::Exists($esp.TrimEnd('\') + $_) } }) }
  }
  $r.threads = $null; try { $r.threads = [int](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).NumberOfLogicalProcessors } catch { }
  $svc = Get-CimInstance Win32_SystemDriver -Filter "Name='bc250kmd'" -ErrorAction SilentlyContinue
  $dev = @(Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue)
  $r.gpu = (@(Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.DeviceClass -eq 'DISPLAY' } | ForEach-Object { "$($_.DeviceName) $($_.DriverVersion)" }) -join ', ')
  $r.gpu_status = $(if ($dev.Count) { [string]$dev[0].Status } else { 'not there' }); $r.gpu_service = $(if ($svc) { [string]$svc.State } else { 'not there' })
  $sys = $(if ($svc) { Get-DriverFile ([string]$svc.PathName) } else { '' }); $r.gpu_hash = $(if ($sys -and [IO.File]::Exists($sys)) { Get-Sha256 $sys } else { '' })
  $log = Read-DriverTool 'log'; $r.cus = Get-CuCount $log; $r.gpu_limit = Get-GpuLimit (Read-DriverTool 'dpm')
  $r.picture = $null
  $v = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.CurrentHorizontalResolution })
  if ($v.Count) { $r.picture = [pscustomobject]@{ width = [int]$v[0].CurrentHorizontalResolution; height = [int]$v[0].CurrentVerticalResolution; hertz = [int]$v[0].CurrentRefreshRate } }
  $r.sound = $null
  try {
    $present = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $codec = @($present | Where-Object { $_.InstanceId -like 'HDAUDIO\FUNC_01&VEN_1002*' })
    $r.sound = [pscustomobject]@{ device = $(if ($codec.Count) { [string]$codec[0].Status } else { '' })
      outputs = @($present | Where-Object { $_.Class -eq 'AudioEndpoint' -and $_.InstanceId -like 'SWD\MMDEVAPI\{0.0.0.*' -and $_.Status -eq 'OK' } | ForEach-Object { [string]$_.FriendlyName })
      driver = $(if ($null -eq $log) { $null } else { [bool]@($log | Where-Object { $_ -like '*dpaudio: hw_init done*' }).Count }) }
  } catch { }
  $r.problems = $null; try { $r.problems = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.ConfigManagerErrorCode -ne 0 } | ForEach-Object { [string]$_.Name }) } catch { }
  $r.gpu_packages = $null; try { $r.gpu_packages = @(Get-WindowsDriver -Online -ErrorAction Stop | Where-Object { $_.ClassName -eq 'Display' } | ForEach-Object { "$(Split-Path -Leaf $_.OriginalFileName) $($_.Version)" }) } catch { }
  $r.certificates = $null; try { $r.certificates = @('Root', 'TrustedPublisher' | ForEach-Object { Get-ChildItem -LiteralPath "Cert:\LocalMachine\$_" -ErrorAction Stop } | Where-Object { $_.Subject -like 'CN=BC-250*' } | ForEach-Object { [string]$_.Thumbprint }) } catch { }
  $r.dead_services = $null
  try { $r.dead_services = @(@(Get-CimInstance Win32_Service -ErrorAction Stop) + @(Get-CimInstance Win32_SystemDriver -ErrorAction Stop) | Where-Object { $_.PathName -and (Test-Gone (Get-DriverFile ([string]$_.PathName))) } | ForEach-Object { [string]$_.Name }) } catch { }
  $r.dead_programs = $null
  try {
    $r.dead_programs = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' |
      ForEach-Object { Get-ChildItem -LiteralPath $_ -ErrorAction SilentlyContinue } | ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue } |
      Where-Object { $_.DisplayName -and ((Test-Gone ([string]$_.InstallLocation).Trim('"')) -or ([string]$_.UninstallString -notmatch 'msiexec' -and (Test-Gone (Get-Target ([string]$_.UninstallString))))) } | ForEach-Object { [string]$_.DisplayName })
  } catch { }
  $r.dead_startup = $null
  try {
    $dead = New-Object System.Collections.Generic.List[string]
    foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run') {
      $key = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue; if (-not $key) { continue }
      foreach ($n in $key.GetValueNames()) { $c = [string]$key.GetValue($n); if (-not $c.Trim() -or (Test-Gone (Get-Target $c))) { $dead.Add("$n (starts with Windows)") } }
    }
    foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -notlike '\Microsoft\*' })) {
      $do = [string](@($t.Actions)[0].Execute); if ($do -and (Test-Gone (Get-Target $do))) { $dead.Add("$($t.TaskName) (task)") }
    }
    $r.dead_startup = @($dead)
  } catch { }
  $r.dead_rules = $null
  try {
    $rules = Get-Item -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules' -ErrorAction Stop; $gone = @{}
    foreach ($n in $rules.GetValueNames()) {
      $text = [string]$rules.GetValue($n); if ($text -notmatch '\|App=([^|]+)\|') { continue }
      $app = [Environment]::ExpandEnvironmentVariables($Matches[1])
      if ((Test-Gone $app) -and $app -notlike "$env:SystemRoot\*" -and $app -notlike '*\Microsoft\Edge*') { $gone[$app.ToLower()] = Split-Path -Leaf $app }
    }
    $r.dead_rules = @($gone.Values | Sort-Object)
  } catch { }
  $r.pending = $null
  try {
    $moves = @(@((Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction Stop).PendingFileRenameOperations) | Where-Object { $_ })
    $parts = Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    $r.pending = $(if ($moves.Count -or $parts) { "$($moves.Count) file change(s)$(if ($parts) { ', a Windows update' })" } else { '' })
  } catch { }
  [pscustomobject]$r
}

# ---- sound: a test tone, measured ----------------------------------------------------------------------------------
# The tone: three seconds of silence, so a television has time to lock on, then three beeps. Seconds and on or off.
$ToneParts = @(@(3.0, 0), @(0.7, 1), @(0.5, 0), @(0.7, 1), @(0.5, 0), @(0.7, 1), @(0.5, 0))
$ToneLevel = 9000                                    # of 32767: 0.27 of full scale
# The tone as a WAV file in memory: 48 kHz, 16 bit, stereo, 880 Hz.
function New-ToneWav($Parts) {
  $rate = 48000; $n = 0; foreach ($p in @($Parts)) { $n += [int]($p[0] * $rate) }
  $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $ms; $text = [Text.Encoding]::ASCII
  $w.Write($text.GetBytes('RIFF')); $w.Write([int](36 + $n * 4)); $w.Write($text.GetBytes('WAVEfmt ')); $w.Write([int]16); $w.Write([int16]1); $w.Write([int16]2)
  $w.Write([int]$rate); $w.Write([int]($rate * 4)); $w.Write([int16]4); $w.Write([int16]16); $w.Write($text.GetBytes('data')); $w.Write([int]($n * 4))
  foreach ($p in @($Parts)) {
    $len = [int]($p[0] * $rate)
    for ($i = 0; $i -lt $len; $i++) { $v = [int16]0; if ($p[1]) { $v = [int16]($ToneLevel * [Math]::Sin(2 * [Math]::PI * 880 * $i / $rate)) }; $w.Write($v); $w.Write($v) }
  }
  $w.Flush(); return ,$ms.ToArray()
}
# The lines of a sound test from its readings: the output, its volume, and the peaks measured while the tone played.
function Get-SoundTest($S) {
  if (-not $S) { $checks = @((New-Check 'Windows has an output for sound' $false 'none')) }
  else {
    $busy = [bool]($S.quiet -gt 0.02)
    $checks = @(
      (New-Check 'Windows has an output for sound' $true $S.name)
      (New-Check "It is the GPU's output, over the display cable" ([bool]($S.adapter -and $S.name -like "*($($S.adapter))*")) $(if ($S.adapter) { "the GPU's audio device is '$($S.adapter)'" } else { "the GPU's audio device is not there" }))
      (New-Check 'The output is not muted, and its volume is above zero' ([bool](-not $S.mute -and $S.volume -gt 0)) "volume $([Math]::Round($S.volume * 100))%$(if ($S.mute) { ', muted' })")
      (New-Check "Windows' output carried the tone" $(if ($busy) { $null } else { [bool]($S.loud -ge 0.02) }) $(if ($busy) { "something else was playing (peak $($S.quiet.ToString('0.00')) in the silent part): run it again" } else { "peak $($S.loud.ToString('0.00')) in the beeps, $($S.quiet.ToString('0.00')) in the silence; the tone is $(($ToneLevel / 32767).ToString('0.00'))" })))
  }
  $all = @($checks)
  [pscustomobject]@{ sections = @([pscustomobject]@{ title = 'Sound: a test tone on the default output'; checks = $checks }); open = @($all | Where-Object { $_.done -ne $true }).Count }
}
function Get-SoundLines($Test) {
  $lines = New-Object System.Collections.Generic.List[object]
  foreach ($l in @(Get-SectionLines $Test.sections)) { $lines.Add($l) }
  if ($Test.open) { $lines.Add([pscustomobject]@{ text = 'The sound test did NOT pass.'; color = 'Red' }) }
  else { $lines.Add([pscustomobject]@{ text = 'The signal was there. Now your part: did three beeps come out of the display? This program cannot hear.'; color = 'Green' }) }
  return $lines.ToArray()
}
function Initialize-Sound {
  if ('KitSound.Out' -as [type]) { return }
  Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
namespace KitSound {
  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class Enumerator {}
  [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceEnumerator { int EnumAudioEndpoints(int flow, int mask, out IntPtr devices); int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device); }
  [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDevice { int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); int OpenPropertyStore(int access, out IntPtr props); int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id); int GetState(out int state); }
  [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioMeterInformation { int GetPeakValue(out float peak); }
  [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioEndpointVolume { int F0(IntPtr a); int F1(IntPtr a); int GetChannelCount(out int c); int F3(float l, ref Guid g); int F4(float l, ref Guid g); int GetMasterVolumeLevel(out float l); int GetMasterVolumeLevelScalar(out float l);
    int F7(int ch, float l, ref Guid g); int F8(int ch, float l, ref Guid g); int F9(int ch, out float l); int F10(int ch, out float l); int F11([MarshalAs(UnmanagedType.Bool)] bool m, ref Guid g); int GetMute([MarshalAs(UnmanagedType.Bool)] out bool m); }
  public static class Out {
    static IMMDevice Dev() { IMMDevice d; int hr = ((IMMDeviceEnumerator)new Enumerator()).GetDefaultAudioEndpoint(0, 1, out d); if (hr != 0) throw new Exception("no default output: 0x" + hr.ToString("X8")); return d; }
    static object Act(Guid iid) { object o; int hr = Dev().Activate(ref iid, 23, IntPtr.Zero, out o); if (hr != 0) throw new Exception("activate: 0x" + hr.ToString("X8")); return o; }
    public static string Id() { string s; Dev().GetId(out s); return s; }
    public static float Peak() { float p; ((IAudioMeterInformation)Act(new Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"))).GetPeakValue(out p); return p; }
    public static float Volume() { float v; ((IAudioEndpointVolume)Act(new Guid("5CDF2C82-841E-4546-9722-0CF74078229A"))).GetMasterVolumeLevelScalar(out v); return v; }
    public static bool Mute() { bool m; ((IAudioEndpointVolume)Act(new Guid("5CDF2C82-841E-4546-9722-0CF74078229A"))).GetMute(out m); return m; }
  }
}
'@
}
# Plays the tone on Windows' default output and reads that output's own meter meanwhile. It changes no setting.
# $null when Windows has no output.
function Read-SoundTest {
  try { Initialize-Sound; $id = [KitSound.Out]::Id() } catch { return $null }
  $present = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue)
  $end = @($present | Where-Object { $_.Class -eq 'AudioEndpoint' -and $_.InstanceId -like ('*' + $id.Substring($id.LastIndexOf('{'))) })
  $codec = @($present | Where-Object { $_.InstanceId -like 'HDAUDIO\FUNC_01&VEN_1002*' })
  $wav = New-ToneWav $ToneParts; $silence = [double]$ToneParts[0][0]; $whole = 0.0; foreach ($p in $ToneParts) { $whole += [double]$p[0] }
  $player = New-Object Media.SoundPlayer (New-Object IO.MemoryStream (, $wav)); $player.Load()
  $quiet = 0.0; $loud = 0.0; $clock = [Diagnostics.Stopwatch]::StartNew(); $player.Play()
  try {
    while ($clock.Elapsed.TotalSeconds -lt $whole) {
      $peak = [double][KitSound.Out]::Peak(); $t = $clock.Elapsed.TotalSeconds
      if ($t -lt $silence - 0.5) { $quiet = [Math]::Max($quiet, $peak) } elseif ($t -gt $silence + 0.1) { $loud = [Math]::Max($loud, $peak) }
      Start-Sleep -Milliseconds 90
    }
  } finally { $player.Stop(); $player.Dispose() }
  [pscustomobject]@{ name = $(if ($end.Count) { [string]$end[0].FriendlyName } else { $id }); adapter = $(if ($codec.Count) { [string]$codec[0].FriendlyName } else { '' })
    volume = [double][KitSound.Out]::Volume(); mute = [bool][KitSound.Out]::Mute(); quiet = $quiet; loud = $loud }
}

# ---- the record of starts ------------------------------------------------------------------------------------------
# Every end of Windows on this board and the start after it: restarts, power offs and ends without a close. Windows' own
# log rolls over, and the start log of bc250-sbl.efi holds 16 starts. So the rows are kept in a file, and each reading
# adds the new ones. A restart is frozen when the board had lost its power before the next start: somebody had to
# switch it off. It is slow when the next start came later than $SlowRestart seconds and the start log no longer tells.
$StartsFile = Join-Path $LogDir 'starts.csv'
$StartColumns = @('started', 'ended', 'how', 'by', 'up_min', 'close_ms', 'usb_disk', 'ours', 'next_start', 'away_s', 'power_lost', 'sbl_start', 'verdict')
$SlowRestart = 60                                    # seconds. A good restart of this board is back within 25.
$StampFormat = 'yyyy-MM-dd HH:mm:ss'
$StartReads = @('install-status', 'reset-kit-holds')  # logs of actions that only read: not named in a row

# The records of Bc250StartLog (bc250-sbl\src\bc250_startlog.h), oldest first. None when the bytes are not that log.
function Get-StartLog([byte[]]$b) {
  if (-not $b -or $b.Length -ne 392 -or [Text.Encoding]::ASCII.GetString($b, 0, 4) -ne 'B25L' -or $b[4] -ne 1) { return @() }
  return @(for ($k = 0; $k -lt $b[5]; $k++) {
    $o = 8 + 24 * (($b[6] + 16 - $b[5] + $k) % 16)
    try { [pscustomobject]@{ n = [int][BitConverter]::ToUInt32($b, $o); step = [int]$b[$o + 4]; flags = [int]$b[$o + 13]
        time = (New-Object datetime ([int][BitConverter]::ToUInt16($b, $o + 14)), ([int]$b[$o + 16]), ([int]$b[$o + 17]), ([int]$b[$o + 18]), ([int]$b[$o + 19]), ([int]$b[$o + 20])) } } catch { }
  })
}
function Get-StartVerdict($Row) {
  if ($Row.how -eq 'restart') {
    if ($Row.power_lost -eq 'yes') { return 'frozen' }
    if ([string]$Row.away_s -ne '' -and [int]$Row.away_s -gt $SlowRestart) { return 'slow' }
    return 'good'
  }
  if ($Row.how -in 'stopped in sbl', 'stopped after sbl') { return 'hung' }
  return ''
}
# One row for each start of Windows that has a start after it: how it ended and how the next start came. $E holds plain
# lists: ups and downs (times), reasons (time, kind, by), close (time, ms), usb (time, model), ours (time, name: what
# our own programs did, by their logs) and sbl (Get-StartLog).
# The BIOS clock can run in another time zone: the newest start in the start log is this start, and gives the difference.
function Get-StartRows($E) {
  $iso = [Globalization.CultureInfo]::InvariantCulture
  $ups = @(@($E.ups) | Sort-Object); $downs = @(@($E.downs) | Sort-Object); $log = @($E.sbl)
  $handed = @($log | Where-Object { $_.step -eq 4 }); $zone = $null
  if ($handed.Count -and $ups.Count) { $m = ($handed[-1].time - $ups[-1]).TotalMinutes; $z = 15 * [Math]::Round($m / 15); if ([Math]::Abs($m - $z) -le 2) { $zone = $z } }
  $rows = New-Object System.Collections.Generic.List[object]
  $blank = { $r = [ordered]@{}; foreach ($c in $StartColumns) { $r[$c] = '' }; $r }
  for ($i = 0; $i -lt $ups.Count - 1; $i++) {
    $from = $ups[$i]; $next = $ups[$i + 1]; $after = [datetime]::MaxValue
    if ($i + 2 -lt $ups.Count) { $after = $ups[$i + 2] }
    $down = @($downs | Where-Object { $_ -gt $from -and $_ -lt $next }) | Select-Object -Last 1
    $row = & $blank; $row.started = $from.ToString($StampFormat, $iso); $row.next_start = $next.ToString($StampFormat, $iso); $row.how = 'no close'; $end = $next
    if ($down) {
      $end = $down; $row.ended = $down.ToString($StampFormat, $iso); $row.how = 'close'
      $row.up_min = [string][int][Math]::Floor(($down - $from).TotalMinutes); $row.away_s = [string][int][Math]::Round(($next - $down).TotalSeconds)
      $why = @(@($E.reasons) | Where-Object { $_.time -le $down -and $_.time -ge $down.AddSeconds(-90) } | Sort-Object time) | Select-Object -Last 1
      if ($why) {
        $row.by = [string]$why.by; $row.how = [string]$why.kind
        if ([string]$why.kind -match 'restart') { $row.how = 'restart' } elseif ([string]$why.kind -match 'power off|shutdown') { $row.how = 'power off' }
      }
      $ms = @(@($E.close) | Where-Object { $_.time -gt $next -and $_.time -lt $after } | Sort-Object time) | Select-Object -First 1
      if ($ms) { $row.close_ms = [string]$ms.ms }
    }
    $row.usb_disk = (@(@($E.usb) | Where-Object { $_.time -ge $from.AddSeconds(-5) -and $_.time -lt $end } | ForEach-Object { [string]$_.model } | Sort-Object -Unique) -join ' + ')
    $row.ours = (@(@($E.ours) | Where-Object { $_.time -ge $from -and $_.time -lt $end } | Sort-Object time | ForEach-Object { [string]$_.name } | Select-Object -Unique) -join ', ')
    if ($null -ne $zone) {
      $at = $next.AddMinutes($zone)
      $start = @($handed | Where-Object { $_.time -ge $at.AddSeconds(-60) -and $_.time -le $at.AddSeconds(10) }) | Select-Object -Last 1
      if ($start) {
        $row.sbl_start = [string]$start.n
        # with cores.on, a board that lost its power does the core unlock again and restarts itself, just before this start
        if ($start.flags -band 0x04) {
          $again = @($log | Where-Object { $_.step -eq 3 -and ($_.flags -band 0x08) -and $_.time -le $start.time -and $_.time -ge $start.time.AddSeconds(-120) })
          $row.power_lost = 'no'; if ($again.Count) { $row.power_lost = 'yes' }
        }
      }
    }
    $o = [pscustomobject]$row; $o.verdict = Get-StartVerdict $o; $rows.Add($o)
  }
  # a start that reached bc250-sbl.efi and not Windows
  if ($null -ne $zone) {
    foreach ($r in $log) {
      $t = $r.time.AddMinutes(-$zone); if ($t -lt $ups[0]) { continue }
      $how = ''
      if ($r.step -in 1, 2) { $how = 'stopped in sbl' }
      elseif ($r.step -eq 4 -and -not @($ups | Where-Object { $_ -ge $t.AddSeconds(-10) -and $_ -le $t.AddSeconds(120) }).Count) { $how = 'stopped after sbl' }
      if (-not $how) { continue }
      $row = & $blank; $row.started = $t.ToString($StampFormat, $iso); $row.how = $how; $row.sbl_start = [string]$r.n
      $o = [pscustomobject]$row; $o.verdict = Get-StartVerdict $o; $rows.Add($o)
    }
  }
  return $rows.ToArray()
}
# The rows of the file with the new ones. A row that is in both keeps what it has, and takes what it lacked.
function Merge-StartRows($Old, $New) {
  $by = [ordered]@{}
  foreach ($r in (@($Old) + @($New))) {
    if (-not $r -or -not [string]$r.started) { continue }
    $key = [string]$r.started
    if (-not $by.Contains($key)) { $row = [ordered]@{}; foreach ($c in $StartColumns) { $row[$c] = [string]$r.$c }; $by[$key] = [pscustomobject]$row; continue }
    foreach ($c in $StartColumns) { if (-not [string]$by[$key].$c -and [string]$r.$c) { $by[$key].$c = [string]$r.$c } }
  }
  $all = @($by.Values | Sort-Object started)
  foreach ($r in $all) { $r.verdict = Get-StartVerdict $r }
  return $all
}
function Format-StartRow($Row) {
  $when = [string]$Row.started; if ([string]$Row.ended) { $when = [string]$Row.ended }
  $parts = @()
  if ([string]$Row.up_min -ne '') { $parts += "up $($Row.up_min) min" }
  if ([string]$Row.away_s -ne '') { $parts += "next start after $($Row.away_s) s" }
  if ([string]$Row.usb_disk) { $parts += 'USB disk connected' }
  if ($Row.power_lost -eq 'yes') { $parts += 'the power was lost' }
  if ([string]$Row.by) { $parts += "by $($Row.by)" }
  if ([string]$Row.ours) { $parts += "our actions before it: $($Row.ours)" }
  $verdict = [string]$Row.verdict; if ($verdict -and $verdict -ne 'good') { $verdict = $verdict.ToUpper() }
  $color = 'Gray'; if ($Row.verdict -in 'frozen', 'hung') { $color = 'Red' } elseif ($Row.verdict -eq 'slow') { $color = 'Yellow' }
  [pscustomobject]@{ text = ("  {0}  {1,-17} {2,-6}  {3}" -f $when, $Row.how, $verdict, ($parts -join ', ')).TrimEnd(); color = $color }
}
function Get-StartCounts($Rows) {
  $all = @($Rows); $re = @($all | Where-Object { $_.how -eq 'restart' })
  [pscustomobject]@{ total = $all.Count; restarts = $re.Count; good = @($re | Where-Object { $_.verdict -eq 'good' }).Count; slow = @($re | Where-Object { $_.verdict -eq 'slow' }).Count
    frozen = @($re | Where-Object { $_.verdict -eq 'frozen' }).Count; power_offs = @($all | Where-Object { $_.how -eq 'power off' }).Count
    no_close = @($all | Where-Object { $_.how -eq 'no close' }).Count; hung = @($all | Where-Object { $_.verdict -eq 'hung' }).Count }
}
function Get-StartSummary($Rows) {
  $c = Get-StartCounts $Rows
  "Starts on record: $($c.total). Restarts $($c.restarts): $($c.good) good, $($c.slow) slow, $($c.frozen) frozen. The action starts lists them."
}
function Get-StartLines($Rows, [int]$Show = 12) {
  $all = @(@($Rows) | Sort-Object started); $lines = New-Object System.Collections.Generic.List[object]
  if (-not $all.Count) { $lines.Add([pscustomobject]@{ text = 'No end or start of Windows is on record yet.'; color = 'Yellow' }); return $lines.ToArray() }
  $c = Get-StartCounts $all; $re = @($all | Where-Object { $_.how -eq 'restart' }); $bad = @($re | Where-Object { $_.verdict -ne 'good' })
  $lines.Add([pscustomobject]@{ text = "Ends and starts of Windows on record: $($c.total), from $($all[0].started)"; color = 'White' })
  $back = @($re | Where-Object { $_.verdict -eq 'good' -and [string]$_.away_s -ne '' } | ForEach-Object { [int]$_.away_s } | Sort-Object)
  $text = "  restarts: $($c.restarts). Good $($c.good), slow $($c.slow), frozen $($c.frozen)."
  if ($back.Count) { $text += " A good one was back in $($back[0]) to $($back[-1]) seconds." }
  $color = 'Green'; if ($bad.Count) { $color = 'Yellow' }
  $lines.Add([pscustomobject]@{ text = $text; color = $color })
  $lines.Add([pscustomobject]@{ text = "  power offs: $($c.power_offs)"; color = 'Gray' })
  $lines.Add([pscustomobject]@{ text = "  ends without a close: $($c.no_close). A hard reset, a power cut or a crash while Windows ran."; color = 'Gray' })
  $color = 'Gray'; if ($c.hung) { $color = 'Red' }
  $lines.Add([pscustomobject]@{ text = "  starts that stopped in or after bc250-sbl.efi: $($c.hung)"; color = $color })
  $with = @($re | Where-Object { [string]$_.usb_disk }); $without = @($re | Where-Object { -not [string]$_.usb_disk })
  $lines.Add([pscustomobject]@{ text = "  restarts with a USB disk connected: $($with.Count), not good $(@($with | Where-Object { $_.verdict -ne 'good' }).Count). Without one: $($without.Count), not good $(@($without | Where-Object { $_.verdict -ne 'good' }).Count)."; color = 'Gray' })
  $with = @($re | Where-Object { [string]$_.ours }); $without = @($re | Where-Object { -not [string]$_.ours })
  $lines.Add([pscustomobject]@{ text = "  restarts after an action of ours in that session: $($with.Count), not good $(@($with | Where-Object { $_.verdict -ne 'good' }).Count). Without one: $($without.Count), not good $(@($without | Where-Object { $_.verdict -ne 'good' }).Count)."; color = 'Gray' })
  if ($bad.Count) {
    $lines.Add([pscustomobject]@{ text = ''; color = 'Gray' }); $lines.Add([pscustomobject]@{ text = 'Every restart that was not good:'; color = 'White' })
    foreach ($r in $bad) { $lines.Add((Format-StartRow $r)) }
  }
  $lines.Add([pscustomobject]@{ text = ''; color = 'Gray' }); $lines.Add([pscustomobject]@{ text = "The last $([Math]::Min($Show, $all.Count)):"; color = 'White' })
  foreach ($r in @($all | Select-Object -Last $Show)) { $lines.Add((Format-StartRow $r)) }
  $lines.Add([pscustomobject]@{ text = ''; color = 'Gray' }); $lines.Add([pscustomobject]@{ text = "All rows: $StartsFile"; color = 'DarkGray' })
  return $lines.ToArray()
}
# What our own programs did, by the names of their logs and of the copies they make of the boot entries. The time is the
# one in the name. A log of an action that only reads is left out.
function Get-OurActions($LogNames, $BackupNames) {
  $iso = [Globalization.CultureInfo]::InvariantCulture; $found = New-Object System.Collections.Generic.List[object]
  foreach ($n in @($LogNames)) {
    if ([string]$n -match '^(.+?)-(\d{8}-\d{6})\.log$' -and $Matches[1] -notin $StartReads) {
      try { $found.Add([pscustomobject]@{ time = [datetime]::ParseExact($Matches[2], 'yyyyMMdd-HHmmss', $iso); name = $Matches[1] }) } catch { } }
  }
  foreach ($n in @($BackupNames)) {
    if ([string]$n -match '^bcd-(\d{8}-\d{6})\.bcd$') { try { $found.Add([pscustomobject]@{ time = [datetime]::ParseExact($Matches[1], 'yyyyMMdd-HHmmss', $iso); name = 'boot-entries' }) } catch { } }
  }
  return $found.ToArray()
}
# What Windows and bc250-sbl.efi noted. A log that cannot be read gives an empty list.
function Read-StartEvents {
  $get = { param($Filter) try { @(Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop) } catch { @() } }
  $ups = @(& $get @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12 } | ForEach-Object { $_.TimeCreated })
  $downs = @(& $get @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 109 } | ForEach-Object { $_.TimeCreated })
  $reasons = @(& $get @{ LogName = 'System'; ProviderName = 'User32'; Id = 1074 } | ForEach-Object {
    [pscustomobject]@{ time = $_.TimeCreated; kind = [string]$_.Properties[4].Value; by = [IO.Path]::GetFileName((([string]$_.Properties[0].Value) -split ' \(')[0]) } })
  $close = @(& $get @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 200 } | ForEach-Object {
    $x = [xml]$_.ToXml(); [pscustomobject]@{ time = $_.TimeCreated; ms = [string]($x.Event.EventData.Data | Where-Object { $_.Name -eq 'ShutdownTime' }).'#text' } })
  $usb = @(& $get @{ LogName = 'Microsoft-Windows-Partition/Diagnostic'; Id = 1006 } | ForEach-Object {
    $x = [xml]$_.ToXml(); $h = @{}; foreach ($n in $x.Event.EventData.Data) { $h[[string]$n.Name] = [string]$n.'#text' }
    if ($h['BusType'] -eq '7') { [pscustomobject]@{ time = $_.TimeCreated; model = ([string]$h['Model']).Trim() } } })
  $sbl = @(); try { Initialize-Firmware; [void][KitFw]::Enable(); $sbl = @(Get-StartLog ([KitFw]::Get('Bc250StartLog', $SblGuid))) } catch { $sbl = @() }
  $logs = @(); try { $logs = @(Get-ChildItem -LiteralPath $LogDir -File -ErrorAction Stop | ForEach-Object { $_.Name }) } catch { $logs = @() }
  $copies = @(); try { $copies = @(Get-ChildItem -LiteralPath $BackupRoot -File -ErrorAction Stop | ForEach-Object { $_.Name }) } catch { $copies = @() }
  $ours = @(Get-OurActions $logs $copies)
  [pscustomobject]@{ ups = $ups; downs = $downs; reasons = $reasons; close = $close; usb = $usb; ours = $ours; sbl = $sbl }
}
# Reads the logs, adds the new rows to the file and gives all rows.
function Update-Starts {
  $old = @()
  if ([IO.File]::Exists($StartsFile)) {
    try { $old = @(Import-Csv -LiteralPath $StartsFile) } catch { $old = @() }
  }
  $rows = @(Merge-StartRows $old (Get-StartRows (Read-StartEvents)))
  if ($rows.Count) { try { [void][IO.Directory]::CreateDirectory((Split-Path -Parent $StartsFile)); $rows | Select-Object $StartColumns | Export-Csv -LiteralPath $StartsFile -NoTypeInformation -Encoding UTF8 } catch { } }
  return $rows
}

# ---- the menu ------------------------------------------------------------------------------------------------------
# Each choice that changes something runs this script again in a process of its own, so that a step that stops
# leaves the menu open.
function Show-ResetMenu {
  $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  while ($true) {
    $points = @(Read-Points); $drives = @(Read-BackupDrives)
    Write-Host ''
    Write-Host '  BC-250 reset kit: the settings around a reset of Windows' -ForegroundColor White
    Write-Host ''
    foreach ($l in @(Get-CheckLines $points $drives (Read-WindowsFit))) { Write-Host ('  ' + $l.text) -ForegroundColor $l.color }
    Write-Host ''
    Write-Host ("  S  Save the board$(if ($drives.Count) { " to $($drives[0].letter):\bc250-reset" })") -ForegroundColor $(if ($drives.Count) { 'Gray' } else { 'DarkGray' })
    Write-Host '  X  Reset Windows: Reset this PC with Keep my files' -ForegroundColor $(if ($drives.Count) { 'Gray' } else { 'DarkGray' })
    Write-Host '  T  Show the checklist: the steps and their proof'
    Write-Host '  H  Show whether the board holds: as before, and nothing left of an older install'
    Write-Host '  P  Play three beeps and measure the sound signal'
    Write-Host '  L  List the starts: restarts, power offs and the ones that froze'
    Write-Host '  W  Show the way back'
    Write-Host '  R  Read again'
    Write-Host '  Q  Quit'
    $do = Get-MenuAction ([string](Read-Host '  Choose')) $points $drives
    if ($do.kind -eq 'quit') { return }
    if ($do.kind -eq 'read') { continue }
    if ($do.kind -eq 'way-back') { Get-WayBack | Out-Host; continue }
    if ($do.kind -eq 'steps') { Write-Host ''; foreach ($l in @(Get-StepLines (Get-Steps (Read-Board)))) { Write-Host ('  ' + $l.text) -ForegroundColor $l.color }; continue }
    if ($do.kind -eq 'holds') { Write-Host ''; foreach ($l in @(Get-HoldLines (Get-Holds (Read-Holds)))) { Write-Host ('  ' + $l.text) -ForegroundColor $l.color }; continue }
    if ($do.kind -eq 'sound') { Write-Host ''; Write-Host '  Listen: three seconds of silence, then three beeps.'; foreach ($l in @(Get-SoundLines (Get-SoundTest (Read-SoundTest)))) { Write-Host ('  ' + $l.text) -ForegroundColor $l.color }; continue }
    if ($do.kind -eq 'starts') { Write-Host ''; foreach ($l in @(Get-StartLines (Update-Starts))) { Write-Host ('  ' + $l.text) -ForegroundColor $l.color }; continue }
    if ($do.kind -eq 'message') { Write-Host ''; Write-Host ('  ' + $do.text) -ForegroundColor $do.color; continue }
    Write-Host ('  ' + $do.question)
    if (([string](Read-Host '  Type yes or no')).Trim().ToLower() -ne 'yes') { Write-Host '  nothing was changed'; continue }
    $arguments = @($do.arguments)
    & $shell -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @arguments
    Write-Host "  exit code $LASTEXITCODE"
  }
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
    'reset'    { Invoke-Reset $Value.Trim().ToLower() $Force.IsPresent | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'after-reset' { if (-not $Value -and [IO.File]::Exists((Join-Path $PSScriptRoot 'manifest.json'))) { $Value = $PSScriptRoot }
                 Invoke-AfterReset $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'ssh-off'  { Invoke-SshOff | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'checks'   { $d = @(Read-BackupDrives); $w = Read-WindowsFit; Get-CheckLines @(Read-Points) $d $w | ForEach-Object { $_.text } | Out-Host; if (-not $d.Count -or $w.done -eq $false) { $Failed = $true } }
    'memory-integrity' { Set-MemoryIntegrity $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'drive-encryption' { Set-DriveEncryption $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'repair-screen'    { Set-RepairScreen $Value | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'test-signing'     { Set-TestSigning $Value $Force.IsPresent | ForEach-Object { $Lines.Add([string]$_); $_ | Out-Host } }
    'steps'    { Get-StepLines (Get-Steps (Read-Board)) | ForEach-Object { $_.text } | Out-Host }
    'holds'    { $h = Get-Holds (Read-Holds); foreach ($l in @(Get-HoldLines $h)) { $Lines.Add([string]$l.text); Write-Host $l.text -ForegroundColor $l.color }; if ($h.open -or $h.unread) { $Failed = $true }
                 try { $s = Get-StartSummary (Update-Starts); $Lines.Add(''); $Lines.Add($s); Write-Host ''; Write-Host $s -ForegroundColor DarkGray } catch { } }
    'starts'   { foreach ($l in @(Get-StartLines (Update-Starts))) { Write-Host $l.text -ForegroundColor $l.color } }
    'sound'    { 'Listen: three seconds of silence, then three beeps.' | Out-Host; $t = Get-SoundTest (Read-SoundTest); foreach ($l in @(Get-SoundLines $t)) { $Lines.Add([string]$l.text); Write-Host $l.text -ForegroundColor $l.color }; if ($t.open) { $Failed = $true } }
    'menu'     { Show-ResetMenu }
    'way-back' { Get-WayBack | Out-Host }
    default    { Get-Content -LiteralPath $PSCommandPath -TotalCount 63 | Select-Object -Skip 1 | Out-Host; exit 1 }
  }
} catch { $Lines.Add("STOPPED: $($_.Exception.Message)"); throw }
finally {
  if ($Action -eq 'save' -and $SavedDir) { Write-Lines (Join-Path $SavedDir 'save-log.txt') $Lines.ToArray() }
  elseif ($Action -in 'reset', 'after-reset', 'ssh', 'ssh-off', 'memory-integrity', 'drive-encryption', 'repair-screen', 'test-signing', 'holds', 'sound') { Write-Lines $LogFile $Lines.ToArray() }
}
if ($Failed) { exit 1 }
