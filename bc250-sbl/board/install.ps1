# SPDX-License-Identifier: GPL-3.0-or-later
# Puts bc250-sbl.efi on the EFI partition of a BC-250 that runs Windows and adds a UEFI boot entry that starts it,
# then Windows. Run it in an administrator PowerShell, from the folder that holds bc250-sbl.efi and its .sha256:
#   powershell -ExecutionPolicy Bypass -File install.ps1 test [-Restart]
#       the program goes on the EFI partition as bc250-sbl-test.efi with a boot entry of its own, which is used for
#       the NEXT start only. The boot order stays as it is: switching the board off and on returns to what was there.
#   powershell -ExecutionPolicy Bypass -File install.ps1 persist [-Force]
#       after a start through the test entry: the program becomes bc250-sbl.efi and its entry goes first in the boot
#       order; the test entry and the test file go. It turns on Windows' boot option highestmode when it is off. It
#       refuses when this start did not go through the test entry with the same file and without an error; -Force
#       skips that check.
#   powershell -ExecutionPolicy Bypass -File install.ps1 cores-on | cores-off
#       creates or deletes \EFI\bc250\cores.on, the switch of the 8-core unlock. It counts from the next start.
#   powershell -ExecutionPolicy Bypass -File install.ps1 vram <MB> [-Restart]
#       writes \EFI\bc250\vram.mb, the VRAM split for the next start: 512 to 10240 MB in 16 MB steps. That start
#       deletes the file, writes the split into the CMOS and restarts once. The outcome is in \EFI\bc250\vram.txt.
#   powershell -ExecutionPolicy Bypass -File install.ps1 status
#       shows the boot entries, the boot order, the files on the EFI partition and the start log of the last 16
#       starts. It changes nothing.
#   powershell -ExecutionPolicy Bypass -File install.ps1 remove
#       deletes both entries, its own files in \EFI\bc250, the guard variable of the core unlock and the start
#       log. The folder goes only when nothing else is in it: the GPU driver's installer keeps files there too. It
#       turns highestmode off again when persist turned it on.
# Nothing is written to the BIOS flash: only UEFI boot variables and Windows' boot configuration (through bcdedit), and
# files on the EFI partition. The CMOS is written only by bc250-sbl.efi, after vram. Every action writes what it
# prints, its errors too, to a log in C:\bc250\logs, so it can be read after a restart. Before the first change the boot configuration is exported to C:\bc250\backup.
param([Parameter(Position=0)][string]$Action = '', [Parameter(Position=1)][string]$Value = '', [switch]$Restart, [switch]$Force)
$ErrorActionPreference = 'Stop'
$Label = 'BC-250 ACPI fix'; $TestLabel = 'BC-250 ACPI fix (test)'
$Path = '\EFI\bc250\bc250-sbl.efi'; $TestPath = '\EFI\bc250\bc250-sbl-test.efi'; $HighestMark = '\EFI\bc250\highestmode.set'
# The files of this program and its script in \EFI\bc250. remove deletes these and nothing else.
$Own = @('bc250-sbl.efi', 'bc250-sbl-test.efi', 'bc250-sbl-previous.efi', 'cores.on', 'highestmode.set', 'vram.mb', 'vram.txt')
$Guid = '{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}'; $EfiGlobal = '{8BE4DF61-93CA-11D2-AA0D-00E098032B8C}'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Source = Join-Path $Here 'bc250-sbl.efi'

# ---- reading what bcdedit prints -------------------------------------------------------------------------------
# bcdedit translates its labels ("identifier", "displayorder") with the language of Windows, so nothing here looks
# at a label. A block is the lines between two empty lines; below its line of dashes every line that starts in the
# first column opens an element (label, value) and an indented line adds a value to it. The first element of a
# block is its identifier; in the block of {fwbootmgr} the second one is the boot order.
function ConvertFrom-Bcd { param([string[]]$Lines)
  $blocks = @(); $cur = $null; $inBody = $false
  foreach ($l in ($Lines + '')) {
    if ($l -match '^\s*$') { if ($cur -and $cur.Count) { $blocks += ,$cur }; $cur = $null; $inBody = $false; continue }
    if ($l -match '^-{3,}\s*$') { $cur = New-Object System.Collections.ArrayList; $inBody = $true; continue }
    if (-not $inBody) { continue }
    if ($l -match '^\S+\s+(\S.*?)\s*$') { [void]$cur.Add((New-Object System.Collections.ArrayList (,@($Matches[1])))) }
    elseif ($l -match '^\s+(\S.*?)\s*$' -and $cur.Count) { [void]$cur[$cur.Count - 1].Add($Matches[1]) }
  }
  foreach ($b in $blocks) {
    $first = @($b | ForEach-Object { $_[0] })
    [pscustomobject]@{ Id = $first[0]; First = $first; Elements = $b
                       Path = @($first | Where-Object { $_ -match '^\\EFI\\' })[0] }
  }
}
function Get-BcdOrder { param($Blocks)
  $fw = @($Blocks | Where-Object { $_.Id -eq '{fwbootmgr}' })[0]
  if (-not $fw -or $fw.Elements.Count -lt 2) { return @() }
  $v = @($fw.Elements[1]); if (@($v | Where-Object { $_ -notmatch '^\{.+\}$' }).Count) { return @() }
  $v
}
function Get-BcdNext { param($Blocks)       # the entry of the next start only (bootsequence), or nothing
  $fw = @($Blocks | Where-Object { $_.Id -eq '{fwbootmgr}' })[0]
  if (-not $fw) { return @() }
  for ($i = 2; $i -lt $fw.Elements.Count; $i++) { $v = @($fw.Elements[$i]); if (-not @($v | Where-Object { $_ -notmatch '^\{.+\}$' }).Count) { return $v } }
  @()
}
function Find-BcdEntry { param($Blocks, [string]$Description) @($Blocks | Where-Object { $_.First -contains $Description }) }

# The start log that bc250-sbl.efi keeps in Bc250StartLog (src/bc250_startlog.h): the last 16 starts, oldest first.
# A start that crashed shows the last step it reached. A start that never reached the program has no record, and the
# numbers go on without it: Format-LostRestart finds it by the time.
function Format-StartLog([byte[]]$b) {
  if (-not $b -or $b.Length -ne 392 -or [Text.Encoding]::ASCII.GetString($b, 0, 4) -ne 'B25L' -or $b[4] -ne 1) {
    'start log: none (bc250-sbl.efi before the start log, or no start through it yet)'; return }
  $steps = @{ 1 = 'began, went no further'; 2 = 'cores done, went no further'; 3 = 'restarted the board itself'; 4 = 'started Windows' }
  $names = @('already', 'applied', 'restart', 'guard', 'refused', 'readfail', 'timeout', 'smuerr', 'notset')
  "start log, oldest first (the time is the BIOS clock's):"
  for ($k = 0; $k -lt $b[5]; $k++) {
    $o = 8 + 24 * (($b[6] + 16 - $b[5] + $k) % 16)
    $seq = [BitConverter]::ToUInt32($b, $o); $step = $b[$o + 4]; $v = $b[$o + 5]; $flags = $b[$o + 13]
    $verdict = $(if ($v -eq 0xF0) { 'off' } elseif ($v -eq 0xF1) { 'noboard' } elseif ($v -lt $names.Count) { $names[$v] } else { "0x{0:X2}" -f $v })
    $when = '{0:D4}-{1:D2}-{2:D2} {3:D2}:{4:D2}:{5:D2}' -f [BitConverter]::ToUInt16($b, $o + 14), $b[$o + 16], $b[$o + 17], $b[$o + 18], $b[$o + 19], $b[$o + 20]
    $what = $(if ($steps.ContainsKey([int]$step)) { $steps[[int]$step] } else { "step $step" })
    if ($step -eq 3) { $what += $(if ($flags -band 0x10) { ' (VRAM split)' } elseif ($flags -band 0x08) { ' (core unlock)' } else { '' }) }
    "  #{0,-5} {1}  {2,-36} cores={3} mask=0x{4:X}>0x{5:X} smu=0x{6:X} threads={7} found={8} guard={9}" -f $seq, $when, $what, $verdict,
      [BitConverter]::ToUInt16($b, $o + 6), [BitConverter]::ToUInt16($b, $o + 8), [BitConverter]::ToUInt16($b, $o + 10), $b[$o + 12],
      [int][bool]($flags -band 1), [int][bool]($flags -band 2)
  }
}

# The restarts that hung before bc250-sbl.efi: Windows closed for a restart, and the next start in the log came more than
# two minutes later (a restart that goes well takes about 15 seconds). $Closed holds the times Windows closed for a
# restart, $Started the time of this start, both in Windows' clock. The BIOS clock can run in another time zone, so the
# newest record, which is this start's, gives the difference in quarters of an hour.
function Format-LostRestart([byte[]]$b, [datetime[]]$Closed, [datetime]$Started) {
  if (-not $b -or $b.Length -ne 392 -or $b[4] -ne 1 -or -not $b[5]) { return }
  $starts = @(for ($k = 0; $k -lt $b[5]; $k++) {
    $o = 8 + 24 * (($b[6] + 16 - $b[5] + $k) % 16)
    try { [pscustomobject]@{ Seq = [BitConverter]::ToUInt32($b, $o); Time = New-Object datetime ([BitConverter]::ToUInt16($b, $o + 14)), $b[$o + 16], $b[$o + 17], $b[$o + 18], $b[$o + 19], $b[$o + 20] } } catch { }
  })
  if (-not $starts.Count) { return }
  $minutes = ($starts[-1].Time - $Started).TotalMinutes; $zone = 15 * [Math]::Round($minutes / 15)
  if ([Math]::Abs($minutes - $zone) -gt 2) { "restarts that hung before the program: unknown, this start is not in the start log"; return }
  $iso = [Globalization.CultureInfo]::InvariantCulture
  $lost = @(foreach ($c in ($Closed | Sort-Object)) {
    $at = $c.AddMinutes($zone); if ($at -lt $starts[0].Time) { continue }
    $next = @($starts | Where-Object { $_.Time -ge $at })[0]
    if ($next -and ($next.Time - $at).TotalSeconds -gt 120) {
      "  Windows closed at {0}, the next start was #{1} at {2}" -f $at.ToString('yyyy-MM-dd HH:mm:ss', $iso), $next.Seq, $next.Time.ToString('yyyy-MM-dd HH:mm:ss', $iso) }
  })
  if (-not $lost.Count) { "restarts that hung before the program: none since #$($starts[0].Seq)"; return }
  "restarts that hung before the program, or waited in the BIOS:"; $lost
}

if ($Action -eq 'selftest-parse') { return }          # test/install_test.ps1 loads the functions above and stops here

# ---- the board ---------------------------------------------------------------------------------------------------
function Invoke-Bcd { param([string[]]$a) $o = & bcdedit @a 2>&1; if ($LASTEXITCODE -ne 0) { throw "bcdedit $($a -join ' ') failed: $o" }; $o }
function Get-Firmware { ConvertFrom-Bcd (Invoke-Bcd @('/enum', 'firmware')) }
function Show-Firmware { param($Blocks)
  "boot order:"; Get-BcdOrder $Blocks | ForEach-Object { $id = $_; $b = @($Blocks | Where-Object { $_.Id -eq $id })[0]
    "  $id  " + $(if ($b) { ($b.First | Select-Object -Skip 1 | Where-Object { $_ -notmatch '^\{|^partition=' } | Select-Object -First 2) -join '  ' }) }
  $n = @(Get-BcdNext $Blocks); "next start only: " + $(if ($n.Count) { $n -join ' ' } else { 'not set' })
}

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Bc250Fw {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern uint GetFirmwareEnvironmentVariableW(string name, string guid, byte[] buf, uint size);
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool SetFirmwareEnvironmentVariableW(string name, string guid, IntPtr buf, uint size);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValueW(string sys, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TP { public uint Count; public long Luid; public uint Attr; }
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TP tp, uint len, IntPtr prev, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  public static int Enable() { IntPtr t; if (!OpenProcessToken(GetCurrentProcess(), 0x28, out t)) return Marshal.GetLastWin32Error();
    TP tp = new TP(); tp.Count = 1; tp.Attr = 2; if (!LookupPrivilegeValueW(null, "SeSystemEnvironmentPrivilege", out tp.Luid)) return Marshal.GetLastWin32Error();
    AdjustTokenPrivileges(t, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero); return Marshal.GetLastWin32Error(); }
  public static byte[] Get(string name, string guid) { byte[] b = new byte[4096]; uint n = GetFirmwareEnvironmentVariableW(name, guid, b, (uint)b.Length);
    if (n == 0) return null; byte[] r = new byte[n]; Array.Copy(b, r, n); return r; }
  public static bool Delete(string name, string guid) { return SetFirmwareEnvironmentVariableW(name, guid, IntPtr.Zero, 0); }
}
'@

function Assert-Ready { param([switch]$NeedSource)
  $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'run this in an administrator PowerShell' }
  $secure = $false; try { $secure = [bool](Confirm-SecureBootUEFI) } catch { }
  if ($secure) { throw 'Secure Boot is on: the firmware will not start bc250-sbl.efi, which is not signed. Nothing changed.' }
  if (-not $Force -and (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
    $bl = $null; try { $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive } catch { }
    if ($bl -and "$($bl.ProtectionStatus)" -eq 'On') { throw "BitLocker protects $env:SystemDrive and may ask for the recovery key after a change to the boot path. Suspend it first (Suspend-BitLocker), or pass -Force. Nothing changed." }
  }
  $bb = Get-CimInstance Win32_BaseBoard; "board: $($bb.Manufacturer) $($bb.Product), BIOS $((Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion)"
  if ($NeedSource) {
    if (-not (Test-Path $Source)) { throw "$Source is missing" }
    $sumFile = "$Source.sha256"; if (-not (Test-Path $sumFile)) { throw "$sumFile is missing" }
    # The first line that is no comment: the file opens with its license line.
    $want = ((Get-Content $sumFile | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -First 1) -split '\s+')[0].ToLower()
    $script:SourceHash = (Get-FileHash $Source -Algorithm SHA256).Hash.ToLower()
    if ($script:SourceHash -ne $want) { throw "checksum mismatch: bc250-sbl.efi is $($script:SourceHash), the .sha256 file says $want" }
    "bc250-sbl.efi: $($script:SourceHash), as in the .sha256 file"
  }
}
function Backup-Bcd {
  $d = 'C:\bc250\backup'; New-Item -ItemType Directory -Force $d | Out-Null
  $f = Join-Path $d ("bcd-{0}.bcd" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
  Invoke-Bcd @('/export', $f) | Out-Null
  (Invoke-Bcd @('/enum', 'firmware')) | Set-Content ($f -replace '\.bcd$', '-firmware.txt')
  "backup of the boot configuration: $f"
}
# Runs a script block with the EFI partition mounted; $args[0] is its drive, for example "S:".
function Use-Esp { param([scriptblock]$Do)
  $letter = @('S', 'T', 'U', 'V', 'W', 'R', 'Q') | Where-Object { -not (Test-Path "${_}:\") } | Select-Object -First 1
  if (-not $letter) { throw 'no free drive letter for the EFI partition' }
  $o = & mountvol "${letter}:" /s 2>&1; if ($LASTEXITCODE -ne 0) { throw "mounting the EFI partition failed: $o" }
  try { & $Do "${letter}:" } finally { & mountvol "${letter}:" /d | Out-Null }
}
function Get-Hash { param([string]$f) if (Test-Path $f) { (Get-FileHash $f -Algorithm SHA256).Hash.ToLower() } }
# The one entry with this description, made if it is missing and put LAST in the boot order. Returns its identifier.
function Get-OrNewEntry { param([string]$Description, [string]$EfiPath)
  $fw = @(Get-Firmware); $found = @(Find-BcdEntry $fw $Description)
  foreach ($extra in ($found | Select-Object -Skip 1)) { Write-Host "deleting a second entry '$Description': $($extra.Id)"; Invoke-Bcd @('/delete', $extra.Id) | Out-Null }
  if ($found.Count) {
    if ($found[0].Path -ne $EfiPath) { Invoke-Bcd @('/set', $found[0].Id, 'path', $EfiPath) | Out-Null }
    Write-Host "entry '$Description' exists: $($found[0].Id)"; return $found[0].Id
  }
  $before = @(Get-BcdOrder $fw)
  $out = "$(Invoke-Bcd @('/copy', '{bootmgr}', '/d', $Description))"
  if ($out -notmatch '\{[0-9a-fA-F-]{36}\}') { throw "bcdedit /copy gave no identifier: $out" }
  $new = $Matches[0]
  Invoke-Bcd @('/set', $new, 'path', $EfiPath) | Out-Null
  if ($before.Count) {                                   # some firmware puts a new entry first: old order, new entry last
    Invoke-Bcd (@('/set', '{fwbootmgr}', 'displayorder') + $before + $new) | Out-Null
    $now = @(Get-BcdOrder (Get-Firmware))
    if ($now[0] -ne $before[0]) { throw "the first entry of the boot order changed from $($before[0]) to $($now[0])" }
  }
  Write-Host "entry '$Description' made: $new"; $new
}
# Windows' boot option highestmode lets the boot programs use the largest picture mode the firmware offers. Without it
# the desktop keeps the one size the firmware started. It is read through WMI's BCD classes, as the boolean 0x16000054
# of {globalsettings}, because bcdedit translates its values. A missing element (0xD0000225, not found) is the
# default, off. persist leaves highestmode.set in \EFI\bc250 when it turns the option on, so remove turns off only that.
function Get-HighestMode {
  $st = (Invoke-CimMethod -Namespace root\WMI -ClassName BcdStore -MethodName OpenStore -Arguments @{ File = '' }).Store
  $o = (Invoke-CimMethod -InputObject $st -MethodName OpenObject -Arguments @{ Id = '{7ea2e1ac-2e61-4728-aaa3-896d9d0a9f0e}' }).Object
  try { [bool](Invoke-CimMethod -InputObject $o -MethodName GetElement -Arguments @{ Type = [uint32]0x16000054 }).Element.Boolean }
  catch { if ("$($_.FullyQualifiedErrorId)" -match '0xd0000225') { $false } else { throw } }
}
function Remove-Entries { param([string]$Description)
  foreach ($e in @(Find-BcdEntry (Get-Firmware) $Description)) { "deleting entry '$Description': $($e.Id)"; Invoke-Bcd @('/delete', $e.Id) | Out-Null }
}
function Get-Status {          # what bc250-sbl.efi stored in this start, and through which entry the start went
  [void][Bc250Fw]::Enable()
  $v = [Bc250Fw]::Get('Bc250AcpiFix', $Guid); $cur = [Bc250Fw]::Get('BootCurrent', $EfiGlobal); $desc = $null
  if ($cur) { $b = [Bc250Fw]::Get(('Boot{0:X4}' -f [BitConverter]::ToUInt16($cur, 0)), $EfiGlobal)
    if ($b) { $s = [Text.Encoding]::Unicode.GetString($b, 6, $b.Length - 6); $desc = $s.Substring(0, $s.IndexOf([char]0)) } }
  $p = [Bc250Fw]::Get('Bc250Gop', $Guid)
  [pscustomobject]@{ Line = $(if ($v) { [Text.Encoding]::ASCII.GetString($v) }); Entry = $desc
                     Gop = $(if ($p) { [Text.Encoding]::ASCII.GetString($p) })
                     Guard = [bool][Bc250Fw]::Get('Bc250CoresGuard', $Guid) }
}

# The start log as status shows it.
function Show-StartLog {
  $b = [Bc250Fw]::Get('Bc250StartLog', $Guid); Format-StartLog $b
  # Windows' own log: Kernel-Power 109 is Windows closing, with action 5 for a restart. Kernel-Boot 27 is a start.
  try {
    $boot = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Boot'; Id = 27 } -MaxEvents 1 -ErrorAction Stop
    $closed = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 109 } -MaxEvents 64 -ErrorAction Stop |
      Where-Object { $_.Properties[0].Value -eq 5 } | ForEach-Object { $_.TimeCreated })
    Format-LostRestart $b $closed $boot.TimeCreated
  } catch { "restarts that hung before the program: unknown, Windows' log could not be read" }
}

# The log of one action: PowerShell's transcript, without its header, which names the user and the machine. The
# user's name and folder are replaced in every line. A log that cannot be written changes nothing else.
$LogDir = 'C:\bc250\logs'
function Start-Log {
  try { New-Item -ItemType Directory -Force $LogDir | Out-Null
        $script:LogFile = Join-Path $LogDir ("install-{0}-{1}.log" -f $Action, (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Start-Transcript -Path $script:LogFile -ErrorAction Stop | Out-Null }
  catch { $script:LogFile = $null }
}
function Stop-Log {
  if (-not $script:LogFile) { return }
  try { Stop-Transcript -ErrorAction Stop | Out-Null } catch { }
  try {
    $keep = Get-Content $script:LogFile | Where-Object { $_ -notmatch '^(Username|RunAs User|Machine|Host Application|Process ID|Configuration Name|PSVersion|PSEdition|PSCompatibleVersions|BuildVersion|CLRVersion|WSManStackVersion|PSRemotingProtocolVersion|SerializationVersion|OS):' }
    $name = '(?<![\w])' + [regex]::Escape($env:USERNAME) + '(?![\w])'      # a whole word: "Admin", never "Administrator"
    $keep = $keep | ForEach-Object { [regex]::Replace($_.Replace($env:USERPROFILE, '%USERPROFILE%'), $name, '<user>') }
    Set-Content $script:LogFile $keep
  } catch { }
}

if ($Action -in 'test', 'persist', 'vram', 'cores-on', 'cores-off', 'status', 'remove') { Start-Log }
try {
switch ($Action) {
'test' {
  Assert-Ready -NeedSource; Backup-Bcd
  Use-Esp { param($esp)
    New-Item -ItemType Directory -Force "$esp\EFI\bc250" | Out-Null
    Copy-Item $Source "$esp$TestPath" -Force
    if ((Get-Hash "$esp$TestPath") -ne $script:SourceHash) { throw 'the copy on the EFI partition differs from the source' }
    "copied to the EFI partition as $TestPath"
  }
  $id = Get-OrNewEntry $TestLabel $TestPath
  Invoke-Bcd @('/set', '{fwbootmgr}', 'bootsequence', $id) | Out-Null
  $fw = @(Get-Firmware); if (@(Get-BcdNext $fw) -notcontains $id) { throw 'the entry is not set for the next start' }
  Show-Firmware $fw
  "The next start goes through the test entry, once. If it hangs: switch the board off and on."
  "After it: verify.ps1, then 'install.ps1 persist'."
  if ($Restart) { "restarting in 5 seconds"; & shutdown /r /t 5 }
}
'persist' {
  Assert-Ready -NeedSource
  if (-not $Force) {
    $st = Get-Status; $onEsp = Use-Esp { param($esp) Get-Hash "$esp$TestPath" }
    if ($st.Entry -ne $TestLabel) { throw "this start went through '$($st.Entry)', not through the test entry. Run 'test' and restart first, or pass -Force. Nothing changed." }
    if ($onEsp -ne $script:SourceHash) { throw "the test file on the EFI partition is not this bc250-sbl.efi. Run 'test' and restart first, or pass -Force. Nothing changed." }
    if (-not $st.Line -or $st.Line -notmatch 'bc250=1 ' -or $st.Line -notmatch 'err=0x0( |$)') { throw "the status of this start is not clean: '$($st.Line)'. Nothing changed." }
    "this start went through the test entry with this file: $($st.Line)"
  }
  Backup-Bcd
  Use-Esp { param($esp)
    New-Item -ItemType Directory -Force "$esp\EFI\bc250" | Out-Null
    $old = Get-Hash "$esp$Path"
    if ($old -and $old -ne $script:SourceHash) { Copy-Item "$esp$Path" "$esp\EFI\bc250\bc250-sbl-previous.efi" -Force; "the version that was there is kept as \EFI\bc250\bc250-sbl-previous.efi ($old)" }
    Copy-Item $Source "$esp$Path" -Force
    if ((Get-Hash "$esp$Path") -ne $script:SourceHash) { throw 'the copy on the EFI partition differs from the source' }
    "copied to the EFI partition as $Path"
  }
  $id = Get-OrNewEntry $Label $Path
  Invoke-Bcd @('/set', '{fwbootmgr}', 'displayorder', $id, '/addfirst') | Out-Null
  $fw = @(Get-Firmware); if (@(Get-BcdOrder $fw)[0] -ne $id) { throw 'the entry is not first in the boot order' }
  Remove-Entries $TestLabel
  Use-Esp { param($esp) if (Test-Path "$esp$TestPath") { Remove-Item "$esp$TestPath" -Force } }
  if (Get-HighestMode) { 'the boot option highestmode is on already' }
  else { Invoke-Bcd @('/set', '{globalsettings}', 'highestmode', 'on') | Out-Null
    if (-not (Get-HighestMode)) { throw 'the boot option highestmode did not turn on' }
    Use-Esp { param($esp) New-Item -ItemType File -Force "$esp$HighestMark" | Out-Null }
    'turned on the boot option highestmode: from the next start the boot programs use the largest picture mode of the firmware' }
  Show-Firmware (Get-Firmware)
  "Every start now goes through '$Label'. To undo: install.ps1 remove."
}
'cores-on' {
  Assert-Ready
  Use-Esp { param($esp)
    if (-not (Test-Path "$esp$Path") -and -not (Test-Path "$esp$TestPath")) { throw 'bc250-sbl.efi is not on the EFI partition: install it first' }
    New-Item -ItemType File -Force "$esp\EFI\bc250\cores.on" | Out-Null }
  "cores.on is there. The next start through bc250-sbl.efi (0.2.0 or later) unlocks the two cores and restarts once by itself."
}
'cores-off' {
  Assert-Ready
  Use-Esp { param($esp) if (Test-Path "$esp\EFI\bc250\cores.on") { Remove-Item "$esp\EFI\bc250\cores.on" -Force } }
  "cores.on is gone. The unlock is no longer sent; the two cores stay on until the board has been without power."
}
'vram' {
  Assert-Ready
  $mb = 0
  if (-not [int]::TryParse($Value, [ref]$mb) -or $mb % 16 -or $mb -lt 512 -or $mb -gt 10240) { throw "give the split in MB: 512 to 10240, in 16 MB steps. Nothing changed." }
  Use-Esp { param($esp)
    $knows = @("$esp$Path", "$esp$TestPath" | Where-Object { (Test-Path $_) -and [Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($_)).Contains('vram.mb') })
    if (-not $knows.Count) { throw 'no bc250-sbl.efi on the EFI partition sets the VRAM split: install a version that does first. Nothing changed.' }
    [IO.File]::WriteAllText("$esp\EFI\bc250\vram.mb", "$mb") }
  "vram.mb asks for $mb MB. The next start through bc250-sbl.efi writes it into the CMOS and restarts once by itself."
  "After it: install.ps1 status shows the split and the outcome."
  if ($Restart) { "restarting in 5 seconds"; & shutdown /r /t 5 }
}
'status' {
  Assert-Ready
  Show-Firmware (Get-Firmware)
  "EFI partition, \EFI\bc250:"
  Use-Esp { param($esp) if (Test-Path "$esp\EFI\bc250") { Get-ChildItem "$esp\EFI\bc250" | ForEach-Object { "  {0,-26} {1,7}  {2}" -f $_.Name, $_.Length, (Get-Hash $_.FullName) } } else { '  (no such folder)' } }
  $st = Get-Status
  "this start went through: $($st.Entry)"
  "status of this start: " + $(if ($st.Line) { $st.Line } else { 'none: it did not go through bc250-sbl.efi' })
  "core unlock guard: " + $(if ($st.Guard) { 'SET' } else { 'not set' })
  Show-StartLog
  "picture sizes the firmware offers: " + $(if ($st.Gop) { $st.Gop } else { 'not recorded (bc250-sbl.efi 0.2.1 and later)' })
  "boot option highestmode: " + $(if (Get-HighestMode) { 'on' } else { 'off' })
  "VRAM split in the CMOS at this start: " + $(if ($st.Line -match ' uma=(\d+)' -and $Matches[1] -ne '0') { "$($Matches[1]) MB" } else { 'unknown, this start went through an older bc250-sbl.efi or none' })
  Use-Esp { param($esp)
    if (Test-Path "$esp\EFI\bc250\vram.mb") { "VRAM split asked for the next start: $((Get-Content "$esp\EFI\bc250\vram.mb" -Raw).Trim()) MB" }
    if (Test-Path "$esp\EFI\bc250\vram.txt") { "last VRAM split request: $((Get-Content "$esp\EFI\bc250\vram.txt" -Raw).Trim())" } }
}
'remove' {
  Assert-Ready; Backup-Bcd
  Remove-Entries $TestLabel; Remove-Entries $Label
  if (Use-Esp { param($esp) Test-Path "$esp$HighestMark" }) {
    Invoke-Bcd @('/deletevalue', '{globalsettings}', 'highestmode') | Out-Null; 'turned off the boot option highestmode, which persist had turned on' }
  Use-Esp { param($esp) $dir = "$esp\EFI\bc250"
    if (Test-Path $dir) {
      foreach ($f in $Own) { if (Test-Path "$dir\$f") { Remove-Item "$dir\$f" -Force; "deleted \EFI\bc250\$f" } }
      $rest = @(Get-ChildItem $dir -Force)
      if ($rest.Count) { "\EFI\bc250 stays, with files of other programs: " + (($rest | ForEach-Object { $_.Name }) -join ', ') }
      else { Remove-Item $dir -Force; 'deleted the empty folder \EFI\bc250' } } }
  [void][Bc250Fw]::Enable()
  if ([Bc250Fw]::Get('Bc250CoresGuard', $Guid)) { if ([Bc250Fw]::Delete('Bc250CoresGuard', $Guid)) { 'deleted the guard variable' } else { 'the guard variable could not be deleted (it does no harm without the program)' } }
  if ([Bc250Fw]::Get('Bc250StartLog', $Guid)) { if ([Bc250Fw]::Delete('Bc250StartLog', $Guid)) { 'deleted the start log variable' } else { 'the start log variable could not be deleted (it does no harm without the program)' } }
  Show-Firmware (Get-Firmware)
  "The next start is plain Windows: the BIOS's own processor tables, 6 cores after the board has been without power."
}
default { Get-Content $MyInvocation.MyCommand.Path -TotalCount 25 | Select-Object -Skip 1; exit 1 }
}
} finally { Stop-Log }
