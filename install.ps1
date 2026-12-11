# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Installs and removes the BC-250's GPU driver of bc250-windows-driver. It runs on a BC-250 only, as an
# administrator, from the bundle folder that build.ps1 makes. It never runs upstream's installer or uninstaller.
#
# Parts of this script follow upstream's installer (D-Ogi/amdgpu-wddm, tools\release\installer).
# Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).
# Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.
#
#   powershell -ExecutionPolicy Bypass -File install.ps1 status
#       reads what is on the board. It changes nothing, and writes only its own log.
#   powershell -ExecutionPolicy Bypass -File install.ps1 remove
#       removes every bc250kmd driver package, upstream's or ours, with its service, tasks, policy keys,
#       certificates and the folder C:\Program Files\amdgpu-wddm. The GPU falls back to Microsoft Basic Display
#       Adapter. Restart the board afterward.
#   powershell -ExecutionPolicy Bypass -File install.ps1 install [-NoStateSteps] [-CarryOver]
#       puts the tools and the certificate on the board and stages the driver package. The GPU changes to it at the
#       next restart. -NoStateSteps leaves out the two steps of upstream's state worker. -CarryOver accepts the
#       settings of a removed driver that the state worker finds.
#   powershell -ExecutionPolicy Bypass -File install.ps1 finish
#       after the restart: checks that the GPU runs our driver, then finishes the settings.
#   powershell -ExecutionPolicy Bypass -File install.ps1 repair
#       installs the driver again from nothing, in three parts with a restart between them: remove, install,
#       finish. Each run does the next part. The script never restarts the board itself.
param(
  [Parameter(Position = 0)][ValidateSet('status', 'remove', 'install', 'finish', 'repair', 'menu')][string]$Action = 'status',
  [switch]$NoStateSteps,
  [switch]$CarryOver
)
$ErrorActionPreference = 'Stop'

$Here = $PSScriptRoot
$GpuId = 'PCI\VEN_1002&DEV_13FE'
$AudioId = 'PCI\VEN_1002&DEV_13FF'
$Service = 'bc250kmd'
$ServiceKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$Service"
$StoreKey = "$ServiceKey\SharedState\StateV2"
$SoftwareKey = 'HKLM:\SOFTWARE\amdgpu-wddm'
$SoftwareKeyWow = 'HKLM:\SOFTWARE\WOW6432Node\amdgpu-wddm'
$ClassKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
$GraphicsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
$EnvKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
$RunOnceKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
$ClassesKey = 'HKLM:\SOFTWARE\Classes'
$MftClsid = 'A32438F0-0D79-4CA9-A5BF-9F3C80837253'
$MftCategory = 'F79EAC7D-E545-4387-BDEE-D647D7BDE42A'
$MftName = 'BC-250 H.264 Encoder MFT'
$InstallRoot = Join-Path $env:ProgramFiles 'amdgpu-wddm'
$ToolsDir = Join-Path $InstallRoot 'tools'
$Cli = Join-Path $ToolsDir 'bc250kmd_cli.exe'
$Worker = Join-Path $ToolsDir 'amdgpu-state-installer.exe'
$DataDir = Join-Path $env:ProgramData 'bc250-windows-driver'
$RecordPath = Join-Path $DataDir 'record.json'
$LogPath = Join-Path $DataDir 'install.log'
$RepairPath = Join-Path $DataDir 'repair.json'
$Repairing = $false
$DriverData = $(if ($env:DriverData) { $env:DriverData } else { Join-Path $env:SystemRoot 'System32\drivers\DriverData' })
$StateDir = Join-Path $DriverData 'amdgpu-wddm\StateV2'
$UpstreamState = Join-Path $env:ProgramData 'amdgpu-wddm\installer\state.json'
$Repository = Join-Path $env:windir 'System32\DriverStore\FileRepository'

# ---- output ---------------------------------------------------------------------------------------------------
# A line on the screen is at most this wide, and breaks between words: a console that is narrower than a line cuts
# it in the middle of a word. The log keeps each line whole. Each line starts after a margin, and the width leaves
# a margin on the right in a window of 80 columns.
$Width = 70
$Margin = '    '
function Format-Lines([string]$Text) {
  if ($Text.Length -le $Width) { return ,@($Text) }
  $indent = $Text.Substring(0, $Text.Length - $Text.TrimStart().Length)
  $lines = @(); $line = ''
  # A word that is longer than a line, such as a path, is cut into pieces that fit.
  $room = $Width - $indent.Length - 2
  $words = foreach ($w in ($Text.Trim() -split ' +')) {
    while ($w.Length -gt $room) { $w.Substring(0, $room); $w = $w.Substring($room) }
    $w
  }
  foreach ($word in $words) {
    if (-not $line) { $line = $indent + $word }
    elseif (($line.Length + 1 + $word.Length) -gt $Width) { $lines += $line; $line = $indent + '  ' + $word }
    else { $line += ' ' + $word }
  }
  $lines += $line
  return ,$lines
}
function Write-Log([string]$Text) {
  try {
    if (-not (Test-Path -LiteralPath $DataDir)) { [void][IO.Directory]::CreateDirectory($DataDir) }
    [IO.File]::AppendAllText($LogPath, ((Get-Date).ToString('s') + ' ' + $Text + "`r`n"))
  } catch { }
}
# A line on the screen only: wrapped, after the margin.
function Show([string]$Text) {
  foreach ($l in (Format-Lines $Text)) { Write-Host ($Margin + $l) }
}
function Say([string]$Text) {
  Show $Text
  Write-Log $Text
}
function Step([string]$Text) { Say ''; Say "== $Text" }
# What the person at the board has to do next: black on orange, with an empty line above and below, so that it
# cannot be missed among the steps. A console without color sequences gets its dark yellow.
function Show-Bar([string]$Text) {
  $esc = [char]27
  foreach ($l in (Format-Lines $Text)) {
    $padded = ' ' + $l.PadRight($Width) + ' '
    Write-Host ($Margin.Substring(1)) -NoNewline
    if ($Host.UI.SupportsVirtualTerminal) { Write-Host "$esc[30;48;2;255;140;0m$padded$esc[0m" }
    else { Write-Host $padded -ForegroundColor Black -BackgroundColor DarkYellow }
  }
}
function Say-Next([string]$Text) {
  Write-Host ''
  Show-Bar $Text
  Write-Host ''
  Write-Log $Text
}
# A question that takes the whole word: yes or no. Anything else is asked again.
function Ask-YesNo([string]$Question) {
  Show $Question
  while ($true) {
    $answer = (Read-Host ($Margin + 'Type yes or no')).Trim().ToLower()
    if ($answer -eq 'yes') { return $true }
    if ($answer -eq 'no') { return $false }
    Show "  '$answer' is neither. Type the whole word."
  }
}
function Stop-Here([string]$Text) { Say "STOPPED: $Text"; exit 2 }

# A native program: its output as one text, and its exit code. A line on stderr stays text.
function Invoke-Native([string]$File, [string[]]$Arguments = @()) {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $text = (& $File @Arguments 2>&1 | ForEach-Object { [string]$_ }) -join "`n"; $code = $LASTEXITCODE }
  finally { $ErrorActionPreference = $old }
  return @{ text = $text; code = $code }
}
function Get-Sha256([string]$Path) {
  $s = [IO.File]::OpenRead($Path)
  try { return ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($s)) -replace '-', '') } finally { $s.Dispose() }
}

# ---- readings -------------------------------------------------------------------------------------------------
function Test-Admin {
  $p = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
  return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
# The BC-250's GPU, by the PCI ID the INF matches. Present devices only.
function Get-Gpu { return @(Get-CimInstance Win32_PnPEntity | Where-Object { $_.DeviceID -like "$GpuId*" }) }
function Get-DeviceProperty([string]$InstanceId, [string]$Key) {
  $p = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $Key -ErrorAction SilentlyContinue
  if ($p -and $null -ne $p.Data) { return [string]$p.Data }
  return $null
}
function Get-BootId { return (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o') }
function Test-TestSigning {
  $o = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions -ErrorAction SilentlyContinue).SystemStartOptions
  return ([string]$o -match 'TESTSIGNING')
}
# Every bc250kmd.inf package in the driver store: its published name, and the SHA-256 of its INF.
function Get-StorePackages {
  $rows = @()
  foreach ($p in @(Get-WindowsDriver -Online -ErrorAction Stop)) {
    if ([IO.Path]::GetFileName([string]$p.OriginalFileName) -ine 'bc250kmd.inf') { continue }
    $published = [string]$p.Driver
    if ($published -notmatch '\Aoem[0-9]+\.inf\z') { throw "the driver store names '$published' for a bc250kmd package" }
    $inf = Join-Path (Join-Path $env:windir 'INF') $published
    $sha = $(if (Test-Path -LiteralPath $inf -PathType Leaf) { Get-Sha256 $inf } else { $null })
    $rows += [pscustomobject]@{ published = $published; version = [string]$p.Version; date = [string]$p.Date; inf_sha256 = $sha }
  }
  return $rows
}
function Read-Values([string]$Key) {
  $r = [ordered]@{}
  $item = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
  if ($item) { foreach ($n in $item.GetValueNames()) { $r[$n] = $item.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } }
  return $r
}
function Format-Values($Values) {
  if (-not $Values.Count) { return 'no values' }
  return (@($Values.Keys | ForEach-Object { "$_ = $(@($Values[$_]) -join ' | ')" }) -join '; ')
}
function Get-StateFiles { return @(Get-ChildItem -LiteralPath $StateDir -File -ErrorAction SilentlyContinue) }
# The certificates in the two machine stores that the driver's signature needs: ours, and upstream's.
function Get-Certificates {
  $rows = @()
  foreach ($store in 'Root', 'TrustedPublisher') {
    foreach ($c in @(Get-ChildItem "Cert:\LocalMachine\$store" -ErrorAction SilentlyContinue)) {
      if ($c.Thumbprint -eq $Bundle.certificate_thumbprint -or $c.Subject -like '*BC-250 driver test signing*' -or $c.Subject -like '*amdgpu-wddm*') {
        $rows += [pscustomobject]@{ store = $store; thumbprint = $c.Thumbprint; subject = $c.Subject }
      }
    }
  }
  return $rows
}
function Get-Tasks { return @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'amdgpu-wddm*' }) }
function Get-MachinePath {
  $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($EnvKey, $false)
  try {
    $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    if ($k.GetValueNames() -contains 'Path') { $kind = $k.GetValueKind('Path') }
    return [pscustomobject]@{ value = [string]$k.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames); kind = $kind }
  } finally { $k.Close() }
}
function Set-MachinePath([string]$Value, $Kind) {
  $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($EnvKey, $true)
  try { $k.SetValue('Path', $Value, $Kind) } finally { $k.Close() }
}
# An entry of the machine PATH is ours when it is an ADL folder of a bc250kmd package or lies in the install root.
function Test-OurPathEntry([string]$Entry) {
  $e = $Entry.Trim().TrimEnd('\')
  if (-not $e) { return $false }
  if ($e -match '\\DriverStore\\FileRepository\\bc250kmd\.inf_[A-Za-z0-9_]+\\(wow64\\)?adl\z') { return $true }
  return ($e -ieq $InstallRoot -or $e.StartsWith($InstallRoot + '\', [StringComparison]::OrdinalIgnoreCase))
}
function Get-AudioRows {
  $rows = @()
  foreach ($d in @(Get-CimInstance Win32_PnPEntity | Where-Object { $_.DeviceID -like "$AudioId*" })) {
    $key = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($d.DeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
    $v = $null
    $p = Get-ItemProperty -LiteralPath $key -Name MSISupported -ErrorAction SilentlyContinue
    if ($p -and $null -ne $p.MSISupported) { $v = [int]$p.MSISupported }
    $rows += [pscustomobject]@{ instance = [string]$d.DeviceID; key = $key; value = $v }
  }
  return $rows
}
function Get-MftKeys {
  $t = "$ClassesKey\MediaFoundation\Transforms"
  return [ordered]@{ com = "$ClassesKey\CLSID\{$MftClsid}"; transform = "$t\$MftClsid"; category = "$t\Categories\$MftCategory"
    membership = "$t\Categories\$MftCategory\$MftClsid" }
}
# The values a bc250kmd package wrote into a display adapter's key and that stay when the package goes.
function Get-AdapterLeftovers {
  $rows = @()
  foreach ($k in @(Get-ChildItem -LiteralPath $ClassKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '\A[0-9]{4}\z' })) {
    $path = $k.PSPath
    $v = Read-Values $path
    foreach ($n in 'ProductPackageVersion', 'AmdgpuStateCatalog', 'AmdgpuDriverPackage') { if ($v.Contains($n)) { $rows += [pscustomobject]@{ key = $path; name = $n } } }
    $gl = $false; $glWow = $false
    foreach ($n in 'UserModeDriverName', 'UserModeDriverNameWow', 'VulkanDriverName', 'VulkanDriverNameWow', 'OpenGLDriverName', 'OpenGLDriverNameWow') {
      if ($v.Contains($n) -and ((@($v[$n]) -join '|') -match '\\bc250kmd\.inf_')) {
        $rows += [pscustomobject]@{ key = $path; name = $n }
        if ($n -eq 'OpenGLDriverName') { $gl = $true }
        if ($n -eq 'OpenGLDriverNameWow') { $glWow = $true }
      }
    }
    # The two numbers of an OpenGL registration go with its name value, never alone.
    if ($gl) { foreach ($n in 'OpenGLVersion', 'OpenGLFlags') { if ($v.Contains($n)) { $rows += [pscustomobject]@{ key = $path; name = $n } } } }
    if ($glWow) { foreach ($n in 'OpenGLVersionWow', 'OpenGLFlagsWow') { if ($v.Contains($n)) { $rows += [pscustomobject]@{ key = $path; name = $n } } } }
    foreach ($sub in 'CopyToVmWhenNewer', 'CopyToVmWhenNewerWow64') {
      $sv = Read-Values "$path\$sub"
      if ($sv.Contains('AmdgpuAdl')) { $rows += [pscustomobject]@{ key = "$path\$sub"; name = 'AmdgpuAdl' } }
    }
  }
  return $rows
}
function Read-Record {
  if (-not (Test-Path -LiteralPath $RecordPath)) { return $null }
  return (Get-Content -LiteralPath $RecordPath -Raw | ConvertFrom-Json)
}
function Save-Record($Record) {
  if (-not (Test-Path -LiteralPath $DataDir)) { [void][IO.Directory]::CreateDirectory($DataDir) }
  [IO.File]::WriteAllText($RecordPath, ($Record | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
}
function Set-RecordValue($Record, [string]$Name, $Value) { $Record | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }

# ---- the guards every action passes ---------------------------------------------------------------------------
$bundleFile = Join-Path $Here 'bundle.json'
if (-not (Test-Path -LiteralPath $bundleFile)) { Show "STOPPED: no bundle.json beside this script. Run it from the bundle folder that build.ps1 makes."; exit 2 }
$Bundle = Get-Content -LiteralPath $bundleFile -Raw | ConvertFrom-Json
$gpus = @(Get-Gpu)
if ($gpus.Count -ne 1) {
  Show "STOPPED: this computer has $($gpus.Count) devices with the BC-250's GPU ID $GpuId. This script runs on a BC-250 only."
  exit 2
}
$Gpu = [string]$gpus[0].DeviceID
if ($Gpu -notmatch '\APCI\\[A-Za-z0-9_&\\-]+\z') { Show "STOPPED: the GPU's instance ID '$Gpu' has a form this script does not know."; exit 2 }
if (-not (Test-Admin)) { Show 'STOPPED: run this script as an administrator.'; exit 2 }
Say "---- install.ps1 $Action, bc250-windows-driver $($Bundle.version)"

function Get-Binding {
  $svc = Get-DeviceProperty $Gpu 'DEVPKEY_Device_Service'
  $inf = Get-DeviceProperty $Gpu 'DEVPKEY_Device_DriverInfPath'
  $sha = $null
  if ($inf -match '\Aoem[0-9]+\.inf\z') {
    $p = Join-Path (Join-Path $env:windir 'INF') $inf
    if (Test-Path -LiteralPath $p -PathType Leaf) { $sha = Get-Sha256 $p }
  }
  return [pscustomobject]@{ service = $svc; inf = $inf; inf_sha256 = $sha
    ours = ($svc -ieq $Service -and $sha -and $sha -ieq $Bundle.inf_sha256) }
}

# ---- status ---------------------------------------------------------------------------------------------------
function Show-Status {
  Step 'The GPU'
  $b = Get-Binding
  $dev = Get-PnpDevice -InstanceId $Gpu -ErrorAction SilentlyContinue
  Say "  instance: $Gpu"
  Say "  name: $($dev.FriendlyName); status: $($dev.Status); problem: $($dev.Problem)"
  Say "  service: $(if ($b.service) { $b.service } else { 'none' }); package: $(if ($b.inf) { $b.inf } else { 'none' })"
  Say "  driver version: $(Get-DeviceProperty $Gpu 'DEVPKEY_Device_DriverVersion'); provider: $(Get-DeviceProperty $Gpu 'DEVPKEY_Device_DriverProvider')"
  Say "  the package of this bundle: $(if ($b.ours) { 'yes' } else { 'no' })"

  Step 'Driver packages in the driver store'
  $pk = @(Get-StorePackages)
  if (-not $pk.Count) { Say '  none' }
  foreach ($p in $pk) { Say "  $($p.published): version $($p.version), date $($p.date), $(if ($p.inf_sha256 -ieq $Bundle.inf_sha256) { 'the package of this bundle' } else { 'another package' })" }
  foreach ($d in @(Get-ChildItem -LiteralPath $Repository -Directory -Filter 'bc250kmd.inf_*' -ErrorAction SilentlyContinue)) {
    $s = Join-Path $d.FullName 'bc250kmd.sys'
    $h = $(if (Test-Path -LiteralPath $s) { Get-Sha256 $s } else { 'no bc250kmd.sys' })
    Say "  $($d.Name): bc250kmd.sys $(if ($h -ieq $Bundle.sys_sha256) { 'is the one of this bundle' } else { $h })"
  }

  Step 'The service and its settings'
  if (Test-Path -LiteralPath $ServiceKey) {
    $sv = Read-Values $ServiceKey
    Say "  $ServiceKey exists: ImagePath $($sv['ImagePath']); DeleteFlag $(if ($sv.Contains('DeleteFlag')) { $sv['DeleteFlag'] } else { 'absent' })"
    Say "  Parameters: $(Format-Values (Read-Values "$ServiceKey\Parameters"))"
    if (Test-Path -LiteralPath $StoreKey) {
      $st = Read-Values $StoreKey
      Say "  settings store StateV2: Active $(if ($st.Contains('Active')) { $st['Active'] } else { 'absent' }); Frozen $(if ($st.Contains('Frozen')) { $st['Frozen'] } else { 'absent' }); FrozenBy $(if ($st.Contains('FrozenBy')) { $st['FrozenBy'] } else { 'absent' })"
    } else { Say '  settings store StateV2: absent' }
  } else { Say "  ${ServiceKey}: absent" }
  $files = @(Get-StateFiles)
  Say "  state files in ${StateDir}: $(if ($files.Count) { (@($files | ForEach-Object { "$($_.Name) ($($_.Length) bytes)" }) -join ', ') } else { 'none' })"
  if ((Test-Path -LiteralPath $Cli) -and $b.service -ieq $Service) {
    $r = Invoke-Native $Cli @('state', 'get', 'UnconfirmedStarts')
    Say "  bc250kmd_cli state get UnconfirmedStarts: exit $($r.code): $($r.text)"
  }

  Step 'Windows'
  Say "  test signing in this start: $(if (Test-TestSigning) { 'on' } else { 'off' })"
  try { Say "  Secure Boot: $(if (Confirm-SecureBootUEFI) { 'on' } else { 'off' })" } catch { Say "  Secure Boot: not readable ($($_.Exception.Message))" }
  $sac = [Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CI\Policy', 'VerifiedAndReputablePolicyState', $null)
  Say "  Smart App Control value: $(if ($null -eq $sac) { 'absent' } else { $sac })"
  $g = Read-Values $GraphicsKey
  Say "  TdrDelay: $(if ($g.Contains('TdrDelay')) { $g['TdrDelay'] } else { 'absent' })"
  foreach ($a in @(Get-AudioRows)) { Say "  GPU audio $($a.instance): MSISupported $(if ($null -eq $a.value) { 'absent' } else { $a.value })" }
  foreach ($f in 'System32\vulkan-1.dll', 'SysWOW64\vulkan-1.dll', 'System32\vcruntime140.dll', 'System32\msvcp140.dll') {
    $p = Join-Path $env:windir $f
    Say "  ${f}: $(if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { 'absent' })"
  }

  Step 'Certificates, tasks, keys and files'
  $certs = @(Get-Certificates)
  if (-not $certs.Count) { Say '  certificates: none of ours or upstream''s in Root or TrustedPublisher' }
  foreach ($c in $certs) { Say "  certificate in $($c.store): $($c.thumbprint) $($c.subject)$(if ($c.thumbprint -eq $Bundle.certificate_thumbprint) { ' (this bundle''s)' })" }
  $tasks = @(Get-Tasks)
  Say "  scheduled tasks amdgpu-wddm*: $(if ($tasks.Count) { (@($tasks | ForEach-Object { $_.TaskName }) -join ', ') } else { 'none' })"
  Say "  RunOnce amdgpu-wddm-installer: $(if ((Read-Values $RunOnceKey).Contains('amdgpu-wddm-installer')) { 'present' } else { 'absent' })"
  foreach ($k in "$SoftwareKey\DesktopRouter", "$SoftwareKey\AppRouter", "$SoftwareKey\Release") {
    if (Test-Path -LiteralPath $k) {
      $v = Read-Values $k
      if ($v.Contains('AppliedDefaults')) { $v['AppliedDefaults'] = '(a record)' }
      Say "  ${k}: $(Format-Values $v)"
    } else { Say "  ${k}: absent" }
  }
  Say "  ${SoftwareKeyWow}: $(if (Test-Path -LiteralPath $SoftwareKeyWow) { 'present' } else { 'absent' })"
  $left = @(Get-AdapterLeftovers)
  Say "  values of a bc250kmd package in the display adapter keys: $(if ($left.Count) { (@($left | ForEach-Object { "$(Split-Path $_.key -Leaf)\$($_.name)" }) -join ', ') } else { 'none' })"
  $ours = @((Get-MachinePath).value -split ';' | Where-Object { Test-OurPathEntry $_ })
  Say "  machine PATH entries of the driver: $(if ($ours.Count) { $ours -join ', ' } else { 'none' })"
  $mft = Get-MftKeys
  $mftNow = @(@($mft.com, $mft.transform, $mft.membership) | Where-Object { Test-Path -LiteralPath $_ })
  Say "  H.264 encoder registration: $($mftNow.Count) of 3 keys$(if (Test-Path -LiteralPath "$($mft.com)\InprocServer32") { ', file ' + (Get-Item -LiteralPath "$($mft.com)\InprocServer32").GetValue('') })"
  if (Test-Path -LiteralPath $InstallRoot) { Say "  ${InstallRoot}: $((@(Get-ChildItem -LiteralPath $InstallRoot -Force | ForEach-Object { $_.Name }) -join ', '))" }
  else { Say "  ${InstallRoot}: absent" }
  if (Test-Path -LiteralPath $ToolsDir) { Say "  tools: $((@(Get-ChildItem -LiteralPath $ToolsDir -File | ForEach-Object { $_.Name }) -join ', '))" }
  if (Test-Path -LiteralPath $UpstreamState) {
    try {
      $us = Get-Content -LiteralPath $UpstreamState -Raw | ConvertFrom-Json
      Say "  upstream's installer record: version $($us.package_version), phase $($us.phase), EFI stage $(if ($us.PSObject.Properties['efi_stage'] -and $us.efi_stage) { 'recorded' } else { 'not recorded' })"
    } catch { Say "  upstream's installer record: present, not readable ($($_.Exception.Message))" }
  } else { Say "  upstream's installer record: absent" }
  $rec = Read-Record
  Say "  our record ${RecordPath}: $(if ($rec) { "phase $($rec.phase), state steps $($rec.state_steps)" } else { 'absent' })"
  Say-Next 'Status read. Nothing on the board was changed.'
}

# ---- remove ---------------------------------------------------------------------------------------------------
function Invoke-Remove {
  $rec = Read-Record
  Step 'Scheduled tasks and the RunOnce entry of upstream''s installer'
  foreach ($t in @(Get-Tasks)) {
    try {
      if ($t.State -eq 'Running') { Stop-ScheduledTask -TaskName $t.TaskName }
      Unregister-ScheduledTask -TaskName $t.TaskName -Confirm:$false
      Say "  removed the task '$($t.TaskName)'"
    } catch { Say "  NOT removed: the task '$($t.TaskName)': $($_.Exception.Message)" }
  }
  Remove-ItemProperty -LiteralPath $RunOnceKey -Name 'amdgpu-wddm-installer' -ErrorAction SilentlyContinue

  Step 'What our install changed in Windows'
  # Only a value that our record names goes back. Without a record the values stay and are named here.
  if ($rec -and $rec.PSObject.Properties['tdr_delay'] -and $rec.tdr_delay) {
    $now = (Read-Values $GraphicsKey)['TdrDelay']
    if ($null -ne $now -and [int]$now -eq [int]$rec.tdr_delay.wrote) {
      if ($rec.tdr_delay.present) { Set-ItemProperty -LiteralPath $GraphicsKey -Name TdrDelay -Value ([int]$rec.tdr_delay.previous) -Type DWord; Say "  TdrDelay back to $($rec.tdr_delay.previous)" }
      else { Remove-ItemProperty -LiteralPath $GraphicsKey -Name TdrDelay -ErrorAction SilentlyContinue; Say '  TdrDelay removed, there was none before our install' }
    } else { Say "  TdrDelay kept: it is $now, not the value our install wrote" }
  } else { Say "  TdrDelay kept as it is: $((Read-Values $GraphicsKey)['TdrDelay']) (our record names no change)" }
  $audioNow = @(Get-AudioRows)
  if ($rec -and $rec.PSObject.Properties['audio_msi'] -and @($rec.audio_msi).Count) {
    foreach ($e in @($rec.audio_msi)) {
      $row = @($audioNow | Where-Object { $_.instance -eq $e.instance })
      if (-not $row.Count -or $null -eq $row[0].value -or [int]$row[0].value -ne 1) { Say "  GPU audio $($e.instance): kept, the value is not the one our install wrote"; continue }
      try {
        if ($null -eq $e.previous) { Remove-ItemProperty -LiteralPath $row[0].key -Name MSISupported -ErrorAction Stop; Say "  GPU audio $($e.instance): MSISupported removed" }
        else { Set-ItemProperty -LiteralPath $row[0].key -Name MSISupported -Value ([int]$e.previous) -Type DWord; Say "  GPU audio $($e.instance): MSISupported back to $($e.previous)" }
      } catch { Say "  NOT changed: GPU audio $($e.instance): $($_.Exception.Message)" }
    }
  } else { foreach ($a in $audioNow) { Say "  GPU audio $($a.instance): MSISupported kept as it is: $($a.value) (our record names no change)" } }

  Step 'The H.264 encoder registration'
  $mft = Get-MftKeys
  foreach ($p in @($mft.membership, $mft.transform, $mft.com)) {
    if (-not (Test-Path -LiteralPath $p)) { continue }
    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
    Say "  $(if (Test-Path -LiteralPath $p) { 'NOT removed' } else { 'removed' }): $p"
  }

  # An install of ours that stopped between its two state steps left a pending.bin, which the next driver start
  # would read. The state worker moves it aside. It needs the worker, so it comes before the files go.
  if ($rec -and $rec.state_steps -and $rec.state_phase -eq 'prepared' -and (Test-Path -LiteralPath $Worker)) {
    Step 'The state step of an install that did not finish'
    $n = Invoke-Native $Worker @('abandon', [string]$rec.transaction, [string]$Bundle.product_version, $Gpu)
    Say ("  amdgpu-state-installer abandon: exit $($n.code): " + ($n.text -replace "`n", ' | '))
  }

  Step 'The driver packages'
  $pk = @(Get-StorePackages)
  if (-not $pk.Count) { Say '  no bc250kmd package in the driver store' }
  $restart = $false
  foreach ($p in $pk) {
    Say "  pnputil /delete-driver $($p.published) /uninstall /force"
    $n = Invoke-Native 'pnputil.exe' @('/delete-driver', $p.published, '/uninstall', '/force')
    Say ("    exit $($n.code): " + ($n.text -replace "`n", ' | '))
    if ($n.code -eq 3010) { $restart = $true }
    elseif ($n.code -ne 0) { Stop-Here "the driver package $($p.published) was not removed. The service, the keys and the files are kept. Nothing else was changed after this point." }
  }
  $left = @(Get-StorePackages)
  if ($left.Count) { Stop-Here "driver packages remain: $(@($left | ForEach-Object { $_.published }) -join ', '). Restart the board and run remove again." }
  [void](Invoke-Native 'pnputil.exe' @('/scan-devices'))
  Say "  the GPU now uses the service '$(Get-DeviceProperty $Gpu 'DEVPKEY_Device_Service')'"

  Step 'The service and its settings'
  if (Get-Service -Name $Service -ErrorAction SilentlyContinue) {
    $n = Invoke-Native 'sc.exe' @('delete', $Service)
    Say ("  sc.exe delete ${Service}: exit $($n.code): " + ($n.text -replace "`n", ' | '))
  } else { Say "  no service $Service" }
  Say "  $ServiceKey $(if (Test-Path -LiteralPath $ServiceKey) { 'is still there. Windows removes it at the restart, with the settings store in it.' } else { 'is gone, with the settings store in it' })"

  Step 'Values of the package in the display adapter keys'
  foreach ($v in @(Get-AdapterLeftovers)) {
    try { Remove-ItemProperty -LiteralPath $v.key -Name $v.name -ErrorAction Stop; Say "  removed $(Split-Path $v.key -Leaf)\$($v.name)" }
    catch { Say "  NOT removed: $(Split-Path $v.key -Leaf)\$($v.name): $($_.Exception.Message)" }
  }

  Step 'Policy keys'
  if (-not (Test-Path -LiteralPath $DataDir)) { [void][IO.Directory]::CreateDirectory($DataDir) }
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  foreach ($k in @(@($SoftwareKey, 'software'), @($SoftwareKeyWow, 'software-wow'))) {
    if (-not (Test-Path -LiteralPath $k[0])) { continue }
    $copy = Join-Path $DataDir "$stamp-$($k[1]).reg"
    $n = Invoke-Native 'reg.exe' @('export', ($k[0] -replace '\AHKLM:', 'HKLM'), $copy, '/y')
    if ($n.code -ne 0) { Say "  NOT removed: $($k[0]): the copy to $copy failed: $($n.text)"; continue }
    Remove-Item -LiteralPath $k[0] -Recurse -Force
    Say "  removed $($k[0]), a copy is in $copy"
  }

  Step 'The machine PATH'
  $path = Get-MachinePath
  $keep = @(); $gone = @()
  foreach ($e in ($path.value -split ';')) { if (Test-OurPathEntry $e) { $gone += $e } else { $keep += $e } }
  if ($gone.Count) { Set-MachinePath ($keep -join ';') $path.kind; Say "  removed: $($gone -join ', ')" } else { Say '  no entry of the driver' }

  Step 'Shortcuts and files'
  $shell = New-Object -ComObject WScript.Shell
  $folders = @((Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'), [Environment]::GetFolderPath('CommonDesktopDirectory')) | Where-Object { $_ }
  foreach ($l in @(Get-ChildItem -LiteralPath $folders -Filter '*.lnk' -File -ErrorAction SilentlyContinue)) {
    $target = $null
    try { $target = [string]$shell.CreateShortcut($l.FullName).TargetPath } catch { }
    if ($target -and $target.StartsWith($InstallRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $l.FullName -Force; Say "  removed the shortcut $($l.FullName)" }
  }
  if (Test-Path -LiteralPath $InstallRoot) {
    # A link inside the folder goes as a link, so that nothing outside the folder is deleted through it.
    foreach ($d in @(Get-ChildItem -LiteralPath $InstallRoot -Force -ErrorAction SilentlyContinue)) {
      if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { try { [IO.Directory]::Delete($d.FullName) } catch { Say "  NOT removed: the link $($d.FullName): $($_.Exception.Message)" } }
    }
    try { Remove-Item -LiteralPath $InstallRoot -Recurse -Force -ErrorAction Stop; Say "  removed $InstallRoot" }
    catch { Say "  NOT fully removed: ${InstallRoot}: $($_.Exception.Message). What is left: $((@(Get-ChildItem -LiteralPath $InstallRoot -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 10 | ForEach-Object { $_.FullName }) -join ', '))" }
  } else { Say "  no $InstallRoot" }

  Step 'Certificates'
  foreach ($c in @(Get-Certificates)) {
    try { Get-ChildItem "Cert:\LocalMachine\$($c.store)" | Where-Object { $_.Thumbprint -eq $c.thumbprint } | Remove-Item -Force; Say "  removed from $($c.store): $($c.thumbprint) $($c.subject)" }
    catch { Say "  NOT removed from $($c.store): $($c.thumbprint): $($_.Exception.Message)" }
  }

  if (Test-Path -LiteralPath $RecordPath) { Remove-Item -LiteralPath $RecordPath -Force }
  Step 'What stays'
  Say '  test signing: as it is'
  $files = @(Get-StateFiles)
  Say "  the state files in ${StateDir}: $(if ($files.Count) { (@($files | ForEach-Object { $_.Name }) -join ', ') } else { 'none' })"
  Say "  $(Join-Path $env:ProgramData 'amdgpu-wddm'): $(if (Test-Path -LiteralPath (Join-Path $env:ProgramData 'amdgpu-wddm')) { 'kept, upstream''s installer data' } else { 'absent' })"
  Say '  the per-user data: HKCU\Software\amdgpu-wddm and %LOCALAPPDATA%\amdgpu-wddm'
  Say '  the Vulkan loader and the Visual C++ runtime'
  Say ''
  if (-not $script:Repairing) { Say-Next "Removed. Restart the board now$(if ($restart) { ' (Windows asked for it)' }). The GPU then runs on Microsoft Basic Display Adapter." }
}

# ---- install: before the restart ------------------------------------------------------------------------------
function Test-Bundle {
  foreach ($f in @($Bundle.files)) {
    $p = Join-Path $Here ($f.path -replace '/', '\')
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Stop-Here "the bundle misses $($f.path)" }
    if ((Get-Sha256 $p) -ine $f.sha256) { Stop-Here "$($f.path) is not the file that build.ps1 made" }
  }
  if (@(Get-ChildItem -LiteralPath (Join-Path $Here 'package') -Filter '*.inf' -File).Count -ne 1) { Stop-Here 'the package folder must hold exactly one INF' }
}
function Invoke-Worker([string]$Operation, $Record) {
  $n = Invoke-Native $Worker @($Operation, [string]$Record.transaction, [string]$Bundle.product_version, $Gpu)
  Say ("  amdgpu-state-installer ${Operation}: exit $($n.code): " + ($n.text -replace "`n", ' | '))
  if ($n.code -ne 0) { throw "the state step '$Operation' failed with error $($n.code)" }
  $j = $n.text | ConvertFrom-Json
  if ($j.abi -ne 1 -or $null -eq $j.error -or $j.error -ne 0) { throw "the state step '$Operation' did not report success" }
}
function Invoke-Stage([string]$Directory) {
  if (-not ('Bc250WindowsDriver.DeferredDriver' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace Bc250WindowsDriver {
    public static class DeferredDriver {
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        [DllImport("newdev.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool DiInstallDriverW(IntPtr parent, string directory, uint flags,
            [MarshalAs(UnmanagedType.Bool)] out bool needReboot);
        public static bool Stage(string directory, uint flags) {
            bool reboot;
            if (!DiInstallDriverW(IntPtr.Zero, directory, flags, out reboot))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return reboot;
        }
    }
}
'@
  }
  # DIIRFLAG_INSTALL_AS_SET: Windows stages the package now and installs it on the device at the next shutdown.
  return [Bc250WindowsDriver.DeferredDriver]::Stage($Directory, [uint32]0x40)
}

function Invoke-Install {
  $stateSteps = -not $NoStateSteps
  Step 'Checks before any change'
  Test-Bundle
  Say '  the bundle is complete'
  $problems = @()
  if (-not (Test-TestSigning)) { $problems += 'Test signing is off in this start. Windows then does not load the driver.' }
  $b = Get-Binding
  $pk = @(Get-StorePackages)
  $rec = Read-Record
  $other = @($pk | Where-Object { $_.inf_sha256 -ine $Bundle.inf_sha256 })
  if ($other.Count) { $problems += "Another bc250kmd package is in the driver store: $(@($other | ForEach-Object { $_.published }) -join ', '). Run remove first, then restart." }
  # A record of this package that did not reach its end is taken up again, so that what it wrote down stays.
  $resume = [bool]($rec -and $rec.inf_sha256 -ieq $Bundle.inf_sha256 -and $rec.phase -in @('prepared', 'staged'))
  $staged = [bool]($resume -and $rec.phase -eq 'staged')
  if ($resume -and [bool]$rec.state_steps -ne $stateSteps) { $problems += "An install of this package was started with state steps $($rec.state_steps). Go on in the same way, or run remove first." }
  if ($b.ours) { $problems += 'The GPU runs the package of this bundle already. Run finish, or remove first for a new install.' }
  elseif ($b.service -ieq $Service) { $problems += "The GPU runs another bc250kmd package ($($b.inf)). Run remove first, then restart." }
  if ($staged -and $rec.boot_id -eq (Get-BootId)) { $problems += 'The package is staged already. Restart the board, then run finish.' }
  if (-not $staged) {
    # Clean settings: no service key means no settings store and no values of an earlier driver.
    if (Test-Path -LiteralPath $ServiceKey) { $problems += "The service key $ServiceKey exists, with the settings of an earlier driver. Run remove first, then restart." }
    $files = @(Get-StateFiles)
    $ownPending = [bool]($resume -and $rec.state_phase -eq 'prepared')
    if (-not $ownPending -and @($files | Where-Object { $_.Name -ieq 'pending.bin' }).Count) { $problems += "$StateDir holds a pending.bin of an install that did not finish. The driver would read it at its start." }
    $removal = @($files | Where-Object { $_.Name -in @('removed-v2.bin', 'removed.bin') })
    if ($removal.Count -and $stateSteps -and -not $CarryOver) {
      $problems += ("$StateDir holds a removal record of an earlier driver ($(@($removal | ForEach-Object { $_.Name }) -join ', ')). The state step would carry its settings over. " +
        'Choose: -CarryOver takes these settings over, -NoStateSteps starts with the driver''s own defaults.')
    }
    if ($removal.Count -and $stateSteps -and $CarryOver) { Say "  carried over: the settings in the removal record $(@($removal | ForEach-Object { $_.Name }) -join ', ')" }
  }
  if ($problems.Count) { foreach ($p in $problems) { Say "  - $p" }; Stop-Here 'nothing was changed.' }
  Say "  test signing is on, the driver store holds no other bc250kmd package, the GPU uses '$($b.service)'"
  Say "  state steps: $(if ($stateSteps) { 'yes' } else { 'no, the driver makes its own settings store at its first start' })"

  Step 'Tools'
  if (-not (Test-Path -LiteralPath $ToolsDir)) { [void][IO.Directory]::CreateDirectory($ToolsDir) }
  foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $Here 'tools') -File)) { Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $ToolsDir $f.Name) -Force; Say "  $(Join-Path $ToolsDir $f.Name)" }
  foreach ($f in 'LICENSE.md', 'NOTICE', 'THIRD-PARTY.md') { if (Test-Path -LiteralPath (Join-Path $Here $f)) { Copy-Item -LiteralPath (Join-Path $Here $f) -Destination (Join-Path $InstallRoot $f) -Force } }
  if (Test-Path -LiteralPath (Join-Path $Here 'licenses')) { Copy-Item -LiteralPath (Join-Path $Here 'licenses') -Destination $InstallRoot -Recurse -Force }

  Step 'Certificate'
  $cer = Join-Path $Here 'bc250-driver-test-signing.cer'
  $thumb = (New-Object Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $cer).Thumbprint
  if ($thumb -ne $Bundle.certificate_thumbprint) { Stop-Here 'the certificate file is not the one that signed the package' }
  foreach ($store in 'Root', 'TrustedPublisher') {
    try { Import-Certificate -FilePath $cer -CertStoreLocation "Cert:\LocalMachine\$store" -ErrorAction Stop | Out-Null }
    catch { $n = Invoke-Native (Join-Path $env:SystemRoot 'System32\certutil.exe') @('-addstore', '-f', $store, $cer); Say "  Import-Certificate was refused for $store, certutil exit $($n.code)" }
    if (-not @(Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object { $_.Thumbprint -eq $thumb }).Count) { Stop-Here "the certificate is not in LocalMachine\$store" }
    Say "  $thumb is in LocalMachine\$store"
  }
  foreach ($f in 'bc250kmd.cat', 'bc250kmd.sys') {
    $sig = Get-AuthenticodeSignature -LiteralPath (Join-Path $Here "package\$f")
    if ([string]$sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Thumbprint -ne $thumb) { Stop-Here "the signature of $f is '$($sig.Status)', not valid with our certificate" }
  }
  Say '  the signatures of bc250kmd.cat and bc250kmd.sys are valid'

  if (-not $resume) {
    $rec = [pscustomobject]@{ schema = 1; version = [string]$Bundle.version; inf_sha256 = [string]$Bundle.inf_sha256; device = $Gpu
      phase = 'prepared'; state_steps = $stateSteps; state_phase = 'none'; transaction = [guid]::NewGuid().ToString('N') }
    Save-Record $rec
  }

  Step 'Windows settings the driver needs'
  # Windows resets the graphics after 2 seconds without an answer. Upstream's release sets 10, and so do we.
  if (-not $rec.PSObject.Properties['tdr_delay']) {
    $g = Read-Values $GraphicsKey
    if ($g.Contains('TdrDelay') -and [int]$g['TdrDelay'] -eq 10) { Say '  TdrDelay is 10 already'; Set-RecordValue $rec 'tdr_delay' $null }
    else {
      Set-RecordValue $rec 'tdr_delay' ([pscustomobject]@{ present = [bool]$g.Contains('TdrDelay'); previous = $g['TdrDelay']; wrote = 10 })
      Save-Record $rec
      Set-ItemProperty -LiteralPath $GraphicsKey -Name TdrDelay -Value 10 -Type DWord
      Say "  TdrDelay 10 (before: $(if ($g.Contains('TdrDelay')) { $g['TdrDelay'] } else { 'absent' }))"
    }
    Save-Record $rec
  }

  Step 'Policy keys of the user-mode router'
  # Without AppRouter\Mode the router sends every program to the CPU path. The values are upstream's release defaults.
  foreach ($k in $SoftwareKey, "$SoftwareKey\DesktopRouter", "$SoftwareKey\AppRouter") { if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } }
  New-ItemProperty -LiteralPath "$SoftwareKey\DesktopRouter" -Name DwmForceCpu -Value 0 -PropertyType DWord -Force | Out-Null
  New-ItemProperty -LiteralPath "$SoftwareKey\DesktopRouter" -Name RequireKmdSwitches -Value 1 -PropertyType DWord -Force | Out-Null
  New-ItemProperty -LiteralPath "$SoftwareKey\DesktopRouter" -Name DirectFlipFront -Value 1 -PropertyType DWord -Force | Out-Null
  New-ItemProperty -LiteralPath "$SoftwareKey\AppRouter" -Name Mode -Value 'gpu-default' -PropertyType String -Force | Out-Null
  foreach ($n in 'Allow', 'Deny') {
    [Microsoft.Win32.Registry]::SetValue('HKEY_LOCAL_MACHINE\SOFTWARE\amdgpu-wddm\AppRouter', $n, [string[]]@(), [Microsoft.Win32.RegistryValueKind]::MultiString)
  }
  Say "  DesktopRouter: $(Format-Values (Read-Values "$SoftwareKey\DesktopRouter"))"
  Say "  AppRouter: $(Format-Values (Read-Values "$SoftwareKey\AppRouter"))"

  if ($stateSteps -and $rec.state_phase -ne 'acknowledged') {
    Step 'State step 1 of 2: prepare'
    Invoke-Worker 'prepare' $rec
    $rec.state_phase = 'prepared'; Save-Record $rec
  }

  Step 'The driver package'
  $reboot = Invoke-Stage (Join-Path $Here 'package')
  $rec.phase = 'staged'
  Set-RecordValue $rec 'boot_id' (Get-BootId)
  Save-Record $rec
  Say "  staged. Windows installs it on the GPU at the next shutdown (the API's restart answer: $reboot)."
  Say ''
  if (-not $script:Repairing) { Say-Next 'Staged. Restart the board now. After the restart, wait about 2 minutes, then run finish, choice 6 of the menu.' }
}

# ---- finish: after the restart --------------------------------------------------------------------------------
function Get-MftBlobs([string]$DllPath) {
  if ($DllPath -notmatch '\A[A-Za-z]:\\[^"]+\.dll\z') { throw "the path $DllPath has a form this step does not take" }
  if (-not ('Bc250WindowsDriver.MftBlob' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace Bc250WindowsDriver {
 public static class MftBlob {
  [DllImport("mfplat.dll", ExactSpelling = true)]
  public static extern int MFStartup(uint version, uint flags);
  [DllImport("mfplat.dll", ExactSpelling = true)]
  public static extern int MFShutdown();
  [DllImport(@"$DllPath", ExactSpelling = true, CallingConvention = CallingConvention.Winapi)]
  public static extern int Bc250BuildMftRegistration(uint which, byte[] buffer, uint capacity, out uint needed);
 }
}
"@
  }
  $hr = [Bc250WindowsDriver.MftBlob]::MFStartup(0x00020070, 1)
  if ($hr -lt 0) { throw ('MFStartup failed 0x{0:X8}' -f $hr) }
  $raw = @{}
  try {
    # 0 Attributes, 1 InputTypes, 2 OutputTypes, 3 MFTFlags. The first call asks for the size.
    foreach ($b in @(@('Attributes', 0), @('InputTypes', 1), @('OutputTypes', 2), @('MFTFlags', 3))) {
      $need = [uint32]0
      [void][Bc250WindowsDriver.MftBlob]::Bc250BuildMftRegistration([uint32]$b[1], $null, 0, [ref]$need)
      if ($need -eq 0) { throw "$($b[0]): the file reports an empty value" }
      $buf = New-Object byte[] $need
      $hr = [Bc250WindowsDriver.MftBlob]::Bc250BuildMftRegistration([uint32]$b[1], $buf, [uint32]$need, [ref]$need)
      if ($hr -lt 0) { throw ('Bc250BuildMftRegistration({0}) failed 0x{1:X8}' -f $b[1], $hr) }
      $raw[$b[0]] = $buf
    }
  } finally { [void][Bc250WindowsDriver.MftBlob]::MFShutdown() }
  if ($raw['MFTFlags'].Length -ne 4) { throw 'MFTFlags is not 4 bytes' }
  foreach ($n in 'InputTypes', 'OutputTypes') { if ($raw[$n].Length -eq 0 -or ($raw[$n].Length % 32) -ne 0) { throw "$n has $($raw[$n].Length) bytes" } }
  return $raw
}

function Invoke-Finish {
  $rec = Read-Record
  Step 'Checks'
  if (-not $rec -or $rec.phase -notin @('staged', 'finished')) { Stop-Here 'our record names no staged package. Run install first.' }
  if ($rec.inf_sha256 -ine $Bundle.inf_sha256) { Stop-Here 'the staged package is not the one of this bundle.' }
  if ($rec.phase -eq 'staged' -and $rec.boot_id -eq (Get-BootId)) { Stop-Here 'the board was not restarted since the package was staged. Restart first.' }
  $b = Get-Binding
  $dev = Get-PnpDevice -InstanceId $Gpu -ErrorAction SilentlyContinue
  Say "  the GPU: service '$($b.service)', package $($b.inf), status $($dev.Status), problem $($dev.Problem)"
  if (-not $b.ours) { Stop-Here 'the GPU does not use the package of this bundle. Nothing was changed.' }
  $image = [string](Read-Values $ServiceKey)['ImagePath']
  $sys = $image -replace '\A\\SystemRoot\\', ($env:windir + '\') -replace '\A\\\?\?\\', ''
  if ($sys -notmatch '\A[A-Za-z]:\\') { $sys = Join-Path $env:windir $sys }
  $sysSha = $(if (Test-Path -LiteralPath $sys -PathType Leaf) { Get-Sha256 $sys } else { $null })
  Say "  the service loads $sys"
  if ($sysSha -ine $Bundle.sys_sha256) { Stop-Here 'that file is not the bc250kmd.sys of this bundle. Nothing was changed.' }
  if ([string]$dev.Status -ne 'OK') { Stop-Here 'the GPU did not start with the driver. Nothing was changed. Run status, and read the problem code.' }
  $driverKey = Get-DeviceProperty $Gpu 'DEVPKEY_Device_Driver'
  $root = [string](Read-Values "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$driverKey")['AmdgpuDriverPackage']
  if (-not $root -or -not [string]::Equals((Split-Path $root), $Repository, [StringComparison]::OrdinalIgnoreCase) -or (Split-Path $root -Leaf) -notmatch '\Abc250kmd\.inf_[A-Za-z0-9_]+\z') {
    Stop-Here "the adapter key names no package folder in the driver store (AmdgpuDriverPackage = '$root')."
  }
  Say "  the package folder: $root"

  if ($rec.state_steps -and $rec.state_phase -eq 'prepared') {
    Step 'State step 2 of 2: acknowledge'
    Invoke-Worker 'ack' $rec
    $rec.state_phase = 'acknowledged'; Save-Record $rec
  }

  Step 'The driver''s own readings'
  foreach ($a in @(@('state', 'get', 'UnconfirmedStarts'), @('state', 'paths'))) {
    $n = Invoke-Native $Cli $a
    Say ("  bc250kmd_cli $($a -join ' '): exit $($n.code): " + ($n.text -replace "`n", ' | '))
  }

  Step 'DisplayPort audio'
  # The GPU's audio function keeps Windows' own driver, which leaves it on a line interrupt. Upstream's release
  # moves it to message-signaled interrupts, and so do we. A failure here does not stop the finish.
  if (-not $rec.PSObject.Properties['audio_msi']) {
    $changed = @()
    foreach ($a in @(Get-AudioRows)) {
      if ($null -ne $a.value -and $a.value -eq 1) { Say "  $($a.instance): MSISupported is 1 already"; continue }
      try {
        $changed += [pscustomobject]@{ instance = $a.instance; previous = $a.value }
        Set-RecordValue $rec 'audio_msi' $changed; Save-Record $rec
        if (-not (Test-Path -LiteralPath $a.key)) { New-Item -Path $a.key -Force | Out-Null }
        New-ItemProperty -LiteralPath $a.key -Name MSISupported -Value 1 -PropertyType DWord -Force | Out-Null
        $n = Invoke-Native 'pnputil.exe' @('/restart-device', $a.instance)
        Say "  $($a.instance): MSISupported 1 (before: $(if ($null -eq $a.value) { 'absent' } else { $a.value })), pnputil /restart-device exit $($n.code)"
      } catch { Say "  NOT changed: $($a.instance): $($_.Exception.Message)" }
    }
    Set-RecordValue $rec 'audio_msi' $changed; Save-Record $rec
  }

  Step 'The machine PATH'
  # The two ADL folders of the package, for programs that ask for AMD's display library by name.
  $path = Get-MachinePath
  $parts = @($path.value -split ';')
  $have = @($parts | Where-Object { Test-OurPathEntry $_ })
  $want = @((Join-Path $root 'adl'), (Join-Path $root 'wow64\adl') | Where-Object { Test-Path -LiteralPath $_ })
  if (($have -join ';') -ieq ($want -join ';')) { Say "  as it should be already: $($want -join ', ')" }
  else {
    $next = (@($parts | Where-Object { $_ -and -not (Test-OurPathEntry $_) }) + $want) -join ';'
    Set-MachinePath $next $path.kind
    Say "  set: $($want -join ', ')"
  }

  Step 'The H.264 encoder'
  # The registration that makes Media Foundation find the package's encoder. The four values come out of the file
  # itself. A failure here does not stop the finish.
  try {
    $dll = Join-Path $root 'mft\amdgpu_wddm_mft_h264.dll'
    if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) { throw "no $dll" }
    $blobs = Get-MftBlobs $dll
    $mft = Get-MftKeys
    foreach ($k in $mft.com, "$($mft.com)\InprocServer32", $mft.transform, $mft.membership) { if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } }
    New-ItemProperty -LiteralPath $mft.com -Name '(default)' -Value $MftName -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath "$($mft.com)\InprocServer32" -Name '(default)' -Value $dll -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath "$($mft.com)\InprocServer32" -Name 'ThreadingModel' -Value 'Both' -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $mft.transform -Name '(default)' -Value $MftName -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $mft.transform -Name 'MFTFlags' -Value ([BitConverter]::ToInt32($blobs['MFTFlags'], 0)) -PropertyType DWord -Force | Out-Null
    foreach ($n in 'InputTypes', 'OutputTypes', 'Attributes') { New-ItemProperty -LiteralPath $mft.transform -Name $n -Value ([byte[]]$blobs[$n]) -PropertyType Binary -Force | Out-Null }
    Say "  registered: $dll"
  } catch { Say "  NOT registered: $($_.Exception.Message). The driver itself is not affected." }

  Step 'The fan and the record of recent launches'
  $n = Invoke-Native $Cli @('fan', 'auto', 'store')
  Say ("  bc250kmd_cli fan auto store: exit $($n.code): " + ($n.text -replace "`n", ' | '))
  $control = 'HKCU:\Software\amdgpu-wddm\Control'
  if (-not (Test-Path -LiteralPath $control)) { New-Item -Path $control -Force | Out-Null }
  Set-ItemProperty -LiteralPath $control -Name RecordRecentLaunches -Value 0 -Type DWord
  $list = Join-Path $env:LOCALAPPDATA 'amdgpu-wddm\recent-launches.txt'
  if (Test-Path -LiteralPath $list) { Remove-Item -LiteralPath $list -Force }
  Say '  RecordRecentLaunches 0 for this account, and no list of started programs'

  Step 'What the driver''s programs need from Windows'
  foreach ($f in 'System32\vulkan-1.dll', 'SysWOW64\vulkan-1.dll', 'System32\vcruntime140.dll', 'System32\msvcp140.dll') {
    $p = Join-Path $env:windir $f
    Say "  ${f}: $(if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { 'ABSENT' })"
  }

  $rec.phase = 'finished'; Save-Record $rec
  Say ''
  if ($script:Repairing) { return }
  Say-Next "Finished. The GPU runs bc250-windows-driver $($Bundle.version). The PATH change counts for programs started after the next restart."
}

# ---- repair: the driver again from nothing --------------------------------------------------------------------
# Remove, install and finish, with a restart between them. A restart ends every script, so each run does the next
# part, and a small record says which one that is. The owner restarts the board: this script never does.
function Read-Repair {
  if (-not (Test-Path -LiteralPath $RepairPath)) { return $null }
  try { return (Get-Content -LiteralPath $RepairPath -Raw | ConvertFrom-Json) } catch { return $null }
}
function Save-Repair([string]$Phase) {
  if (-not (Test-Path -LiteralPath $DataDir)) { [void][IO.Directory]::CreateDirectory($DataDir) }
  [IO.File]::WriteAllText($RepairPath, ([pscustomobject]@{ schema = 1; phase = $Phase; boot_id = (Get-BootId); inf_sha256 = [string]$Bundle.inf_sha256 } | ConvertTo-Json))
}
function Clear-Repair { if (Test-Path -LiteralPath $RepairPath) { Remove-Item -LiteralPath $RepairPath -Force } }
# What the menu shows above its choices: is this bundle's driver on the GPU, and is a repair under way.
function Get-StateLine {
  $b = Get-Binding
  if ($b.ours) { $line = "The GPU runs this bundle's driver, version $($Bundle.version)." }
  elseif ($b.service -ieq $Service) { $line = 'The GPU runs another bc250kmd driver, not the one of this bundle.' }
  else { $line = "The GPU does not run the driver. It uses '$(if ($b.service) { $b.service } else { 'no service' })'." }
  $r = Read-Repair
  if ($r -and $r.phase -eq 'removed') { $line += ' A repair is under way: part 2 of 3, install, is next.' }
  if ($r -and $r.phase -eq 'staged') { $line += ' A repair is under way: part 3 of 3, finish, is next.' }
  return $line
}
function Invoke-Repair {
  $r = Read-Repair
  # A record of another bundle, or one that names no known part, starts the repair again from part 1.
  $phase = $(if ($r -and $r.inf_sha256 -ieq $Bundle.inf_sha256 -and $r.phase -in @('removed', 'staged')) { [string]$r.phase } else { 'start' })
  if ($phase -ne 'start' -and $r.boot_id -eq (Get-BootId)) {
    Stop-Here "the board was not restarted since part $(if ($phase -eq 'removed') { '1' } else { '2' }) of the repair. Restart first, then choose repair again."
  }
  $script:Repairing = $true
  if ($phase -eq 'start') {
    Say 'Repair, part 1 of 3: remove'
    Test-Bundle
    Invoke-Remove
    Save-Repair 'removed'
    Say-Next 'Repair, part 1 of 3 is done: the driver is removed. Restart the board now, then choose repair again for part 2.'
  } elseif ($phase -eq 'removed') {
    Say 'Repair, part 2 of 3: install'
    Invoke-Install
    Save-Repair 'staged'
    Say-Next 'Repair, part 2 of 3 is done: the package is staged. Restart the board now. After the restart, wait about 2 minutes, then choose repair again for part 3.'
  } else {
    Say 'Repair, part 3 of 3: finish'
    Invoke-Finish
    Clear-Repair
    Say-Next 'The repair is done. The PATH change counts for programs started after the next restart.'
  }
}

# ---- menu: the four actions without a command to type ----------------------------------------------------------
function Show-Menu {
  # Each choice runs this script again in a process of its own, so that a step that stops leaves the menu open.
  # A choice that changes the board asks first. The numbers 2 to 6 follow the order of use: remove, restart,
  # install, restart, finish. That is why the restart is in the list twice.
  $choices = [ordered]@{
    '1' = @('Status: read the board, change nothing', @('status'), $false)
    '2' = @('Remove an earlier driver', @('remove'), $true)
    '3' = @('Restart the board', $null, $true)
    '4' = @('Install', @('install'), $true)
    '5' = @('Restart the board', $null, $true)
    '6' = @('Finish', @('finish'), $true)
    '7' = @('Other install: without the state steps', @('install', '-NoStateSteps'), $true)
    '8' = @('Other install: carry over the settings of a removed driver', @('install', '-CarryOver'), $true)
    '9' = @('Repair: install the driver again from nothing, in 3 parts', @('repair'), $true)
  }
  $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  # A window that fits the lines: 80 wide and 40 high, with room to scroll back. A console that does not take a
  # size keeps its own.
  try {
    $ui = $Host.UI.RawUI
    $high = [Math]::Min(40, $ui.MaxPhysicalWindowSize.Height)
    $ui.WindowSize = New-Object System.Management.Automation.Host.Size ([Math]::Min(80, $ui.WindowSize.Width)), ([Math]::Min($high, $ui.WindowSize.Height))
    $ui.BufferSize = New-Object System.Management.Automation.Host.Size 80, 3000
    $ui.WindowSize = New-Object System.Management.Automation.Host.Size 80, $high
  } catch { }
  while ($true) {
    Show ''
    Show "bc250-windows-driver $($Bundle.version)"
    try { Show-Bar (Get-StateLine) } catch { Show "The state of the GPU could not be read: $($_.Exception.Message)" }
    Show ''
    foreach ($k in $choices.Keys) { Show "  $k  $($choices[$k][0])" }
    Show '  Q  Close'
    $answer = (Read-Host ($Margin + 'Choose')).Trim().ToUpper()
    if ($answer -eq '') { continue }
    # Q closes the window too: the launcher keeps the console open after the script, so that a stop stays readable.
    if ($answer -eq 'Q') { [Environment]::Exit(0) }
    if ($choices.Contains($answer) -and $null -eq $choices[$answer][1]) {
      if (-not (Ask-YesNo 'Restart the board now? Save your work first.')) { Show '  no restart'; continue }
      & (Join-Path $env:SystemRoot 'System32\shutdown.exe') /r /t 5 /c 'bc250-windows-driver: restart from the install menu'
      Say-Next 'The board restarts in 5 seconds. Wait about 2 minutes after the start, then open this menu again.'
      Start-Sleep -Seconds 4
      [Environment]::Exit(0)
    }
    if (-not $choices.Contains($answer)) { Show "  '$answer' is not a choice"; continue }
    $choice = $choices[$answer]
    if ($choice[2] -and -not (Ask-YesNo "$($choice[0])? This changes the board.")) { Show '  nothing was changed'; continue }
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath) + $choice[1]
    & $shell @arguments
    Show "  exit code $LASTEXITCODE"
  }
}

switch ($Action) {
  'status'  { Show-Status }
  # A part that is run by itself ends a repair that was under way: its record would no longer be true.
  'remove'  { Clear-Repair; Invoke-Remove }
  'install' { Clear-Repair; Invoke-Install }
  'finish'  { Clear-Repair; Invoke-Finish }
  'repair'  { Invoke-Repair }
  'menu'    { Show-Menu }
}
