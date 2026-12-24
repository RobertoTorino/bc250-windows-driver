# SPDX-License-Identifier: GPL-3.0-or-later
# Checks how board/install.ps1 reads the output of bcdedit, and how it handles the files of the Secure Boot answer, on
# any Windows, without touching the boot configuration or the EFI partition: the file tests run in a folder of
# their own in the temporary folder, which is deleted at the end.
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

# ---- the Secure Boot answer ----------------------------------------------------------------------------------
# A signature list of $n signatures of $size bytes each, as in a .esl file; $fill makes two lists differ.
function New-Esl([int]$n, [int]$size, [byte]$fill = 0) {
  $b = New-Object byte[] (28 + $n * $size)
  [BitConverter]::GetBytes([uint32]$b.Length).CopyTo($b, 16); [BitConverter]::GetBytes([uint32]$size).CopyTo($b, 24)
  if ($b.Length -gt 28) { $b[28] = $fill }
  , $b
}
function Throws([scriptblock]$Do) { try { & $Do | Out-Null; 'no error' } catch { "$($_.Exception.Message)" } }
$one = New-Esl 1 816; $two = New-Esl 2 816
Check 'esl: one signature' (Get-EslCount $one) 1
Check 'esl: two signatures' (Get-EslCount $two) 2
Check 'esl: two lists in one file' (Get-EslCount ([byte[]]($one + $two))) 3
Check 'esl: an empty list before a full one' (Get-EslCount ([byte[]]((New-Esl 0 816) + $one))) 1
Check 'esl: only an empty list' (Get-EslCount (New-Esl 0 816)) 0
Check 'esl: cut short' (Get-EslCount ([byte[]]($one[0..799]))) 0
Check 'esl: bytes after the list' (Get-EslCount ([byte[]]($one + (New-Object byte[] 5)))) 0
Check 'esl: a signature too small to hold its owner' (Get-EslCount (New-Esl 3 16)) 0
Check 'esl: a certificate as text' (Get-EslCount ([Text.Encoding]::ASCII.GetBytes('-----BEGIN CERTIFICATE----- MIIDBTCCAe2gAwIBAgIQ'))) 0
Check 'esl: nothing' (Get-EslCount (New-Object byte[] 0)) 0

Check 'keys: a full set' @(Get-KeyProblems @{ 'pk.esl' = 1; 'kek.esl' = 2; 'db.esl' = 3; 'dbx.esl' = 9 }).Count 0
Check 'keys: without dbx' @(Get-KeyProblems @{ 'pk.esl' = 1; 'kek.esl' = 1; 'db.esl' = 1 }).Count 0
Check 'keys: none' (@(Get-KeyProblems @{}) -join '|') 'pk.esl is missing.|kek.esl is missing.|db.esl is missing.'
Check 'keys: two platform keys' (@(Get-KeyProblems @{ 'pk.esl' = 2; 'kek.esl' = 1; 'db.esl' = 1 }) -join '|') 'pk.esl holds 2 keys: the platform key is one key.'
Check 'keys: a db that is no list' (@(Get-KeyProblems @{ 'pk.esl' = 1; 'kek.esl' = 1; 'db.esl' = 0 }) -join '|') 'db.esl is not a UEFI signature list.'
Check 'keys: a dbx that is no list' (@(Get-KeyProblems @{ 'pk.esl' = 1; 'kek.esl' = 1; 'db.esl' = 1; 'dbx.esl' = 0 }) -join '|') 'dbx.esl is not a UEFI signature list.'

$full = @{ 'pk.esl' = 1; 'kek.esl' = 1; 'db.esl' = 1 }
Check 'answer: all there' @(Get-SecureProblems $true $true $full).Count 0
Check 'answer: no program' (@(Get-SecureProblems $false $false $full) -join '|') 'bc250-sbl.efi is not on the EFI partition: install it first.'
Check 'answer: a program without it' (@(Get-SecureProblems $true $false $full) -join '|') 'The bc250-sbl.efi on the EFI partition has no Secure Boot answer: install a version that has it first.'
Check 'answer: no keys' (@(Get-SecureProblems $true $true @{}) -join '|') "The keys in \EFI\bc250\keys are not complete: pk.esl is missing. kek.esl is missing. db.esl is missing. Run 'keys' first."

$s = ConvertFrom-SecureLine 'state=on once=1'
Check 'outcome: on, once' "$($s.On) $($s.Once) $($s.State)" 'True True on'
$s = ConvertFrom-SecureLine 'state=on once=0'
Check 'outcome: on, every start' "$($s.On) $($s.Once)" 'True False'
$s = ConvertFrom-SecureLine 'state=nokeys once=1'
Check 'outcome: no keys' "$($s.On) $($s.Once) $($s.State)" 'False True nokeys'
Check 'outcome: a state that only starts with on' (ConvertFrom-SecureLine 'state=online once=0').On $false
Check 'outcome: none' (ConvertFrom-SecureLine '').On $false

Check 'policy name: lower case' (Get-PolicyId '{d332a828-849a-45e8-b54c-695cccc5d136}.cip') '{D332A828-849A-45E8-B54C-695CCCC5D136}'
Check 'policy name: no braces' "$(Get-PolicyId 'd332a828-849a-45e8-b54c-695cccc5d136.cip')" ''
Check 'policy name: the file signtool leaves' "$(Get-PolicyId '{D332A828-849A-45E8-B54C-695CCCC5D136}.cip.p7')" ''
Check 'policy name: a path in it' "$(Get-PolicyId '..\{D332A828-849A-45E8-B54C-695CCCC5D136}.cip')" ''

Check 'find bytes: in the middle' (Find-Bytes ([byte[]](1, 2, 1, 2, 3, 4)) ([byte[]](1, 2, 3))) 2
Check 'find bytes: at the end' (Find-Bytes ([byte[]](9, 9, 7, 8)) ([byte[]](7, 8))) 2
Check 'find bytes: not there' (Find-Bytes ([byte[]](1, 2, 3)) ([byte[]](3, 4))) -1
Check 'find bytes: longer than the bytes' (Find-Bytes ([byte[]](1, 2)) ([byte[]](1, 2, 3))) -1

# a signed policy: a sequence that opens with the object identifier of signed data; the rest does not matter here
$signed = [byte[]]((0x30, 0x82, 0x0F, 0xDF, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02, 0xA0, 0x82) + (New-Object byte[] 40))
$plain = [byte[]]((0x08, 0x00, 0x00, 0x00, 0x0E, 0x37, 0x44, 0xA2) + (New-Object byte[] 60))
Check 'signed policy: signed' (Test-SignedPolicy $signed) $true
Check 'signed policy: not signed' (Test-SignedPolicy $plain) $false
Check 'signed policy: the identifier further on only' (Test-SignedPolicy ([byte[]]((0x30, 0x82, 0x0F, 0xDF) + (New-Object byte[] 20) + $signed[4..14] + (New-Object byte[] 20)))) $false
Check 'signed policy: nothing' (Test-SignedPolicy (New-Object byte[] 0)) $false

# ---- the files, in a folder that stands in for the EFI partition ---------------------------------------------
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('bc250-sbl-test-' + [guid]::NewGuid().ToString('N'))
try {
  $root = Join-Path $tmp 'esp'; $from = Join-Path $tmp 'from'; $keep = Join-Path $tmp 'keep'; $win = Join-Path $tmp 'windows'
  New-Item -ItemType Directory -Force "$root\EFI\bc250", $from, $win | Out-Null
  $on = ConvertFrom-SecureLine 'state=on once=1'; $off = ConvertFrom-SecureLine 'state=nokeys once=1'
  $with = [byte[]]((New-Object byte[] 301) + [Text.Encoding]::Unicode.GetBytes('\EFI\bc250\secure.on') + (New-Object byte[] 50))    # at an odd place

  Check 'files: an empty partition' (Get-SecureFiles $root).Program $false
  Check 'switch: no program' (Throws { Set-SecureSwitch $root 'once' $null }) 'bc250-sbl.efi is not on the EFI partition: install it first. Nothing changed.'
  [IO.File]::WriteAllBytes("$root\EFI\bc250\bc250-sbl.efi", (New-Object byte[] 400))
  Check 'switch: a program without the answer' ((Throws { Set-SecureSwitch $root 'once' $null }) -like 'The bc250-sbl.efi on the EFI partition has no Secure Boot answer*Nothing changed.') $true
  [IO.File]::WriteAllBytes("$root\EFI\bc250\bc250-sbl.efi", $with)
  Check 'files: the program has the answer' (Get-SecureFiles $root).Knows $true
  Check 'switch: no keys' ((Throws { Set-SecureSwitch $root 'once' $null }) -like "The keys in \EFI\bc250\keys are not complete*Run 'keys' first. Nothing changed.") $true
  Check 'switch: nothing was made' (Test-Path "$root\EFI\bc250\secure.once") $false

  [IO.File]::WriteAllBytes("$from\pk.esl", (New-Esl 1 816 1)); [IO.File]::WriteAllBytes("$from\db.esl", (New-Esl 2 816 3))
  Check 'keys: a set without kek' ((Throws { Set-Keys $root $from $keep }) -like '*cannot be used: kek.esl is missing. Nothing changed.') $true
  Check 'keys: nothing was made' (Test-Path "$root\EFI\bc250\keys") $false
  Check 'keys: no such folder' ((Throws { Set-Keys $root (Join-Path $tmp 'nowhere') $keep }) -like 'the folder * is missing. Nothing changed.') $true
  [IO.File]::WriteAllBytes("$from\kek.esl", (New-Esl 1 816 2)); [IO.File]::WriteAllBytes("$from\dbx.esl", (New-Esl 4 48 4))
  $out = @(Set-Keys $root $from $keep)
  Check 'keys: four lines for four files' $out.Count 4
  Check 'keys: the line of db' ($out[2] -like '\EFI\bc250\keys\db.esl: 2 signature(s), *') $true
  Check 'keys: the same bytes' ((Get-Hash "$root\EFI\bc250\keys\dbx.esl") -eq (Get-Hash "$from\dbx.esl")) $true
  $c = (Get-SecureFiles $root).Counts
  Check 'keys: read back' "$($c['pk.esl']) $($c['kek.esl']) $($c['db.esl']) $($c['dbx.esl'])" '1 1 2 4'
  Check 'keys: nothing kept at the first time' (Test-Path $keep) $false

  Check 'switch: once' @(Set-SecureSwitch $root 'once' $null)[0] '\EFI\bc250\secure.once is there'
  Check 'switch: once is a file' (Test-Path "$root\EFI\bc250\secure.once" -PathType Leaf) $true
  Check 'switch: on before a start had the answer' ((Throws { Set-SecureSwitch $root 'on' $off }) -like "this start did not have the Secure Boot answer (its outcome: state=nokeys once=1). Run 'secure-once' and restart first*Nothing changed.") $true
  Check 'switch: on without any outcome' ((Throws { Set-SecureSwitch $root 'on' (ConvertFrom-SecureLine '') }) -like '*(its outcome: none)*') $true
  Check 'switch: on was not made' (Test-Path "$root\EFI\bc250\secure.on") $false
  Check 'switch: on after a start with the answer' @(Set-SecureSwitch $root 'on' $on)[0] '\EFI\bc250\secure.on is there'
  $f = Get-SecureFiles $root
  Check 'files: both switches' "$($f.On) $($f.Once)" 'True True'
  Check 'switch: off' (@(Remove-SecureSwitches $root) -join '|') 'deleted \EFI\bc250\secure.on|deleted \EFI\bc250\secure.once'
  Check 'switch: off again' (@(Remove-SecureSwitches $root) -join '|') '\EFI\bc250\secure.on was not there|\EFI\bc250\secure.once was not there'
  Check 'switch: on with -Force' @(Set-SecureSwitch $root 'on' $off -Force)[0] '\EFI\bc250\secure.on is there'
  Remove-SecureSwitches $root | Out-Null

  # a new set: another db, no dbx
  $oldDb = Get-Hash "$from\db.esl"; $oldDbx = Get-Hash "$from\dbx.esl"
  [IO.File]::WriteAllBytes("$from\db.esl", (New-Esl 3 816 7)); Remove-Item "$from\dbx.esl"
  $out = @(Set-Keys $root $from $keep)
  Check 'keys again: the old db is kept' (Get-Hash "$keep\db.esl") $oldDb
  Check 'keys again: the old dbx is kept' (Get-Hash "$keep\dbx.esl") $oldDbx
  Check 'keys again: the dbx is gone' (Test-Path "$root\EFI\bc250\keys\dbx.esl") $false
  Check 'keys again: pk was the same and is not kept' (Test-Path "$keep\pk.esl") $false
  Check 'keys again: the new db' (Get-SecureFiles $root).Counts['db.esl'] 3

  # the policy
  $id = '{D332A828-849A-45E8-B54C-695CCCC5D136}'; $file = Join-Path $from "$id.cip"; $place = "$root\EFI\Microsoft\Boot\CiPolicies\Active\$id.cip"
  Check 'policy: no file' ((Throws { Set-Policy $root $file $keep }) -like "the policy file * is missing. Nothing changed.") $true
  [IO.File]::WriteAllBytes($file, $plain)
  Check 'policy: not signed' ((Throws { Set-Policy $root $file $keep }) -like '* is not a signed policy.*Nothing changed.') $true
  [IO.File]::WriteAllBytes((Join-Path $from 'policy.cip'), $signed)
  Check 'policy: not named after its identifier' ((Throws { Set-Policy $root (Join-Path $from 'policy.cip') $keep }) -like 'the policy file is not named after its identifier*Nothing changed.') $true
  Check 'policy: nothing was made' ((Test-Path "$root\EFI\Microsoft") -or (Test-Path "$root\EFI\bc250\policy.txt")) $false
  [IO.File]::WriteAllBytes($file, $signed)
  Check 'policy: placed' @(Set-Policy $root $file (Join-Path $keep 'p1'))[0] "\EFI\Microsoft\Boot\CiPolicies\Active\$id.cip: $(Get-Hash $file)"
  Check 'policy: the same bytes' (Get-Hash $place) (Get-Hash $file)
  Check 'policy: in the list' (@(Read-PolicyList $root) -join '|') $id
  $first = Get-Hash $file
  [IO.File]::WriteAllBytes($file, [byte[]]($signed + (New-Object byte[] 3)))
  Set-Policy $root $file (Join-Path $keep 'p2') | Out-Null
  Check 'policy again: the old one is kept' (Get-Hash (Join-Path $keep "p2\$id.cip")) $first
  Check 'policy again: once in the list' (@(Read-PolicyList $root) -join '|') $id
  Copy-Item -LiteralPath $place -Destination (Join-Path $win "$id.cip")
  [IO.File]::WriteAllBytes((Join-Path $win '{0283AC0F-FFF1-49AE-ADA1-8A933130CAD6}.cip'), $plain)       # a policy of Windows itself
  $out = @(Remove-Policy $root $win (Join-Path $keep 'p3'))
  Check 'policy remove: three lines' $out.Count 3
  Check 'policy remove: gone from the partition' (Test-Path -LiteralPath $place) $false
  Check 'policy remove: gone from Windows' (Test-Path -LiteralPath (Join-Path $win "$id.cip")) $false
  Check 'policy remove: the policy of Windows itself stays' (Test-Path -LiteralPath (Join-Path $win '{0283AC0F-FFF1-49AE-ADA1-8A933130CAD6}.cip')) $true
  Check 'policy remove: both are kept' "$(Test-Path -LiteralPath (Join-Path $keep "p3\efi\$id.cip")) $(Test-Path -LiteralPath (Join-Path $keep "p3\windows\$id.cip"))" 'True True'
  Check 'policy remove: the list is gone' (Test-Path "$root\EFI\bc250\policy.txt") $false
  Check 'policy remove: nothing left to remove' (@(Remove-Policy $root $win $keep) -join '|') 'this script placed no policy'

  # the keys go
  $out = @(Remove-Keys $root (Join-Path $keep 'k'))
  Check 'keys remove: the folder is gone' (Test-Path "$root\EFI\bc250\keys") $false
  Check 'keys remove: they are kept' (@(Get-ChildItem (Join-Path $keep 'k') | ForEach-Object Name) -join '|') 'db.esl|kek.esl|pk.esl'
  Check 'keys remove: nothing left to remove' (@(Remove-Keys $root $keep) -join '|') 'no keys in \EFI\bc250\keys'
  Check 'files: the program is untouched' (Get-SecureFiles $root).Knows $true

  # the files of the program's former name
  [IO.File]::WriteAllText("$root\EFI\bc250\bc250acpi.efi", 'old'); [IO.File]::WriteAllText("$root\EFI\bc250\bc250acpi-previous.efi", 'older')
  $entries = @(ConvertFrom-Bcd $english); $started = @(ConvertFrom-Bcd ($english -replace 'bc250-sbl-test\.efi', 'BC250ACPI.EFI'))
  Check 'former: both are found, and no entry starts them' (@(Get-Former $root $entries | ForEach-Object { "$($_.Name)=$($_.Used)" }) -join '|') 'bc250acpi.efi=False|bc250acpi-previous.efi=False'
  $out = @(Remove-Former $root $started (Join-Path $keep 'f1'))
  Check 'former: a file that a boot entry starts stays' "$(Test-Path "$root\EFI\bc250\bc250acpi.efi") $(Test-Path "$root\EFI\bc250\bc250acpi-previous.efi")" 'True False'
  Check 'former: it says why' $out[0] '\EFI\bc250\bc250acpi.efi stays: a boot entry still starts it'
  Check 'former: the deleted one is kept' ([IO.File]::ReadAllText((Join-Path $keep 'f1\bc250acpi-previous.efi'))) 'older'
  $out = @(Remove-Former $root $entries (Join-Path $keep 'f2'))
  Check 'former: without the entry it goes too' (Test-Path "$root\EFI\bc250\bc250acpi.efi") $false
  Check 'former: it says where the copy is' ($out[0] -like 'deleted \EFI\bc250\bc250acpi.efi (kept in *') $true
  Check 'former: the program of today stays' (Test-Path "$root\EFI\bc250\bc250-sbl.efi") $true
  Check 'former: nothing left' (@(Remove-Former $root $entries $keep) -join '|') 'no file of the former name bc250acpi in \EFI\bc250'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

if ($fail) { "$fail FAILED"; exit 1 } else { 'ALL OK' }
