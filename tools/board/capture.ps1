# SPDX-License-Identifier: GPL-3.0-or-later
# Saves what the board says about its start, its Secure Boot state, its code integrity policies and its GPU driver,
# in a folder of its own. Run it before and after each step of a test on the board. The folders then show what a
# step changed, also when the step failed. It changes nothing on the board: it only writes its own folder.
#
#   powershell -ExecutionPolicy Bypass -File capture.ps1 <name> [-Hours <n>] [-Folder <folder>] [-Reset]
#       writes the folder <time>-<name> in C:\bc250\capture, or in the folder that -Folder names.
#       -Hours says how far back the event logs are read, 24 by default.
#       -Reset also copies the logs that Reset this PC leaves behind.
#
# A reading that fails is written down with its reason, and the capture goes on. The file summary.txt holds the
# main readings and the list of what was not read. capture.json lists every file.
# Run it in an administrator PowerShell: without it most readings fail. A capture holds names and settings of the
# board, so read it before you share it. Windows PowerShell 5.1.
param([Parameter(Position = 0, Mandatory = $true)][string]$Name, [int]$Hours = 24, [string]$Folder = 'C:\bc250\capture', [switch]$Reset)
$ErrorActionPreference = 'Stop'
if ($Name -notmatch '\A[A-Za-z0-9_-]+\z') { throw 'a name holds only letters, digits, - and _' }
if ($Hours -lt 1) { throw '-Hours is 1 or more' }
# Started from PowerShell 7, Windows PowerShell gets its module folders, and then misses its own commands.
$env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')

$Started = Get-Date
$Since = $Started.AddHours(-$Hours)
$Dir = Join-Path $Folder ($Started.ToString('yyyyMMdd-HHmmss') + "-$Name")
[void][IO.Directory]::CreateDirectory($Dir)
$Utf8 = New-Object Text.UTF8Encoding $false
$NotRead = New-Object System.Collections.Generic.List[string]
$Facts = New-Object System.Collections.Generic.List[string]
$Sys32 = Join-Path $env:SystemRoot 'System32'
$Cli = Join-Path $env:ProgramFiles 'amdgpu-wddm\tools\bc250kmd_cli.exe'
$SblGuid = '{bc250acf-1f1e-4c0d-9a51-0b0c250acf01}'
$EfiGlobal = '{8be4df61-93ca-11d2-aa0d-00e098032b8c}'
$EfiSecurity = '{d719b2cb-3d3a-4596-a3bc-dad00e67656f}'

function Fact([string]$Text) { $Facts.Add($Text); Write-Output "  $Text" | Out-Host }
# One reading in one file. What the block returns is the file's text. An error is the file's text too.
function Save([string]$File, [scriptblock]$Read) {
  try { $text = (@(& $Read) | Out-String -Width 400) }
  catch { $text = "NOT READ: $($_.Exception.Message)"; $NotRead.Add($File + ': ' + $_.Exception.Message) }
  [IO.File]::WriteAllText((Join-Path $Dir $File), $text, $Utf8)
}
# The same for a short reading that goes into the summary: its text, or the reason it was not read.
function Read-Short([string]$What, [scriptblock]$Read) {
  try { return [string](& $Read) } catch { $NotRead.Add($What + ': ' + $_.Exception.Message); return "not read ($($_.Exception.Message))" }
}
function Invoke-Tool([string]$File, [string[]]$Arguments = @()) {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = @(& $File @Arguments 2>&1 | ForEach-Object { "$_" }); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $old }
  if ($code -ne 0) { $out += "(exit code $code)" }
  return $out
}
function Get-Sha256([string]$Path) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $s = [IO.File]::OpenRead($Path); try { return ([BitConverter]::ToString($sha.ComputeHash($s)) -replace '-', '') } finally { $s.Dispose() } } finally { $sha.Dispose() }
}

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class CaptureFw {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern uint GetFirmwareEnvironmentVariableW(string name, string guid, byte[] buf, uint size);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValueW(string sys, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TP { public uint Count; public long Luid; public uint Attr; }
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TP tp, uint len, IntPtr prev, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  public static int Enable() { IntPtr t; if (!OpenProcessToken(GetCurrentProcess(), 0x28, out t)) return Marshal.GetLastWin32Error();
    TP tp = new TP(); tp.Count = 1; tp.Attr = 2; if (!LookupPrivilegeValueW(null, "SeSystemEnvironmentPrivilege", out tp.Luid)) return Marshal.GetLastWin32Error();
    AdjustTokenPrivileges(t, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero); return Marshal.GetLastWin32Error(); }
  // The variable's bytes, or null with the Windows error in Error. Error 203 says that the variable does not exist.
  public static int Error;
  public static byte[] Get(string name, string guid) { byte[] b = new byte[65536]; uint n = GetFirmwareEnvironmentVariableW(name, guid, b, (uint)b.Length);
    if (n == 0) { Error = Marshal.GetLastWin32Error(); return null; } Error = 0; byte[] r = new byte[n]; Array.Copy(b, r, n); return r; }
}
'@

# A firmware variable as one line: its size, its first bytes, and its text when it is text.
function Format-Variable([string]$VarName, [string]$Guid) {
  $b = [CaptureFw]::Get($VarName, $Guid)
  if ($null -eq $b) { return "$VarName = not there (Windows error $([CaptureFw]::Error))" }
  $hex = ([BitConverter]::ToString($b, 0, [Math]::Min($b.Length, 32)) -replace '-', ' ')
  $text = ''
  $ascii = @($b | Where-Object { ($_ -lt 32 -or $_ -gt 126) -and $_ -ne 0 }).Count -eq 0
  if ($ascii -and $b.Length -gt 3) {
    $wide = ($b.Length % 2 -eq 0) -and (@($(for ($i = 1; $i -lt $b.Length; $i += 2) { $b[$i] }) | Where-Object { $_ -ne 0 }).Count -eq 0)
    $text = $(if ($wide) { [Text.Encoding]::Unicode.GetString($b) } else { [Text.Encoding]::ASCII.GetString($b) }).Trim([char]0)
  }
  return "$VarName = $($b.Length) bytes: $hex$(if ($b.Length -gt 32) { ' ...' })$(if ($text) { "  [$text]" })"
}

"capture '$Name' in $Dir" | Out-Host
$admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Fact "time: $($Started.ToString('dd-MM-yyyy HH:mm:ss')), administrator: $(if ($admin) { 'yes' } else { 'NO, most readings fail' })"
Fact ('board: ' + (Read-Short 'board' { $c = Get-CimInstance Win32_ComputerSystem; "$($c.Manufacturer) $($c.Model), BIOS $((Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion)" }))
Fact ('Windows: ' + (Read-Short 'Windows' { $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; "$($v.EditionID) build $($v.CurrentBuild).$($v.UBR)" }))
Fact ('started: ' + (Read-Short 'start time' { (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('dd-MM-yyyy HH:mm:ss') }))

# ---- the start: test signing, Secure Boot, the firmware's variables ---------------------------------------------
$options = Read-Short 'start options' { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions).SystemStartOptions }
Fact "start options: $options"
Fact "test signing in this start: $(if ($options -match 'TESTSIGNING') { 'on' } else { 'off' })"
Fact ('Secure Boot, as Windows says: ' + (Read-Short 'Confirm-SecureBootUEFI' { try { [string](Confirm-SecureBootUEFI) } catch { "no answer ($($_.Exception.Message))" } }))
Fact ('Secure Boot, in the registry: ' + (Read-Short 'UEFISecureBootEnabled' { $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State'; if (Test-Path $k) { [string](Get-ItemProperty $k).UEFISecureBootEnabled } else { 'no key' } }))
Fact ('code integrity: ' + (Read-Short 'device guard' { $g = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard; "policy enforcement $($g.CodeIntegrityPolicyEnforcementStatus), user mode $($g.UsermodeCodeIntegrityPolicyEnforcementStatus)" }))
Save 'firmware-variables.txt' {
  $e = [CaptureFw]::Enable()
  if ($e -ne 0) { "the right to read firmware variables was not given (Windows error $e)" }
  foreach ($v in 'SecureBoot', 'SetupMode', 'PK', 'KEK', 'BootCurrent', 'BootOrder', 'BootNext') { Format-Variable $v $EfiGlobal }
  foreach ($v in 'db', 'dbx') { Format-Variable $v $EfiSecurity }
  foreach ($v in 'Bc250AcpiFix', 'Bc250Secure', 'Bc250Gop', 'Bc250CoresGuard', 'Bc250StartLog') { Format-Variable $v $SblGuid }
}
Save 'start-log.txt' {
  [void][CaptureFw]::Enable()
  $b = [CaptureFw]::Get('Bc250StartLog', $SblGuid)
  if ($null -eq $b) { "Bc250StartLog is not there (Windows error $([CaptureFw]::Error))" }
  else { "Bc250StartLog, $($b.Length) bytes, 16 bytes a line:"; for ($i = 0; $i -lt $b.Length; $i += 16) { ([BitConverter]::ToString($b, $i, [Math]::Min(16, $b.Length - $i)) -replace '-', ' ') } }
}
foreach ($v in @(@('Bc250AcpiFix', 'sbl, this start'), @('Bc250Secure', 'sbl, Secure Boot answer'))) {
  Fact ("$($v[1]): " + (Read-Short $v[0] { [void][CaptureFw]::Enable(); Format-Variable $v[0] $SblGuid }))
}
$bcdedit = Join-Path $Sys32 'bcdedit.exe'
Save 'bcdedit-current.txt' { Invoke-Tool $bcdedit @('/enum', '{current}', '/v') }
Save 'bcdedit-firmware.txt' { Invoke-Tool $bcdedit @('/enum', 'firmware', '/v') }
Save 'bcdedit-all.txt' { Invoke-Tool $bcdedit @('/enum', 'all', '/v') }

# ---- the code integrity policies --------------------------------------------------------------------------------
$citool = Join-Path $Sys32 'CiTool.exe'
Save 'citool-policies.txt' { if (Test-Path -LiteralPath $citool) { Invoke-Tool $citool @('-lp', '-json') } else { throw 'CiTool.exe is not on this Windows' } }
# The EFI partition is read by its volume name, so it gets no drive letter.
Save 'policy-and-efi-files.txt' {
  $roots = @((Join-Path $Sys32 'CodeIntegrity\CiPolicies'), (Join-Path $Sys32 'CodeIntegrity\SiPolicy.p7b'))
  $esp = @(Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } | Select-Object -First 1 |
    ForEach-Object { $_.AccessPaths } | Where-Object { $_ -like '\\?\Volume*' })
  if ($esp.Count) { "EFI partition: $($esp[0])"; foreach ($p in 'EFI\bc250', 'EFI\Microsoft\Boot\CiPolicies', 'EFI\Microsoft\Boot\bootmgfw.efi', 'EFI\Boot\bootx64.efi') { $roots += ($esp[0] + $p) } }
  else { 'EFI partition: not found' }
  foreach ($r in $roots) {
    if ([IO.File]::Exists($r)) { $files = @($r) }
    elseif ([IO.Directory]::Exists($r)) { $files = @([IO.Directory]::GetFiles($r, '*', [IO.SearchOption]::AllDirectories) | Sort-Object) }
    else { "$r  (not there)"; continue }
    if (-not $files.Count) { "$r  (empty)" }
    foreach ($f in $files) { $i = New-Object IO.FileInfo $f; "$f  $($i.Length) bytes  $($i.LastWriteTime.ToString('dd-MM-yyyy HH:mm:ss'))  $(Get-Sha256 $f)" }
  }
}

# ---- Windows' own logs ------------------------------------------------------------------------------------------
$wevtutil = Join-Path $Sys32 'wevtutil.exe'
$span = "*[System[TimeCreated[timediff(@SystemTime) <= $([int64]$Hours * 3600000)]]]"
foreach ($log in @(@('codeintegrity', 'Microsoft-Windows-CodeIntegrity/Operational', @(1, 2, 3, 4, 5)), @('system', 'System', @(1, 2, 3)),
                   @('kernel-boot', 'Microsoft-Windows-Kernel-Boot/Operational', @(1, 2, 3, 4, 5)))) {
  Save "events-$($log[0]).txt" {
    $e = @(Get-WinEvent -FilterHashtable @{ LogName = $log[1]; StartTime = $Since; Level = $log[2] } -ErrorAction SilentlyContinue)
    "$($e.Count) events of $($log[1]) in the last $Hours hours, newest first"
    $e | ForEach-Object { "$($_.TimeCreated.ToString('dd-MM HH:mm:ss')) level $($_.Level) $($_.ProviderName) $($_.Id) $($_.Message -replace '\s+', ' ')" }
  }
  Save "events-$($log[0])-export.txt" { Invoke-Tool $wevtutil @('epl', $log[1], (Join-Path $Dir "events-$($log[0]).evtx"), "/q:$span", '/ow:true'); 'exported' }
}

# ---- the GPU driver ---------------------------------------------------------------------------------------------
Save 'display.txt' {
  Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceClass -eq 'DISPLAY' } | ForEach-Object { "device: $($_.DeviceName) | driver $($_.DriverVersion) | $($_.InfName) | $($_.DriverProviderName)" }
  Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | ForEach-Object { "status: $($_.FriendlyName) | $($_.Status) | $($_.Problem) | $($_.InstanceId)" }
  Get-CimInstance Win32_VideoController | ForEach-Object { "picture: $($_.Name) $($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution) at $($_.CurrentRefreshRate) Hz" }
  $s = Get-CimInstance Win32_SystemDriver -Filter "Name='bc250kmd'"
  if (-not $s) { 'service bc250kmd: not there' }
  else {
    "service bc250kmd: $($s.State), start mode $($s.StartMode), $($s.PathName)"
    $f = ($s.PathName -replace '\A\\\?\?\\', '')
    if ($f -like '\SystemRoot\*') { $f = Join-Path $env:SystemRoot $f.Substring(12) }
    if (Test-Path -LiteralPath $f) { $sig = Get-AuthenticodeSignature -LiteralPath $f; "file: $f  SHA-256 $(Get-Sha256 $f)  signature $($sig.Status) by $($sig.SignerCertificate.Subject) $($sig.SignerCertificate.Thumbprint)" }
  }
}
Fact ('GPU: ' + (Read-Short 'GPU' { $d = @(Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceClass -eq 'DISPLAY' }); $s = Get-CimInstance Win32_SystemDriver -Filter "Name='bc250kmd'"
  "$(@($d | ForEach-Object { "$($_.DeviceName) $($_.DriverVersion)" }) -join ', '), service bc250kmd $(if ($s) { $s.State } else { 'not there' })" }))
if (Test-Path -LiteralPath $Cli) {
  foreach ($p in @(@('driver-log.txt', @('log')), @('driver-settings.json', @('state', 'snapshot')), @('driver-dpm.txt', @('dpm')))) { Save $p[0] { Invoke-Tool $Cli $p[1] } }
} else { Fact 'the driver''s own log: not read, bc250kmd_cli.exe is not there' }
Save 'driver-packages.txt' { Invoke-Tool (Join-Path $Sys32 'pnputil.exe') @('/enum-drivers') }
Save 'drivers-running.txt' { Invoke-Tool (Join-Path $Sys32 'driverquery.exe') @('/v', '/fo', 'csv') }
Save 'certificates.txt' {
  foreach ($store in 'Root', 'TrustedPublisher') {
    Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object { $_.Subject -like '*BC-250*' -or $_.Subject -like '*amdgpu*' } | ForEach-Object { "$store  $($_.Thumbprint)  $($_.Subject)  until $($_.NotAfter.ToString('dd-MM-yyyy'))" }
  }
}

# ---- what a reset removes, and what it leaves behind ------------------------------------------------------------
Save 'programs.txt' {
  Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
    Sort-Object DisplayName | ForEach-Object { "$($_.DisplayName) | $($_.DisplayVersion) | $($_.InstallLocation)" }
}
Save 'tasks-and-services.txt' {
  Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | ForEach-Object { "task: $($_.TaskPath)$($_.TaskName) | $($_.State)" }
  Get-CimInstance Win32_Service | Where-Object { $_.PathName -and $_.PathName -notlike '*\Windows\*' } | ForEach-Object { "service: $($_.Name) | $($_.StartMode) | $($_.State) | $($_.PathName)" }
}
if ($Reset) {
  $to = Join-Path $Dir 'reset-logs'
  foreach ($from in (Join-Path $env:SystemDrive '$SysReset\Logs'), (Join-Path $env:SystemRoot 'Logs\PBR'), (Join-Path $env:SystemRoot 'Panther\setupact.log'),
                    (Join-Path $env:SystemRoot 'Panther\setuperr.log'), (Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'), (Join-Path $env:SystemRoot 'Logs\DISM\dism.log')) {
    $tag = ($from.Substring(3) -replace '[\\$:]', '_')
    if (-not (Test-Path -LiteralPath $from)) { Fact "reset logs: $from is not there"; continue }
    try { [void][IO.Directory]::CreateDirectory($to); Copy-Item -LiteralPath $from -Destination (Join-Path $to $tag) -Recurse -Force; Fact "reset logs: copied $from" }
    catch { $NotRead.Add($from + ': ' + $_.Exception.Message) }
  }
}

# ---- the summary ------------------------------------------------------------------------------------------------
if ($NotRead.Count) { Fact "NOT READ, $($NotRead.Count):"; foreach ($n in $NotRead) { Fact "  $n" } } else { Fact 'every reading was read' }
[IO.File]::WriteAllText((Join-Path $Dir 'summary.txt'), (($Facts -join [Environment]::NewLine) + [Environment]::NewLine), $Utf8)
$files = @(Get-ChildItem -LiteralPath $Dir -Recurse -File | ForEach-Object { [pscustomobject]@{ file = $_.FullName.Substring($Dir.Length + 1); bytes = $_.Length } })
$record = [pscustomobject]@{ schema = 1; name = $Name; time = $Started.ToString('o'); hours = $Hours; administrator = $admin; not_read = @($NotRead); files = $files }
[IO.File]::WriteAllText((Join-Path $Dir 'capture.json'), ($record | ConvertTo-Json -Depth 4), $Utf8)
"captured: $Dir, $($files.Count + 1) files, $($NotRead.Count) readings not read" | Out-Host
