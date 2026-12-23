# SPDX-License-Identifier: GPL-3.0-or-later
# Checks how board/install.ps1 reads the output of bcdedit, on any Windows, without touching the boot configuration:
#   powershell -ExecutionPolicy Bypass -File test\install_test.ps1
# The texts below have the shape of "bcdedit /enum firmware" on a BC-250 (identifiers made up): in English, and with
# translated labels, a boot order of one entry and an entry for the next start only.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) '..\board\install.ps1') selftest-parse
$fail = 0
function Check { param([string]$what, $got, $want) if ("$got" -eq "$want") { "  ok   $what" } else { "  FAIL ${what}: got '$got', expected '$want'"; $script:fail++ } }

$english = @'

Firmware Boot Manager
---------------------
identifier              {fwbootmgr}
displayorder            {11111111-0000-0000-0000-000000000001}
                        {bootmgr}
                        {11111111-0000-0000-0000-000000000002}
bootsequence            {11111111-0000-0000-0000-000000000003}
timeout                 1

Windows Boot Manager
--------------------
identifier              {11111111-0000-0000-0000-000000000001}
device                  partition=\Device\HarddiskVolume1
path                    \EFI\bc250\bc250-sbl.efi
description             BC-250 ACPI fix
locale                  en-US
inherit                 {globalsettings}
default                 {current}
displayorder            {current}
timeout                 30

Windows Boot Manager
--------------------
identifier              {11111111-0000-0000-0000-000000000003}
device                  partition=\Device\HarddiskVolume1
path                    \EFI\bc250\bc250-sbl-test.efi
description             BC-250 ACPI fix (test)
locale                  en-US

Windows Boot Manager
--------------------
identifier              {bootmgr}
device                  partition=\Device\HarddiskVolume1
path                    \EFI\MICROSOFT\BOOT\BOOTMGFW.EFI
description             Windows Boot Manager
displayorder            {current}
timeout                 30

Firmware Application (101fffff)
-------------------------------
identifier              {11111111-0000-0000-0000-000000000002}
device                  partition=D:
path                    \EFI\BOOT\BOOTX64.EFI
description             UEFI OS
'@ -split "`r?`n"
$b = @(ConvertFrom-Bcd $english)
Check 'english: blocks' $b.Count 5
Check 'english: order' ((Get-BcdOrder $b) -join ',') '{11111111-0000-0000-0000-000000000001},{bootmgr},{11111111-0000-0000-0000-000000000002}'
Check 'english: next start' ((Get-BcdNext $b) -join ',') '{11111111-0000-0000-0000-000000000003}'
$e = @(Find-BcdEntry $b 'BC-250 ACPI fix')
Check 'english: one entry with the label, not the test entry' $e.Count 1
Check 'english: its identifier' $e[0].Id '{11111111-0000-0000-0000-000000000001}'
Check 'english: its path' $e[0].Path '\EFI\bc250\bc250-sbl.efi'
Check 'english: the test entry' (@(Find-BcdEntry $b 'BC-250 ACPI fix (test)')[0].Id) '{11111111-0000-0000-0000-000000000003}'
Check 'english: no entry of another name' @(Find-BcdEntry $b 'No such entry').Count 0

# translated labels, a boot order of one entry, nothing set for the next start, Windows line ends
$german = "Start-Manager f$([char]0xFC)r Firmware`r`n--------------------------`r`nBezeichner              {fwbootmgr}`r`nAnzeigereihenfolge      {bootmgr}`r`nZeitlimit               1`r`n`r`nWindows-Start-Manager`r`n---------------------`r`nBezeichner              {bootmgr}`r`nGer$([char]0xE4)t                   partition=\Device\HarddiskVolume1`r`nPfad                    \EFI\MICROSOFT\BOOT\BOOTMGFW.EFI`r`nBeschreibung            Windows Boot Manager`r`n" -split "`n"
$b = @(ConvertFrom-Bcd $german)
Check 'translated: blocks' $b.Count 2
Check 'translated: order' ((Get-BcdOrder $b) -join ',') '{bootmgr}'
Check 'translated: next start not set' @(Get-BcdNext $b).Count 0
Check 'translated: path' $b[1].Path '\EFI\MICROSOFT\BOOT\BOOTMGFW.EFI'

# no boot order at all: the second element of {fwbootmgr} is the timeout
$b = @(ConvertFrom-Bcd ("Firmware Boot Manager`n---------------------`nidentifier              {fwbootmgr}`ntimeout                 1" -split "`n"))
Check 'empty order' @(Get-BcdOrder $b).Count 0

# the start log: a crashed start's record keeps its last step, and the order is oldest first across the ring's end
function New-Record([uint32]$seq, [byte]$step, [byte]$verdict, [uint16]$before, [byte]$threads, [byte]$flags, [byte]$minute) {
  $r = New-Object byte[] 24
  [BitConverter]::GetBytes($seq).CopyTo($r, 0); $r[4] = $step; $r[5] = $verdict; [BitConverter]::GetBytes($before).CopyTo($r, 6)
  [BitConverter]::GetBytes([uint16]0x100).CopyTo($r, 8); [BitConverter]::GetBytes([uint16]0x100).CopyTo($r, 10)
  $r[12] = $threads; $r[13] = $flags; [BitConverter]::GetBytes([uint16]2026).CopyTo($r, 14); $r[16] = 12; $r[17] = 11; $r[19] = $minute
  , $r
}
$log = New-Object byte[] 392
[Text.Encoding]::ASCII.GetBytes('B25L').CopyTo($log, 0); $log[4] = 1; $log[5] = 3; $log[6] = 1
(New-Record 40 4 0 0xFF 16 0x04 0).CopyTo($log, 8 + 24 * 14)
(New-Record 41 3 2 0xFF 12 0x0E 1).CopyTo($log, 8 + 24 * 15)
(New-Record 42 4 0 0xFF 16 0x05 7).CopyTo($log, 8 + 24 * 0)
$lines = @(Format-StartLog $log)
Check 'start log: a heading and three records' $lines.Count 4
Check 'start log: oldest first' ($lines[1] -match '^  #40 ') $true
Check 'start log: the restart of the unlock' ($lines[2] -match '#41 +2026-12-11 00:01:00  restarted the board itself \(core unlock\) +cores=restart mask=0xFF>0x100 smu=0x100 threads=12 found=0 guard=1') $true
Check 'start log: the guard found after it' ($lines[3] -match '#42 .* started Windows .* cores=already .* found=1 guard=0') $true
Check 'start log: none of ours' @(Format-StartLog ([Text.Encoding]::ASCII.GetBytes('nothing'))).Count 1

# the restarts that hung before the program: #40 at 00:00, #41 at 00:01, #42 at 00:07 is this start
$now = [datetime]'2026-12-11T00:07:02'
$lost = @(Format-LostRestart $log @([datetime]'2026-12-11T00:00:45', [datetime]'2026-12-11T00:01:30') $now)
Check 'lost restart: a heading and one line' $lost.Count 2
Check 'lost restart: the one that took over two minutes' $lost[1] '  Windows closed at 2026-12-11 00:01:30, the next start was #42 at 2026-12-11 00:07:00'
Check 'lost restart: a BIOS clock one hour ahead' @(Format-LostRestart $log @([datetime]'2026-12-10T23:01:30') $now.AddHours(-1))[1] $lost[1]
Check 'lost restart: none' @(Format-LostRestart $log @([datetime]'2026-12-11T00:00:45') $now) 'restarts that hung before the program: none since #40'
Check 'lost restart: older than the log' @(Format-LostRestart $log @([datetime]'2026-12-10T20:00:00') $now) 'restarts that hung before the program: none since #40'
Check 'lost restart: no restart in Windows log' @(Format-LostRestart $log @() $now) 'restarts that hung before the program: none since #40'
Check 'lost restart: this start is not in the log' @(Format-LostRestart $log @([datetime]'2026-12-11T00:01:30') $now.AddMinutes(6)) 'restarts that hung before the program: unknown, this start is not in the start log'
Check 'lost restart: no start log' @(Format-LostRestart $null @() $now).Count 0

if ($fail) { "$fail FAILED"; exit 1 } else { 'ALL OK' }
