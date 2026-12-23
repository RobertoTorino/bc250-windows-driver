# SPDX-License-Identifier: GPL-3.0-or-later
# Read-only check after a boot: did it go through bc250-sbl.efi, and what does Windows make of the CPU power tables?
$ErrorActionPreference='Continue'
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Fw {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] public static extern uint GetFirmwareEnvironmentVariableW(string name, string guid, byte[] buf, uint size);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValueW(string sys, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TP { public uint Count; public long Luid; public uint Attr; }
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TP tp, uint len, IntPtr prev, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  public static int Enable() { IntPtr t; if (!OpenProcessToken(GetCurrentProcess(), 0x28, out t)) return Marshal.GetLastWin32Error();
    TP tp = new TP(); tp.Count = 1; tp.Attr = 2; if (!LookupPrivilegeValueW(null, "SeSystemEnvironmentPrivilege", out tp.Luid)) return Marshal.GetLastWin32Error();
    AdjustTokenPrivileges(t, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero); return Marshal.GetLastWin32Error(); }
  public static byte[] Get(string name, string guid, out int err) { byte[] b = new byte[4096]; uint n = GetFirmwareEnvironmentVariableW(name, guid, b, (uint)b.Length);
    err = Marshal.GetLastWin32Error(); if (n == 0) return null; byte[] r = new byte[n]; Array.Copy(b, r, n); return r; }
}
'@
$G='{8BE4DF61-93CA-11D2-AA0D-00E098032B8C}'; $e=0
"== boot time: $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime)   privilege: $([Fw]::Enable())"
"== boot entry used"
$cur=[Fw]::Get('BootCurrent',$G,[ref]$e); if ($cur) { $id='Boot{0:X4}' -f [BitConverter]::ToUInt16($cur,0); "BootCurrent: $id"
  $b=[Fw]::Get($id,$G,[ref]$e); if ($b) { $len=[BitConverter]::ToUInt16($b,4); $s=[Text.Encoding]::Unicode.GetString($b,6,$b.Length-6); "description: " + $s.Substring(0,$s.IndexOf([char]0)) } } else { "BootCurrent: unreadable (error $e)" }
$o=[Fw]::Get('BootOrder',$G,[ref]$e); if ($o) { "BootOrder:   " + ((0..($o.Length/2-1) | % { '{0:X4}' -f [BitConverter]::ToUInt16($o,2*$_) }) -join ',') }
$n=[Fw]::Get('BootNext',$G,[ref]$e); if ($n) { "BootNext:    {0:X4}" -f [BitConverter]::ToUInt16($n,0) } else { "BootNext:    not set" }
"== status variable"
$v=[Fw]::Get('Bc250AcpiFix','{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}',[ref]$e)
if ($v) { [Text.Encoding]::ASCII.GetString($v) } else { "missing (error $e): this boot did not go through bc250-sbl.efi" }
$g=[Fw]::Get('Bc250CoresGuard','{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}',[ref]$e)
"core unlock guard: " + $(if ($g) { 'SET: a boot restarted the board for the unlock, and no boot of version 0.2.0 or later has found all cores up since. If the cores are missing: delete \EFI\bc250\cores.on and restart once to clear it' } else { 'not set' })
"== picture sizes the firmware offers (bc250-sbl.efi 0.2.1 and later; listed, never set)"
$p=[Fw]::Get('Bc250Gop','{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}',[ref]$e); if ($p) { [Text.Encoding]::ASCII.GetString($p) } else { "not recorded" }
"== ACPI SSDTs Windows loaded"
Get-ChildItem HKLM:\HARDWARE\ACPI -ErrorAction SilentlyContinue | ? { $_.PSChildName -like 'SSD*' } | % { Get-ChildItem $_.PSPath | % { Get-ChildItem $_.PSPath | % { $_.Name -replace '^HKEY_LOCAL_MACHINE\\HARDWARE\\ACPI\\','' } } }
"== processors"
Get-CimInstance Win32_Processor | % { "cores $($_.NumberOfCores), threads $($_.NumberOfLogicalProcessors), nominal $($_.MaxClockSpeed) MHz" }
"== what each processor exposes (newest event 55 per thread, grouped)"
$boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime
# The newest events, one per thread: a filter on the boot time is not safe, see docs/process.md section 10.
$threads=(Get-CimInstance Win32_Processor | measure NumberOfLogicalProcessors -Sum).Sum
$ev=Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Microsoft-Windows-Kernel-Processor-Power';Id=55} -MaxEvents $threads -ErrorAction SilentlyContinue
if ($ev) { $ev | % { (($_.Message -split "`r?`n" | select -Skip 1 | ? { $_.Trim() }) | % Trim) -join ' | ' } | group | % { "$($_.Count) processors: $($_.Name)" } } else { "no event 55 found" }
"== other processor-power and ACPI events of this boot"
Get-WinEvent -FilterHashtable @{LogName='System';StartTime=$boot.AddMinutes(-2)} -ErrorAction SilentlyContinue | ? { ($_.ProviderName -match 'ACPI|Processor-Power|WHEA|Kernel-PEP' -and $_.Id -ne 55) } | group ProviderName,Id,LevelDisplayName | % { "$($_.Count)x $($_.Name): " + (($_.Group[0].Message -split "`r?`n")[0]) }
"== frequency and idle, 5 samples one second apart, machine left alone"
$c='\Processor Information(_Total)\% of Maximum Frequency','\Processor Information(_Total)\% Processor Performance','\Processor Information(_Total)\% C1 Time','\Processor Information(_Total)\% C2 Time','\Processor Information(_Total)\% C3 Time','\Processor Information(_Total)\% Processor Utility'
try { Get-Counter $c -SampleInterval 1 -MaxSamples 5 -ErrorAction Stop | % { ($_.CounterSamples | % { '{0}={1:N1}' -f (($_.Path -split '\\')[-1]), $_.CookedValue }) -join '  ' } } catch { $_.Exception.Message }
"== per-thread % of maximum frequency (one sample)"
try { ((Get-Counter '\Processor Information(*)\% of Maximum Frequency' -ErrorAction Stop).CounterSamples | ? { $_.InstanceName -notmatch 'total' } | sort { [int]($_.InstanceName -split ',')[1] } | % { '{0:N0}' -f $_.CookedValue }) -join ' ' } catch { $_.Exception.Message }
"== devices with problems"
Get-PnpDevice -PresentOnly | ? { $_.Status -ne 'OK' } | % { "$($_.Problem)  $($_.FriendlyName)" }
