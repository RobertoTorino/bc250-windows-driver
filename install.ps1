# SPDX-License-Identifier: GPL-3.0-or-later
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
#       installs the Vulkan loader when it is missing or older, puts the tools and the certificate on the board
#       and stages the driver package. The GPU changes to it at the next restart. It needs test signing on, or
#       else Secure Boot on with the code integrity policy 'BC-250 driver trust' signed, enforced and authorized. -NoStateSteps leaves out the two
#       steps of upstream's state worker. -CarryOver accepts the settings of a removed driver that the state worker
#       finds.
#       The owner's own driver settings, such as the CU unlock and the GPU's highest clock, stay: remove writes them
#       in C:\ProgramData\bc250-windows-driver-settings, and finish puts them back.
#   powershell -ExecutionPolicy Bypass -File install.ps1 finish
#       after the restart: checks that the GPU runs our driver, then finishes the settings.
#   powershell -ExecutionPolicy Bypass -File install.ps1 library-add | restore-point | backup [-From <bundle folder>]
#       the install menu's own steps: library-add copies this bundle into the driver library under
#       C:\ProgramData\bc250-windows-driver-library, restore-point makes one, backup starts a full backup of the board.
#       Remove, install and repair run only when a restore point and a full backup are newer than the last finish.
#       -From names the bundle to use; without it the bundle beside this script, else the library's chosen one.
#   powershell -ExecutionPolicy Bypass -File install.ps1 repair
#       installs the driver again from nothing, in three parts with a restart between them: remove, install,
#       finish. Each run does the next part. The script never restarts the board itself.
param(
  [Parameter(Position = 0)][ValidateSet('status', 'remove', 'install', 'finish', 'repair', 'menu', 'library-add', 'restore-point', 'backup')][string]$Action = 'status',
  [string]$From,
  [switch]$NoStateSteps,
  [switch]$CarryOver
)
$ErrorActionPreference = 'Stop'
# Started from PowerShell 7, Windows PowerShell gets its module folders, and then has no certificate drive.
$env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')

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
# Only install, finish and repair write into the data folder on the board. remove takes that folder away, and status
# changes nothing, so their logs go into the bundle folder. The menu itself writes no log: each choice logs its own.
if ($Action -in @('remove', 'status')) { $LogPath = Join-Path $Here ($Action + '-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.log') }
if ($Action -eq 'menu') { $LogPath = $null }
$RepairPath = Join-Path $DataDir 'repair.json'
# The owner's own driver settings. Not in the data folder, because remove takes that one away.
$KeptPath = Join-Path $env:ProgramData 'bc250-windows-driver-settings\settings.json'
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
  if (-not $LogPath) { return }
  try {
    $folder = Split-Path -Parent $LogPath
    if (-not (Test-Path -LiteralPath $folder)) { [void][IO.Directory]::CreateDirectory($folder) }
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
# From pnputil, not from DISM: Get-WindowsDriver needs a DISM session, and on a board where DISM's host fails
# (0x80040154, class not registered) it fails after minutes. pnputil lists one package per block of "name: value"
# lines. The names are in the language of Windows, so a package is found by its values: the published name oemN.inf,
# the original name bc250kmd.inf, and the version as "<date> <four numbers>".
function Get-StorePackages {
  $n = Invoke-Native 'pnputil.exe' @('/enum-drivers')
  if ($n.code -ne 0) { throw "pnputil /enum-drivers failed with exit code $($n.code)" }
  $rows = @()
  foreach ($block in @(([string]$n.text -replace "`r", '') -split "`n[ `t]*`n")) {
    $values = @($block -split "`n" | Where-Object { $_ -match ':' } | ForEach-Object { $_.Substring($_.IndexOf(':') + 1).Trim() })
    if (-not @($values | Where-Object { $_ -ieq 'bc250kmd.inf' }).Count) { continue }
    $published = @($values | Where-Object { $_ -match '\Aoem[0-9]+\.inf\z' })
    if ($published.Count -ne 1) { throw "pnputil lists a bc250kmd package without one published name oemN.inf" }
    $ver = @($values | Where-Object { $_ -match '\A(\S+)\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\z' } | Select-Object -First 1)
    $date = ''; $version = ''
    if ($ver.Count -and $ver[0] -match '\A(\S+)\s+(\S+)\z') { $date = $Matches[1]; $version = $Matches[2] }
    $inf = Join-Path (Join-Path $env:windir 'INF') $published[0]
    $sha = $(if (Test-Path -LiteralPath $inf -PathType Leaf) { Get-Sha256 $inf } else { $null })
    $rows += [pscustomobject]@{ published = $published[0]; version = $version; date = $date; inf_sha256 = $sha }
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

# ---- traces: everything of the driver that can be on the board ---------------------------------------------------
# Four sources leave files and keys: our install, the driver package (its INF), the driver while it runs, and
# upstream's installer on a board that had it. remove takes away all of them, and Get-Traces is how remove and status
# check that nothing is left. The user-mode drivers keep caches in each account's %LOCALAPPDATA%: amdgpu-wddm, and
# the Mesa shader cache of hosted RADV. They also write logs in %TEMP% when their diagnostics are on.
$UserFolders = @('AppData\Local\amdgpu-wddm', 'AppData\Local\mesa_shader_cache', 'AppData\Local\mesa_shader_cache_db',
  'AppData\Local\mesa_shader_cache_sf', 'AppData\Local\bc250-windows-driver', 'AppData\Local\bc250-windows')
# Upstream's installer data and the user-mode drivers' game logs, the driver's state and board memory, the driver's
# own logs in its service state folder, the folders of the earlier test scripts, upstream's old firmware folder, and
# the desktop driver's debug logs. C:\BC250 itself belongs to the ACPI fix and stays.
$MachineFolders = @((Join-Path $env:ProgramData 'amdgpu-wddm'), (Join-Path $DriverData 'amdgpu-wddm'),
  (Join-Path $env:windir "ServiceState\$Service"), (Join-Path $env:ProgramData 'bc250-windows'), 'C:\BC250\firmware',
  'C:\BC250\e26\umdlogs')
# Upstream's copy of the board's memory setting, from a change of its state format. Only SYSTEM can delete it.
$BoardMemoryKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\amdgpu-wddm-board-memory'
# The task of tools\board\restart-log.ps1, which reads the driver's log.
$BoardTasks = @('bc250 restart log')
function Get-BoardTasks { return @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $BoardTasks -contains $_.TaskName }) }
# Every account's profile, the system accounts' included, from the list Windows keeps.
function Get-Profiles {
  $rows = @()
  foreach ($k in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue)) {
    $p = [string](Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
    if ($p) { $rows += [pscustomobject]@{ sid = $k.PSChildName; path = [Environment]::ExpandEnvironmentVariables($p) } }
  }
  return $rows
}
function Get-TempFiles([string]$Folder) {
  return @(Get-ChildItem -LiteralPath $Folder -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\Aamdgpu[-_]wddm' } | ForEach-Object { $_.FullName })
}
# Runs $Body with each account's registry root: a hive that is loaded in place, another one loaded for the call and
# unloaded after it. $Body gets $null as the root when a hive cannot be loaded.
function Invoke-UserHives([scriptblock]$Body) {
  foreach ($p in @(Get-Profiles)) {
    $root = "Registry::HKEY_USERS\$($p.sid)"
    if (Test-Path -LiteralPath $root) { & $Body $p $root; continue }
    $hive = Join-Path $p.path 'NTUSER.DAT'
    if (-not (Test-Path -LiteralPath $hive -PathType Leaf)) { continue }
    $n = Invoke-Native 'reg.exe' @('load', 'HKU\bc250-windows-driver', $hive)
    if ($n.code -ne 0) { & $Body $p $null; continue }
    try { & $Body $p 'Registry::HKEY_USERS\bc250-windows-driver' }
    finally {
      [GC]::Collect(); [GC]::WaitForPendingFinalizers()
      [void](Invoke-Native 'reg.exe' @('unload', 'HKU\bc250-windows-driver'))
    }
  }
}
# A path into a bc250kmd package in the driver store, or into the install root.
function Test-OurDriverPath([string]$Text) {
  return ($Text -match '(?i)\\DriverStore\\FileRepository\\bc250kmd\.inf_' -or $Text.StartsWith($InstallRoot + '\', [StringComparison]::OrdinalIgnoreCase))
}
# Vulkan registrations of the driver outside the adapter's key: upstream's older installs wrote its ICD there.
function Get-RegistrationLeftovers {
  $rows = @()
  foreach ($k in 'HKLM:\SOFTWARE\Khronos\Vulkan\Drivers', 'HKLM:\SOFTWARE\WOW6432Node\Khronos\Vulkan\Drivers',
                 'HKLM:\SOFTWARE\Khronos\Vulkan\ImplicitLayers', 'HKLM:\SOFTWARE\WOW6432Node\Khronos\Vulkan\ImplicitLayers') {
    $item = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
    if ($item) { foreach ($n in $item.GetValueNames()) { if (Test-OurDriverPath $n) { $rows += [pscustomobject]@{ key = $k; name = $n } } } }
  }
  return $rows
}
# Keys of the package that stay empty in an adapter's key after the package went: the INF's CopyToVmWhenNewer
# subkeys, and its Parameters\DefaultsV2. Windows' own display.inf writes none of them. An adapter that still runs
# the driver is left alone.
function Get-AdapterKeyLeftovers {
  $rows = @()
  foreach ($k in @(Get-ChildItem -LiteralPath $ClassKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '\A[0-9]{4}\z' })) {
    if ([string](Read-Values $k.PSPath)['DriverDesc'] -like 'BC-250 GPU*') { continue }
    foreach ($sub in 'CopyToVmWhenNewer', 'CopyToVmWhenNewerWow64') {
      $s = Get-Item -LiteralPath "$($k.PSPath)\$sub" -ErrorAction SilentlyContinue
      if ($s -and $s.ValueCount -eq 0 -and $s.SubKeyCount -eq 0) { $rows += "$($k.PSPath)\$sub" }
    }
    if (Test-Path -LiteralPath "$($k.PSPath)\Parameters\DefaultsV2") { $rows += "$($k.PSPath)\Parameters\DefaultsV2" }
  }
  return $rows
}
# The Vulkan loader's files that our install put on the board: only in a folder that had no loader before it.
$LoaderAll = @('vulkan-1.dll', 'vulkan-1-999-0-0-0.dll', 'vulkaninfo.exe', 'vulkaninfo-1-999-0-0-0.exe')
function Get-OurLoaderFiles {
  $rec = Read-Record
  if (-not $rec -or -not $rec.PSObject.Properties['vulkan_loader'] -or -not $rec.vulkan_loader -or -not $rec.vulkan_loader.ran) { return @() }
  $out = @()
  foreach ($d in 'System32', 'SysWOW64') {
    if ($rec.vulkan_loader.before.$d) { continue }
    foreach ($f in $LoaderAll) { $p = Join-Path $env:windir "$d\$f"; if (Test-Path -LiteralPath $p) { $out += $p } }
  }
  return $out
}
function Format-Key([string]$Path) { return ($Path -replace '\AMicrosoft\.PowerShell\.Core\\Registry::', '' -replace '\AHKEY_LOCAL_MACHINE', 'HKLM' -replace '\AHKLM:', 'HKLM') }
function Get-Traces {
  $t = New-Object System.Collections.ArrayList
  foreach ($p in @(Get-StorePackages)) { [void]$t.Add("driver package $($p.published), version $($p.version)") }
  foreach ($d in @(Get-ChildItem -LiteralPath $Repository -Directory -Filter 'bc250kmd.inf_*' -ErrorAction SilentlyContinue)) { [void]$t.Add("folder $($d.FullName)") }
  foreach ($k in @($ServiceKey, $SoftwareKey, $SoftwareKeyWow, $BoardMemoryKey)) { if (Test-Path -LiteralPath $k) { [void]$t.Add("key $(Format-Key $k)") } }
  $mft = Get-MftKeys
  foreach ($k in @($mft.com, $mft.transform, $mft.membership)) { if (Test-Path -LiteralPath $k) { [void]$t.Add("key $(Format-Key $k)") } }
  foreach ($v in @(Get-AdapterLeftovers) + @(Get-RegistrationLeftovers)) { [void]$t.Add("value $(Format-Key $v.key)\$($v.name)") }
  foreach ($k in @(Get-AdapterKeyLeftovers)) { [void]$t.Add("key $(Format-Key $k)") }
  foreach ($e in @((Get-MachinePath).value -split ';' | Where-Object { Test-OurPathEntry $_ })) { [void]$t.Add("PATH entry $e") }
  foreach ($x in @(Get-Tasks) + @(Get-BoardTasks)) { [void]$t.Add("scheduled task $($x.TaskName)") }
  if ((Read-Values $RunOnceKey).Contains('amdgpu-wddm-installer')) { [void]$t.Add('RunOnce entry amdgpu-wddm-installer') }
  foreach ($c in @(Get-Certificates)) { [void]$t.Add("certificate $($c.thumbprint) in $($c.store)") }
  foreach ($f in @($InstallRoot, $DataDir) + $MachineFolders) { if (Test-Path -LiteralPath $f) { [void]$t.Add("folder $f") } }
  foreach ($f in @(Get-TempFiles (Join-Path $env:windir 'Temp'))) { [void]$t.Add("file $f") }
  foreach ($p in @(Get-Profiles)) {
    foreach ($s in $UserFolders) { $f = Join-Path $p.path $s; if (Test-Path -LiteralPath $f) { [void]$t.Add("folder $f") } }
    foreach ($f in @(Get-TempFiles (Join-Path $p.path 'AppData\Local\Temp'))) { [void]$t.Add("file $f") }
  }
  Invoke-UserHives {
    param($p, $root)
    if (-not $root) { [void]$t.Add("not readable: the registry of $($p.path)") }
    elseif (Test-Path -LiteralPath "$root\Software\amdgpu-wddm") { [void]$t.Add("key HKU\$($p.sid)\Software\amdgpu-wddm") }
  }
  foreach ($f in @(Get-OurLoaderFiles)) { [void]$t.Add("file $f") }
  return @($t)
}
# Deletes files and folders as SYSTEM, in a one-time scheduled task that is removed again at once: the driver's state
# folder lets only SYSTEM write, and the system accounts' profiles need it too. A file in use cannot go now: the task
# marks it, and everything in a folder that is left, for deletion at the next restart. Windows deletes them then,
# before any program starts. The task's script and its answer are in the bundle folder while it runs.
# Returns the task's result code, and for each path: removed, restart (it goes at the restart) or failed.
function Remove-AsSystem([string[]]$Paths) {
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  $file = Join-Path $Here "remove-task-$stamp.ps1"
  $answer = Join-Path $Here "remove-task-$stamp.txt"
  $list = (@($Paths) | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ",`n  "
  $body = @"
Add-Type -Namespace Bc250 -Name Native -MemberDefinition '[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool MoveFileEx(string from, string to, int flags);'
# What a folder holds, the deepest first. A link is not followed.
function Get-Inside([string]`$Dir) {
  foreach (`$c in @(Get-ChildItem -LiteralPath `$Dir -Force -ErrorAction SilentlyContinue)) {
    if (`$c.PSIsContainer -and -not (`$c.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Get-Inside `$c.FullName }
    `$c.FullName
  }
}
`$result = foreach (`$p in @(
  $list)) {
  Remove-Item -LiteralPath `$p -Recurse -Force -ErrorAction SilentlyContinue
  if (-not (Test-Path -LiteralPath `$p)) { "removed|`$p"; continue }
  `$all = @()
  if (Test-Path -LiteralPath `$p -PathType Container) { `$all += @(Get-Inside `$p) }
  `$all += `$p
  `$ok = `$true
  foreach (`$i in `$all) { if (-not [Bc250.Native]::MoveFileEx(`$i, [NullString]::Value, 4)) { `$ok = `$false } }
  if (`$ok) { "restart|`$p" } else { "failed|`$p" }
}
[IO.File]::WriteAllLines('$($answer -replace "'", "''")', [string[]]@(`$result))
"@
  [IO.File]::WriteAllText($file, $body, (New-Object Text.UTF8Encoding $true))
  $name = 'bc250-windows-driver remove'
  $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $a = New-ScheduledTaskAction -Execute $exe -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$file`""
  $state = @{}
  $result = $null
  try {
    Register-ScheduledTask -TaskName $name -Action $a -User 'NT AUTHORITY\SYSTEM' -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName $name
    $deadline = (Get-Date).AddSeconds(120)
    do {
      Start-Sleep -Milliseconds 500
      $now = [string](Get-ScheduledTask -TaskName $name).State
      $result = (Get-ScheduledTaskInfo -TaskName $name).LastTaskResult
    } while (($now -eq 'Running' -or $result -eq 267011) -and (Get-Date) -lt $deadline)
    if (Test-Path -LiteralPath $answer) {
      foreach ($l in [IO.File]::ReadAllLines($answer)) { $i = $l.IndexOf('|'); if ($i -gt 0) { $state[$l.Substring($i + 1)] = $l.Substring(0, $i) } }
    }
  } finally {
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $file, $answer -Force -ErrorAction SilentlyContinue
  }
  return @{ code = $result; state = $state }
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

# ---- the owner's own driver settings --------------------------------------------------------------------------
# The driver keeps a value that someone set apart from its factory value, as an override. Remove deletes the store they
# are in, so it writes them down first, and finish sets them again. Only whole numbers (REG_DWORD, type 4) are kept.
# A settings.json that is not put back yet stays: a second remove, or one of a driver that did not start, adds to it.
function Get-OwnSettings {
  if (-not (Test-Path -LiteralPath $Cli)) { return $null }
  $n = Invoke-Native $Cli @('state', 'snapshot')
  if ($n.code -ne 0) { return $null }
  try { $all = $n.text | ConvertFrom-Json } catch { return $null }
  if (-not $all.PSObject.Properties['items'] -or $all.error -ne 0) { return $null }
  $own = @($all.items | Where-Object { $_.kind -eq 'setting' -and $_.override.status -eq 'ok' })
  return ,@($own | ForEach-Object { [pscustomobject]@{ path = [string]$_.path; name = [string]$_.name; type = [int]$_.override.type; value = $_.override.value } })
}
function Read-Kept {
  if (-not (Test-Path -LiteralPath $KeptPath)) { return $null }
  try { return (Get-Content -LiteralPath $KeptPath -Raw | ConvertFrom-Json) } catch { return $null }
}
function Save-Kept($Settings, $Parameters, [bool]$Restored) {
  [void][IO.Directory]::CreateDirectory((Split-Path $KeptPath))
  $kept = [pscustomobject]@{ schema = 1; restored = $Restored; settings = @($Settings); parameters = @($Parameters) }
  [IO.File]::WriteAllText($KeptPath, ($kept | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
}
# Older entries first, so that a value the driver has now wins.
function Merge-Kept($Old, $New) {
  $by = [ordered]@{}
  foreach ($s in @($Old) + @($New)) { if ($s) { $by["$($s.path)|$($s.name)"] = $s } }
  return ,@($by.Values)
}
function Save-OwnSettings {
  $own = Get-OwnSettings
  $old = Read-Kept
  if ($null -eq $own) {
    Say "  the driver's settings could not be read. $(if ($old) { "What $KeptPath holds stays" } else { 'Nothing was kept' })"
    return
  }
  foreach ($s in @($own | Where-Object { $_.type -ne 4 })) { Say "  NOT kept: $($s.name), which is not a number" }
  $settings = @($own | Where-Object { $_.type -eq 4 })
  # The two values of cu-unlock.ps1 stand beside the store, in the service's Parameters key.
  $have = Read-Values "$ServiceKey\Parameters"
  $parameters = @('CuUnlockMasks', 'CuUnlockOnce' | Where-Object { $have.Contains($_) } | ForEach-Object { [pscustomobject]@{ path = ''; name = $_; type = 4; value = $have[$_] } })
  if ($old -and -not $old.restored) { $settings = Merge-Kept $old.settings $settings; $parameters = Merge-Kept $old.parameters $parameters }
  Save-Kept $settings $parameters $false
  if (-not ($settings.Count + $parameters.Count)) { Say '  none: every setting has its factory value' }
  foreach ($s in @($settings) + @($parameters)) { Say "  kept: $($s.name) = $($s.value)" }
}
# Returns the names that were put back. CuDisableWgp and the like go before CuMode, so that no start sees half of it.
function Restore-OwnSettings {
  $kept = Read-Kept
  if (-not $kept -or $kept.restored) { Say '  none to put back'; return ,@() }
  $done = @(); $failed = @()
  foreach ($s in @($kept.settings | Where-Object { $_ } | Sort-Object { $_.name -eq 'CuMode' })) {
    $a = @('state', 'set', [string]$s.name, [string]$s.value)
    if ($s.path) { $a += [string]$s.path }
    $n = Invoke-Native $Cli $a
    if ($n.code -eq 0) { $done += "$($s.path)|$($s.name)" } else { Say "  NOT put back: $($s.name) = $($s.value): $($n.text)"; $failed += $s }
  }
  # Read back from the driver: the answer of state set alone is not the proof.
  $now = Get-OwnSettings
  foreach ($s in @($kept.settings | Where-Object { $_ -and $done -contains "$($_.path)|$($_.name)" })) {
    $r = @($now | Where-Object { $_.name -eq $s.name -and $_.path -eq $s.path })
    if ($r.Count -and [string]$r[0].value -eq [string]$s.value) { Say "  put back: $($s.name) = $($s.value)" }
    else { Say "  NOT put back: $($s.name) = $($s.value), the driver holds another value"; $done = @($done | Where-Object { $_ -ne "$($s.path)|$($s.name)" }); $failed += $s }
  }
  $failedParameters = @()
  foreach ($s in @($kept.parameters | Where-Object { $_ })) {
    try {
      if (-not (Test-Path -LiteralPath "$ServiceKey\Parameters")) { New-Item -Path "$ServiceKey\Parameters" -Force | Out-Null }
      New-ItemProperty -LiteralPath "$ServiceKey\Parameters" -Name $s.name -Value ([int]$s.value) -PropertyType DWord -Force | Out-Null
      Say "  put back: $($s.name) = $($s.value)"; $done += "|$($s.name)"
    } catch { Say "  NOT put back: $($s.name) = $($s.value): $($_.Exception.Message)"; $failedParameters += $s }
  }
  if ($failed.Count + $failedParameters.Count) { Save-Kept $failed $failedParameters $false }
  else { Save-Kept $kept.settings $kept.parameters $true }
  return ,@($done)
}

# ---- how Windows loads the driver ------------------------------------------------------------------------------
# Windows loads this driver in one of two ways. With test signing on, it takes the driver's own signature. With test
# signing off, it needs Secure Boot on and a signed, enforced code integrity policy that names our certificate as a
# kernel signer. The install script of sbl places that policy and gives the board its Secure Boot. The policy is
# known by its name. Windows trusts such a policy only after a reset of Windows, and no list shows whether it does.
# So with test signing off the proof is the finish, which checks that the GPU started with the driver.
$TrustPolicyName = 'BC-250 driver trust'
# The policies in the JSON text of "CiTool -lp -json". None when the text is no such list.
function Read-CiPolicies([string]$Text) {
  try { $j = $Text | ConvertFrom-Json -ErrorAction Stop } catch { return @() }
  return @($j.Policies | Where-Object { $_ -and $_.PolicyID })
}
# How Windows can load the driver in this start. $SecureBoot is $true, $false, or $null when Windows cannot read it.
# way is 'test signing', 'policy' or 'none'. With 'none', problems holds every reason.
function Get-LoadWay([bool]$TestSigning, $SecureBoot, $Policies) {
  $ours = @(@($Policies) | Where-Object { $_ -and [string]$_.FriendlyName -eq $TrustPolicyName })
  $good = @($ours | Where-Object { $_.IsSignedPolicy -eq $true -and $_.IsEnforced -eq $true -and $_.IsAuthorized -eq $true })
  if ($TestSigning) { return [pscustomobject]@{ way = 'test signing'; problems = @(); line = 'by test signing, which is on' } }
  $problems = @()
  if ($null -eq $SecureBoot) { $problems += 'Windows cannot read Secure Boot.' } elseif ($SecureBoot -ne $true) { $problems += 'Secure Boot is off.' }
  if (-not $ours.Count) { $problems += "No code integrity policy named '$TrustPolicyName' is listed." }
  elseif (-not $good.Count) {
    $p = $ours[0]
    $lacks = @()
    if ($p.IsSignedPolicy -ne $true) { $lacks += 'not signed' }
    if ($p.IsEnforced -ne $true) { $lacks += 'not enforced' }
    if ($p.IsAuthorized -ne $true) { $lacks += 'not authorized' }
    $problems += "The policy '$TrustPolicyName' ($($p.PolicyID)) is $($lacks -join ', ')."
  }
  if ($problems.Count) { return [pscustomobject]@{ way = 'none'; problems = $problems; line = "not at all: test signing is off. $($problems -join ' ')" } }
  return [pscustomobject]@{ way = 'policy'; problems = @()
    line = "by the policy '$TrustPolicyName' ($($good[0].PolicyID)), which is signed, enforced and authorized, with Secure Boot on and test signing off" }
}
# ---- reading Windows for it ------------------------------------------------------------------------------------
function Get-SecureBoot { try { return [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { return $null } }
function Get-CiPolicies {
  $tool = Join-Path $env:SystemRoot 'System32\CiTool.exe'
  if (-not (Test-Path -LiteralPath $tool)) { return @() }
  return @(Read-CiPolicies (Invoke-Native $tool @('-lp', '-json')).text)
}
function Get-BoardLoadWay { return (Get-LoadWay (Test-TestSigning) (Get-SecureBoot) (Get-CiPolicies)) }

# ---- the driver library and the safeguards -------------------------------------------------------------------
# The install menu is for development. It keeps every driver version it is given in a library of its own, beside the
# driver's data folder, which remove clears. Each version is a whole bundle, in a folder named by its version. A
# version is Beta until the owner approves it: an empty file 'approved' in its folder says so.
# Remove, install and repair change the board. They run only when a restore point and a full backup of the board
# (Bare Metal Recovery) are both newer than the last driver change, which is the last finish. This script reads both
# from Windows: a box is never ticked by hand.
$LibraryDir = Join-Path $env:ProgramData 'bc250-windows-driver-library'
$LibraryFile = Join-Path $LibraryDir 'library.json'
$EvidenceDir = Join-Path $LibraryDir 'logs'
$Wbadmin = Join-Path $env:SystemRoot 'System32\wbadmin.exe'
$Checked = @{}
function Get-TesterName($B) {
  if ([string]$B.upstream_tag -match 'tester\.([0-9A-Za-z]+)\z') { return $Matches[1] }
  return [string]$B.product_version
}
function Read-Library {
  $empty = [pscustomobject]@{ schema = 1; chosen = ''; last_change = '' }
  if (-not (Test-Path -LiteralPath $LibraryFile)) { return $empty }
  try { return (Get-Content -LiteralPath $LibraryFile -Raw | ConvertFrom-Json) } catch { return $empty }
}
function Set-LibraryValue([string]$Name, [string]$Value) {
  $s = Read-Library
  $s | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
  [void][IO.Directory]::CreateDirectory($LibraryDir)
  [IO.File]::WriteAllText($LibraryFile, ($s | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
}
# The versions in the library, oldest first, each with a letter.
function Get-LibraryEntries {
  # Each entry goes down the pipeline on its own, so that a filter sees one entry at a time.
  if (-not (Test-Path -LiteralPath $LibraryDir)) { return }
  $entries = @(foreach ($d in @(Get-ChildItem -LiteralPath $LibraryDir -Directory | Where-Object { $_.Name -ne 'logs' -and $_.Name -notlike '*.part' })) {
    $f = Join-Path $d.FullName 'bundle.json'
    if (-not (Test-Path -LiteralPath $f)) { continue }
    try { $b = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json } catch { continue }
    [pscustomobject]@{ version = [string]$b.version; name = (Get-TesterName $b); folder = $d.FullName; bundle = $b
      approved = (Test-Path -LiteralPath (Join-Path $d.FullName 'approved')) }
  })
  $entries = @($entries | Sort-Object { [version](($_.version -split '-')[0]) }, { $_.version })
  for ($i = 0; $i -lt $entries.Count; $i++) { $entries[$i] | Add-Member -NotePropertyName letter -NotePropertyValue ([string][char](65 + $i)) -Force }
  return $entries
}
# The files of a bundle that are missing, or that are not the ones build.ps1 made.
function Get-BundleFaults([string]$Folder, $B) {
  $faults = @()
  foreach ($f in @($B.files)) {
    $p = Join-Path $Folder ($f.path -replace '/', '\')
    if (-not (Test-Path -LiteralPath $p -PathType Leaf) -or (Get-Sha256 $p) -ine $f.sha256) { $faults += [string]$f.path }
  }
  return ,$faults
}
# Copies the bundle this script runs from into the library and checks the copy. This script becomes the library's
# own: the newest install script works with every version, and keeps the owner's settings.
function Add-ToLibrary {
  Step 'Add this bundle to the driver library'
  $faults = Get-BundleFaults $Here $Bundle
  if ($faults.Count) { Stop-Here "the bundle is not complete: $($faults -join ', ')" }
  $dest = Join-Path $LibraryDir $Bundle.version
  if (Test-Path -LiteralPath (Join-Path $dest 'bundle.json')) { Say "  $($Bundle.version) is in the library already" }
  else {
    [void][IO.Directory]::CreateDirectory($LibraryDir)
    $part = "$dest.part"
    if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Recurse -Force }
    Copy-Item -LiteralPath $Here -Destination $part -Recurse
    $faults = Get-BundleFaults $part $Bundle
    if ($faults.Count) { Remove-Item -LiteralPath $part -Recurse -Force; Stop-Here "the copy is not complete: $($faults -join ', ')" }
    Rename-Item -LiteralPath $part -NewName (Split-Path $dest -Leaf)
    Say "  added: $(Get-TesterName $Bundle) $($Bundle.version), $(@($Bundle.files).Count) files checked, Beta"
  }
  $own = Join-Path $LibraryDir 'install.ps1'
  if ($PSCommandPath -ine $own) { Copy-Item -LiteralPath $PSCommandPath -Destination $own -Force }
  $cmd = Join-Path $Here 'install.cmd'
  if (Test-Path -LiteralPath $cmd) { Copy-Item -LiteralPath $cmd -Destination (Join-Path $LibraryDir 'install.cmd') -Force }
  Say "  the library's menu: $(Join-Path $LibraryDir 'install.cmd')"
}
# The last driver change: the last finish of this script, or else the newest install of the driver's service that
# Windows logged. Without either, a day ago.
function Get-LastChange {
  $s = Read-Library
  if ($s.PSObject.Properties['last_change'] -and $s.last_change) {
    try { return [datetime]::Parse($s.last_change, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() } catch { }
  }
  $e = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = 7045 } -MaxEvents 500 -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'amdgpu-wddm kernel-mode driver|bc250kmd' } | Select-Object -First 1)
  if ($e.Count) { return $e[0].TimeCreated }
  return (Get-Date).AddDays(-1)
}
function Get-NewestRestorePoint {
  $r = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | Sort-Object SequenceNumber | Select-Object -Last 1)
  if (-not $r.Count) { return $null }
  return [pscustomobject]@{ time = [Management.ManagementDateTimeConverter]::ToDateTime($r[0].CreationTime); text = [string]$r[0].Description }
}
# The restore point's name ends with its date and time, to the second, so no two have the same name.
function Get-RestorePointText([datetime]$At) {
  $c = @(Get-LibraryEntries | Where-Object { $_.version -eq (Read-Library).chosen })
  return "before driver change$(if ($c.Count) { " to $($c[0].name)" }), $($At.ToString('dd-MM-yyyy HH:mm:ss'))"
}
function New-RestorePoint {
  Step 'Restore point'
  $text = Get-RestorePointText (Get-Date)
  $before = Get-NewestRestorePoint
  try { Checkpoint-Computer -Description $text -RestorePointType MODIFY_SETTINGS -WarningAction SilentlyContinue }
  catch { Stop-Here "Windows made no restore point: $($_.Exception.Message) Is System Protection on for C:?" }
  $after = Get-NewestRestorePoint
  if (-not $after -or ($before -and $after.time -le $before.time)) { Stop-Here 'Windows made no restore point. Windows makes one a day at most, unless SystemRestorePointCreationFrequency is 0.' }
  Say "  made: $($after.text)"
}
# The newest backup that the whole board can come back from (Bare Metal Recovery), read from wbadmin's English
# words. Its version identifier is in UTC.
function Read-Backups([string]$Text) {
  $newest = $null
  foreach ($block in ($Text -split '\r?\n[ \t]*\r?\n')) {
    if ($block -notmatch 'Version identifier: (\d\d)/(\d\d)/(\d{4})-(\d\d):(\d\d)') { continue }
    $t = (New-Object DateTime ([int]$Matches[3]), ([int]$Matches[1]), ([int]$Matches[2]), ([int]$Matches[4]), ([int]$Matches[5]), 0, ([DateTimeKind]::Utc)).ToLocalTime()
    if ($block -notmatch 'Can recover: .*Bare Metal Recovery') { continue }
    $target = $(if ($block -match 'Backup target: .*\(([A-Za-z]:)\)') { $Matches[1] } else { '' })
    if (-not $newest -or $t -gt $newest.time) { $newest = [pscustomobject]@{ time = $t; target = $target } }
  }
  return $newest
}
function Get-NewestBackup { return (Read-Backups (Invoke-Native $Wbadmin @('get', 'versions')).text) }
# A full backup of the board to the drive of the last one, in a window of its own: it takes about an hour.
function Start-Backup {
  Step 'Full backup of the board'
  $last = Get-NewestBackup
  if (-not $last -or -not $last.target) { Stop-Here 'no earlier backup names a drive. Make the first one with Windows Backup, then this menu can repeat it.' }
  $line = "& '$Wbadmin' start backup -backupTarget:$($last.target) -allCritical -include:C: -quiet; Write-Host ''; Write-Host 'The backup has ended. Close this window, and look at the boxes in the menu.'"
  $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($line))
  Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-NoExit', '-EncodedCommand', $encoded)
  Say "  started in a window of its own, to $($last.target), the drive of the last backup. It takes about an hour. Start no game meanwhile."
}
function Get-Safeguards {
  $since = Get-LastChange
  $rp = Get-NewestRestorePoint
  $bk = Get-NewestBackup
  return [pscustomobject]@{ since = $since; restore = $rp; backup = $bk
    restore_ok = [bool]($rp -and $rp.time -gt $since); backup_ok = [bool]($bk -and $bk.time -gt $since) }
}
function Assert-Safeguards {
  # The restore point is required; the full backup is optional (owner, 22-12-2026: it takes about an hour).
  Step 'Restore point'
  $g = Get-Safeguards
  $at = $g.since.ToString('dd-MM-yyyy HH:mm')
  if (-not $g.restore_ok) { Stop-Here "a restore point newer than the last driver change ($at) is missing. Nothing was changed. Make it in the menu first: P." }
  Say "  the restore point of $($g.restore.time.ToString('dd-MM-yyyy HH:mm')) is newer than the last driver change, $at"
  if ($g.backup_ok) { Say "  the backup of $($g.backup.time.ToString('dd-MM-yyyy HH:mm')) is newer too" } else { Say "  no full backup newer than $at (optional)" }
}
# The screen's scale as the person at the board sees it now. Windows' AppliedDPI changes only at the next sign-in.
function Get-ScreenScale {
  if (-not ('Bc250WindowsDriver.Screen' -as [type])) {
    Add-Type -Namespace Bc250WindowsDriver -Name Screen -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
[DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(long point, uint flags);
[DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr monitor, int kind, out uint x, out uint y);
'@
  }
  $old = [Bc250WindowsDriver.Screen]::SetThreadDpiAwarenessContext([IntPtr](-4))
  try {
    $x = [uint32]0; $y = [uint32]0
    if ([Bc250WindowsDriver.Screen]::GetDpiForMonitor([Bc250WindowsDriver.Screen]::MonitorFromPoint(0, 1), 0, [ref]$x, [ref]$y) -ne 0) { return $null }
    return [int][Math]::Round($x / 0.96)
  } finally { [void][Bc250WindowsDriver.Screen]::SetThreadDpiAwarenessContext($old) }
}
# The screen's name and how much of its EDID Windows got: Windows keeps a scale per EDID, so a TV that answers with
# 128 bytes in one start and 256 in another is two screens to it.
function Get-ScreenIdentity {
  $m = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction SilentlyContinue | Where-Object { $_.Active })
  if (-not $m.Count) { return 'no screen' }
  $id = $m[0].InstanceName -replace '_\d+\z', ''
  $edid = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\$id\Device Parameters" -Name EDID -ErrorAction SilentlyContinue).EDID
  $name = (@($m[0].UserFriendlyName | Where-Object { $_ }) | ForEach-Object { [char]$_ }) -join ''
  return "$name, EDID $(if ($edid) { "$($edid.Length) bytes" } else { 'not read' })"
}
function Get-Cores { return [int](@(Get-CimInstance Win32_Processor) | Measure-Object NumberOfCores -Sum).Sum }
# What the board should be after a driver change, read from the board itself.
function Show-Checks {
  Step 'Checks of the board'
  $b = Get-Binding
  $entry = @(Get-LibraryEntries | Where-Object { $b.inf_sha256 -and $_.bundle.inf_sha256 -ieq $b.inf_sha256 })
  Say "  driver: $(if ($entry.Count) { "$($entry[0].name) $($entry[0].version)" } elseif ($b.service -ieq $Service) { "bc250kmd, $($b.inf), not in the library" } else { "none, the GPU uses '$($b.service)'" })"
  $kept = Read-Kept
  $now = Get-OwnSettings
  if ($kept -and @($kept.settings | Where-Object { $_ }).Count) {
    foreach ($s in @($kept.settings | Where-Object { $_ })) {
      $r = @($now | Where-Object { $_.name -eq $s.name -and $_.path -eq $s.path })
      Say "  $($s.name) = $($s.value): $(if ($r.Count -and [string]$r[0].value -eq [string]$s.value) { 'yes' } elseif ($r.Count) { "NO, it is $($r[0].value)" } else { 'NO, the driver has its factory value' })"
    }
  } else { Say '  your own settings: none written down' }
  Say "  CPU cores: $(Get-Cores)"
  $scale = Get-ScreenScale
  Say "  display scale: $(if ($null -eq $scale) { 'not read' } elseif ($scale -eq 100) { '100%' } else { "$scale%, NOT 100%" })"
  Say "  screen: $(Get-ScreenIdentity)"
}
# For the driver's maker: the driver's own log and settings, Windows' warnings since the start and the install's log
# with these checks, in a folder per driver change. The user's and the computer's names are left out.
function Save-Evidence([string]$Name) {
  $dir = Join-Path $EvidenceDir ((Get-Date).ToString('yyyy-MM-dd_HH-mm-ss') + "_$Name")
  [void][IO.Directory]::CreateDirectory($dir)
  $mask = { param($t) ([string]$t) -replace [regex]::Escape($env:USERNAME), '<user>' -replace [regex]::Escape($env:COMPUTERNAME), '<computer>' }
  if (Test-Path -LiteralPath $Cli) {
    foreach ($p in @(@('driver-log.txt', @('log')), @('driver-settings.json', @('state', 'snapshot')), @('driver-dpm.txt', @('dpm')))) {
      [IO.File]::WriteAllText((Join-Path $dir $p[0]), (& $mask (Invoke-Native $Cli $p[1]).text))
    }
  }
  $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
  $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $boot; Level = 1, 2, 3 } -ErrorAction SilentlyContinue |
    ForEach-Object { "$($_.TimeCreated.ToString('s')) $($_.ProviderName) $($_.Id) $($_.Message -replace '\s+', ' ')" })
  [IO.File]::WriteAllText((Join-Path $dir 'windows-warnings.txt'), (& $mask ($events -join "`r`n")))
  if (Test-Path -LiteralPath $LogPath) { [IO.File]::WriteAllText((Join-Path $dir 'install.log'), (& $mask ([IO.File]::ReadAllText($LogPath)))) }
  Say "  saved for the driver's maker: $dir"
}

# ---- the guards every action passes ---------------------------------------------------------------------------
# The bundle: the one named with -From, else the one beside this script, else the chosen one of the library.
if ($From) { $Here = $From }
elseif (-not (Test-Path -LiteralPath (Join-Path $Here 'bundle.json'))) {
  $pick = @(Get-LibraryEntries | Where-Object { $_.version -eq (Read-Library).chosen })
  if (-not $pick.Count) { $pick = @(Get-LibraryEntries | Select-Object -Last 1) }
  if ($pick.Count) { $Here = $pick[0].folder }
}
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
  $policies = @(Get-CiPolicies)
  $trust = @($policies | Where-Object { [string]$_.FriendlyName -eq $TrustPolicyName })
  if (-not $trust.Count) { Say "  code integrity policy '$TrustPolicyName': not listed, among $($policies.Count) policies" }
  foreach ($p in $trust) { Say "  code integrity policy '$TrustPolicyName' ($($p.PolicyID)): signed $($p.IsSignedPolicy), enforced $($p.IsEnforced), authorized $($p.IsAuthorized)" }
  Say "  Windows can load the driver in this start: $((Get-LoadWay (Test-TestSigning) (Get-SecureBoot) $policies).line)"
  $sac = [Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CI\Policy', 'VerifiedAndReputablePolicyState', $null)
  Say "  Smart App Control value: $(if ($null -eq $sac) { 'absent' } else { $sac })"
  $g = Read-Values $GraphicsKey
  Say "  TdrDelay: $(if ($g.Contains('TdrDelay')) { $g['TdrDelay'] } else { 'absent' })"
  foreach ($a in @(Get-AudioRows)) { Say "  GPU audio $($a.instance): MSISupported $(if ($null -eq $a.value) { 'absent' } else { $a.value })" }
  foreach ($f in 'System32\vulkan-1.dll', 'SysWOW64\vulkan-1.dll') {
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

  Step 'Everything of the driver on the board'
  $all = @(Get-Traces)
  if (-not $all.Count) { Say '  nothing' }
  foreach ($l in $all) { Say "  $l" }
  Say-Next 'Status read. Nothing on the board was changed.'
}

# ---- remove ---------------------------------------------------------------------------------------------------
function Invoke-Remove {
  $rec = Read-Record
  Step 'Your own driver settings'
  Save-OwnSettings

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
  # The copy goes into the bundle folder, which is not part of the install.
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  foreach ($k in @(@($SoftwareKey, 'software'), @($SoftwareKeyWow, 'software-wow'))) {
    if (-not (Test-Path -LiteralPath $k[0])) { continue }
    $copy = Join-Path $Here "removed-$stamp-$($k[1]).reg"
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

  Step 'Registrations of the driver in Windows'
  foreach ($k in @(Get-AdapterKeyLeftovers)) {
    try { Remove-Item -LiteralPath $k -Recurse -Force -ErrorAction Stop; Say "  removed $(Format-Key $k)" }
    catch { Say "  NOT removed: $(Format-Key $k): $($_.Exception.Message)" }
    # A Parameters key that DefaultsV2 leaves empty goes too.
    $parent = Split-Path -Parent $k
    if ((Split-Path -Leaf $parent) -eq 'Parameters') {
      $pk = Get-Item -LiteralPath $parent -ErrorAction SilentlyContinue
      if ($pk -and $pk.ValueCount -eq 0 -and $pk.SubKeyCount -eq 0) { Remove-Item -LiteralPath $parent -Force; Say "  removed $(Format-Key $parent)" }
    }
  }
  foreach ($v in @(Get-RegistrationLeftovers)) {
    try { Remove-ItemProperty -LiteralPath $v.key -Name $v.name -ErrorAction Stop; Say "  removed $(Format-Key $v.key)\$($v.name)" }
    catch { Say "  NOT removed: $(Format-Key $v.key)\$($v.name): $($_.Exception.Message)" }
  }

  Step 'The task of the board test scripts'
  $bt = @(Get-BoardTasks)
  if (-not $bt.Count) { Say '  none' }
  foreach ($x in $bt) {
    try { Unregister-ScheduledTask -TaskName $x.TaskName -Confirm:$false -ErrorAction Stop; Say "  removed the task '$($x.TaskName)'" }
    catch { Say "  NOT removed: the task '$($x.TaskName)': $($_.Exception.Message)" }
  }

  Step 'Settings of every account'
  Invoke-UserHives {
    param($p, $root)
    if (-not $root) { Say "  NOT read: the registry of $($p.path)"; return }
    $k = "$root\Software\amdgpu-wddm"
    if (-not (Test-Path -LiteralPath $k)) { return }
    try { Remove-Item -LiteralPath $k -Recurse -Force -ErrorAction Stop; Say "  removed HKU\$($p.sid)\Software\amdgpu-wddm ($($p.path))" }
    catch { Say "  NOT removed: HKU\$($p.sid)\Software\amdgpu-wddm: $($_.Exception.Message)" }
  }

  Step 'Files of the driver: data, caches, logs and the Vulkan loader'
  $rec = Read-Record
  if ($rec -and $rec.PSObject.Properties['vulkan_loader'] -and $rec.vulkan_loader -and $rec.vulkan_loader.ran) {
    foreach ($d in 'System32', 'SysWOW64') { if ($rec.vulkan_loader.before.$d) { Say "  the Vulkan loader in $d stays: version $($rec.vulkan_loader.before.$d) was there before our install" } }
  } elseif (Test-Path -LiteralPath (Join-Path $env:windir 'System32\vulkan-1.dll')) { Say '  the Vulkan loader stays: our install did not put it on the board' }
  $paths = @($MachineFolders | Where-Object { Test-Path -LiteralPath $_ })
  $paths += @(Get-TempFiles (Join-Path $env:windir 'Temp'))
  foreach ($p in @(Get-Profiles)) {
    $paths += @($UserFolders | ForEach-Object { Join-Path $p.path $_ } | Where-Object { Test-Path -LiteralPath $_ })
    $paths += @(Get-TempFiles (Join-Path $p.path 'AppData\Local\Temp'))
  }
  $paths += @(Get-OurLoaderFiles)
  if (Test-Path -LiteralPath $BoardMemoryKey) { $paths += $BoardMemoryKey }
  $atRestart = @()
  if (-not $paths.Count) { Say '  none' }
  else {
    $r = Remove-AsSystem $paths
    Say "  deleted as SYSTEM, task result $($r.code)"
    foreach ($p in $paths) {
      if (-not (Test-Path -LiteralPath $p)) { Say "  removed: $p" }
      elseif ($r.state[$p] -eq 'restart') { Say "  in use, goes at the restart: $p"; $atRestart += $p }
      else { Say "  NOT removed: $p" }
    }
  }

  # The check comes before our data folder goes: the record in it names what our install put on the board, such as
  # the Vulkan loader. Without it, the check would not see those files.
  Step 'What is left'
  $left = @(Get-Traces | Where-Object { $_ -ne "folder $DataDir" })
  if (-not $left.Count) { Say '  nothing of the driver is left on the board' }
  foreach ($l in $left) {
    if ($atRestart -contains ($l -replace '\A(file|folder) ', '')) { Say "  LEFT, goes at the restart: $l" } else { Say "  LEFT: $l" }
  }

  # What Windows deletes at the restart needs no second remove. $stays is what does.
  $later = @($left | Where-Object { $atRestart -contains ($_ -replace '\A(file|folder) ', '') })
  $stays = @($left | Where-Object { $later -notcontains $_ })

  # Our own data folder goes last: the install's log, its record and the repair record. It stays while a next remove
  # is needed, because that one needs the record. A repair keeps it, because its record says which part comes next.
  if ($script:Repairing) { if (Test-Path -LiteralPath $RecordPath) { Remove-Item -LiteralPath $RecordPath -Force } }
  else {
    Step 'Our data folder'
    if (-not (Test-Path -LiteralPath $DataDir)) { Say "  no $DataDir" }
    elseif ($stays.Count) { Say "  kept $DataDir`: the next remove needs the record in it"; $stays += @("folder $DataDir") }
    else {
      try { Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction Stop; Say "  removed $DataDir" }
      catch { Say "  NOT removed: ${DataDir}: $($_.Exception.Message)"; $stays += @("folder $DataDir") }
    }
  }
  Say ''
  Say '  not ours, and as they were: test signing, Secure Boot and the code integrity policies'
  if (Test-Path -LiteralPath $KeptPath) { Say "  kept for the next install: your own driver settings, in $KeptPath" }
  Say "  the log of this remove: $LogPath"
  Say ''
  if ($script:Repairing) { return }
  if ($stays.Count) {
    $what = if ($stays.Count -eq 1) { '1 thing is left' } else { "$($stays.Count) things are left" }
    Say-Next "Removed, but $what. Restart the board now, then run remove again."
  }
  elseif ($later.Count) {
    $what = if ($later.Count -eq 1) { '1 thing was in use. Windows deletes it' } else { "$($later.Count) things were in use. Windows deletes them" }
    Say-Next "Removed. $what at the restart. Restart the board now, with Restart and not with Shut down. You do not have to run remove again."
  }
  else { Say-Next "Removed. Nothing of the driver is left. Restart the board now$(if ($restart) { ' (Windows asked for it)' }). The GPU then runs on Microsoft Basic Display Adapter." }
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

# The Vulkan loader, vulkan-1.dll: 64-bit in System32, 32-bit in SysWOW64. Windows has none of its own, and four of
# the driver's libraries load it. The bundle carries LunarG's Vulkan Runtime installer from upstream's release.
# It runs only when a loader is missing or older than the one it brings. By upstream's installer: /S runs it
# silently, it never replaces a newer loader, and it replaces a loader in use at the next start. Its exit codes are
# not documented, so the files decide the result. It has no uninstaller. Our record names the folders that had no
# loader before it ran, and remove deletes the loader's files there again.
$LoaderFiles = @('System32\vulkan-1.dll', 'SysWOW64\vulkan-1.dll')
function Get-LoaderVersion([string]$File) {
  $p = Join-Path $env:windir $File
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
  $i = (Get-Item -LiteralPath $p).VersionInfo
  return New-Object Version $i.FileMajorPart, $i.FileMinorPart, $i.FileBuildPart, $i.FilePrivatePart
}
function Get-LoaderNeeds([version]$Shipped) {
  return @($LoaderFiles | Where-Object { $v = Get-LoaderVersion $_; $null -eq $v -or $v -lt $Shipped })
}
function Invoke-VulkanLoader($Rec) {
  $vl = $Bundle.vulkan_loader
  if (-not $vl) { Say '  this bundle holds no Vulkan loader installer'; return }
  $shipped = [version]$vl.version
  foreach ($f in $LoaderFiles) { $v = Get-LoaderVersion $f; Say "  ${f}: $(if ($v) { $v } else { 'absent' })" }
  if (-not @(Get-LoaderNeeds $shipped).Count) { Say "  both are $shipped or newer: nothing to install"; return }
  $exe = Join-Path $Here ($vl.path -replace '/', '\')
  $sig = Get-AuthenticodeSignature -LiteralPath $exe
  if ([string]$sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch '\ACN="?LunarG, Inc\."?,') {
    Stop-Here "the signature of $($vl.path) is '$($sig.Status)', not a valid one of LunarG, Inc. The loader was not installed. Run remove to take the rest away."
  }
  # What was there before, written down before the run: a resumed install keeps the first record.
  if (-not $Rec.PSObject.Properties['vulkan_loader'] -or -not $Rec.vulkan_loader) {
    $before = [ordered]@{}
    foreach ($d in 'System32', 'SysWOW64') { $v = Get-LoaderVersion "$d\vulkan-1.dll"; $before[$d] = $(if ($v) { [string]$v } else { $null }) }
    Set-RecordValue $Rec 'vulkan_loader' ([pscustomobject]@{ version = [string]$shipped; ran = $true; before = [pscustomobject]$before })
    Save-Record $Rec
  }
  Say "  running $($vl.path) /S, signed by LunarG, Inc."
  $p = Start-Process -FilePath $exe -ArgumentList '/S' -PassThru -WindowStyle Hidden
  if (-not $p.WaitForExit(300000)) { Say '  WARNING: the installer did not end within 5 minutes' }
  else { Say "  the installer ended with exit code $($p.ExitCode)" }
  $pending = @()
  try { $pending = @((Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations | Where-Object { $_ -match '(?i)\\(System32|SysWOW64)\\vulkan-1\.dll\z' }) } catch { }
  foreach ($f in $LoaderFiles) { $v = Get-LoaderVersion $f; Say "  ${f}: $(if ($v) { $v } else { 'absent' })" }
  $left = @(Get-LoaderNeeds $shipped)
  if (-not $left.Count) { Say "  the Vulkan loader is $shipped or newer" }
  elseif ($pending.Count) { Say '  Windows replaces the loader at the next restart, which the install needs anyway' }
  else { Say "  WARNING: $($left -join ' and ') is still missing or older than $shipped. Direct3D 11, OpenGL and the desktop path need it. Run install again, or install KhronosGroup.VulkanRT with winget." }
}

function Invoke-Install {
  $stateSteps = -not $NoStateSteps
  Step 'Checks before any change'
  Test-Bundle
  Say '  the bundle is complete'
  $problems = @()
  $way = Get-BoardLoadWay
  if ($way.way -eq 'none') { $problems += "Windows does not load the driver in this start. Test signing is off, and the other way is closed: $($way.problems -join ' ')" }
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
  Say "  Windows can load the driver $($way.line)"
  if ($way.way -eq 'policy') { Say '  Windows trusts the policy only after a reset of Windows. The finish shows whether the driver started.' }
  Say "  the driver store holds no other bc250kmd package, the GPU uses '$($b.service)'"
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

  Step 'The Vulkan loader'
  Invoke-VulkanLoader $rec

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
  Say "  Windows can load the driver in this start: $((Get-BoardLoadWay).line)"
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

  Step 'Your own driver settings'
  $back = Restore-OwnSettings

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
  # A finish that runs again leaves the fan alone too.
  if ($back -contains '|FanMode' -or $rec.phase -eq 'finished') { Say '  the fan keeps your own setting' }
  else {
    $n = Invoke-Native $Cli @('fan', 'auto', 'store')
    Say ("  bc250kmd_cli fan auto store: exit $($n.code): " + ($n.text -replace "`n", ' | '))
  }
  $control = 'HKCU:\Software\amdgpu-wddm\Control'
  if (-not (Test-Path -LiteralPath $control)) { New-Item -Path $control -Force | Out-Null }
  Set-ItemProperty -LiteralPath $control -Name RecordRecentLaunches -Value 0 -Type DWord
  $list = Join-Path $env:LOCALAPPDATA 'amdgpu-wddm\recent-launches.txt'
  if (Test-Path -LiteralPath $list) { Remove-Item -LiteralPath $list -Force }
  Say '  RecordRecentLaunches 0 for this account, and no list of started programs'

  Step 'What the driver''s programs need from Windows'
  foreach ($f in 'System32\vulkan-1.dll', 'SysWOW64\vulkan-1.dll') {
    $p = Join-Path $env:windir $f
    Say "  ${f}: $(if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { 'ABSENT' })"
  }

  $rec.phase = 'finished'; Save-Record $rec
  Say ''
  if ($script:Repairing) { return }
  if ($back.Count) { Say-Next "Finished. The GPU runs bc250-windows-driver $($Bundle.version). Your own settings are back. Restart the board once more, choice 7 of the menu: they count from the next start."; return }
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
    Set-LibraryValue 'last_change' (Get-Date).ToString('o')
    Show-Checks; Save-Evidence (Get-TesterName $Bundle)
    Say-Next 'The repair is done. The PATH change counts for programs started after the next restart.'
  }
}

# ---- menu: the actions without a command to type --------------------------------------------------------------
# A line in a color of its own, wrapped like Show.
function Show-In([string]$Text, [ConsoleColor]$Color) {
  foreach ($l in (Format-Lines $Text)) { Write-Host ($Margin + $l) -ForegroundColor $Color }
}
# The top line: the driver the GPU runs, its clock limit, the CU unlock and the CPU's cores.
function Get-GpuLine($Running) {
  $b = Get-Binding
  $own = Get-OwnSettings
  $limit = @($own | Where-Object { $_.name -eq 'DpmMaxMHz' -and -not $_.path })
  $cu = @($own | Where-Object { $_.name -eq 'CuMode' -and -not $_.path })
  $driver = $(if ($Running.Count) { "$($Running[0].name) $($Running[0].version) $(if ($Running[0].approved) { 'approved' } else { 'Beta' })" }
    elseif ($b.service -ieq $Service) { 'bc250kmd, not in the library' } else { 'no bc250kmd driver' })
  return "GPU: $driver | $(if ($limit.Count) { "$($limit[0].value) MHz" } else { 'factory clock' }) | CU unlock $(if ($cu.Count) { 'on' } else { 'off' }) | $(Get-Cores) cores"
}
function Show-Menu {
  # Each choice runs this script again in a process of its own, so that a step that stops leaves the menu open.
  # A choice that changes the board asks first. The numbers 2 to 7 follow the order of use: remove, restart,
  # install, restart, finish, restart. Every restart has a line of its own, so the list can be followed from top
  # to bottom. The last field: locked until the restore point is newer than the last driver change.
  $choices = [ordered]@{
    '1' = @('Status: read the board, change nothing', @('status'), $false, $false)
    'L' = @('Choose the driver to install', $null, $false, $false)
    'P' = @('Make a restore point', @('restore-point'), $false, $false)
    'K' = @('Start a backup (about an hour)', @('backup'), $false, $false)
    'A' = @('Add this bundle to the library', @('library-add'), $false, $false)
    '2' = @('Remove the running driver', @('remove'), $true, $true)
    '3' = @('Restart the board', $null, $true, $false)
    '4' = @('Install', @('install'), $true, $true)
    '5' = @('Restart the board', $null, $true, $false)
    '6' = @('Finish: your settings back, then the checks', @('finish'), $true, $false)
    '7' = @('Restart the board', $null, $true, $false)
    '8' = @('Other install: without the state steps', @('install', '-NoStateSteps'), $true, $true)
    '9' = @('Other install: carry over the settings', @('install', '-CarryOver'), $true, $true)
    '10' = @('Repair: install again from nothing, in 3 parts', @('repair'), $true, $true)
  }
  $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  # A window that fits the lines: 80 wide and 40 high, with room to scroll back. A console that does not take a
  # size keeps its own.
  try {
    $ui = $Host.UI.RawUI
    $high = [Math]::Min(44, $ui.MaxPhysicalWindowSize.Height)
    $ui.WindowSize = New-Object System.Management.Automation.Host.Size ([Math]::Min(80, $ui.WindowSize.Width)), ([Math]::Min($high, $ui.WindowSize.Height))
    $ui.BufferSize = New-Object System.Management.Automation.Host.Size 80, 3000
    $ui.WindowSize = New-Object System.Management.Automation.Host.Size 80, $high
  } catch { }
  # This script's own bundle, when it runs from one: it can go into the library.
  $mine = $(if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'bundle.json')) { Get-Content -LiteralPath (Join-Path $PSScriptRoot 'bundle.json') -Raw | ConvertFrom-Json } else { $null })
  while ($true) {
    $entries = @(Get-LibraryEntries)
    $chosen = @($entries | Where-Object { $_.version -eq (Read-Library).chosen })
    $b = Get-Binding
    $running = @($entries | Where-Object { $b.inf_sha256 -and $_.bundle.inf_sha256 -ieq $b.inf_sha256 })
    $g = Get-Safeguards
    $open = $g.restore_ok
    $add = [bool]($mine -and -not @($entries | Where-Object { $_.version -eq $mine.version }).Count)
    Show ''
    Show-In 'bc250-windows-driver: install menu (development)' White
    try { Show-In (Get-GpuLine $running) Gray } catch { Show-In "The GPU could not be read: $($_.Exception.Message)" Red }
    Show ''
    Show-In 'Driver library' White
    if (-not $entries.Count) { Show '  empty. Choose A to add this bundle.' }
    foreach ($e in $entries) {
      if (-not $Checked.ContainsKey($e.folder)) { $Checked[$e.folder] = (Get-BundleFaults $e.folder $e.bundle).Count }
      $files = $(if ($Checked[$e.folder]) { "$($Checked[$e.folder]) files NOT right" } else { "$(@($e.bundle.files).Count) files checked" })
      Show "  $($e.letter)  $($e.name)  $($e.version)  $(if ($e.approved) { 'approved' } else { 'Beta' })  $files$(if ($running.Count -and $running[0].version -eq $e.version) { '   (running now)' })"
    }
    if ($chosen.Count) { Show-In "  To install: $($chosen[0].letter)  $($chosen[0].name)" Yellow } else { Show-In '  To install: none chosen yet, choose L' Yellow }
    Show ''
    Show-In 'Before a change' White
    $since = $g.since.ToString('dd-MM-yyyy HH:mm')
    $rc = $(if ($g.restore_ok) { 'Green' } else { 'Red' }); $bc = $(if ($g.backup_ok) { 'Green' } else { 'DarkYellow' })
    Show-In "  [$(if ($g.restore_ok) { 'x' } else { ' ' })] Restore point     $(if ($g.restore) { $g.restore.time.ToString('dd-MM-yyyy HH:mm') } else { 'none' })" $rc
    if ($g.restore) { Show-In "      $($g.restore.text)" $rc }
    if ($g.restore -and -not $g.restore_ok) { Show-In "      older than the driver change of $since" $rc }
    Show-In "  [$(if ($g.backup_ok) { 'x' } else { ' ' })] Backup (optional) $(if ($g.backup) { "$($g.backup.time.ToString('dd-MM-yyyy HH:mm')) on $($g.backup.target)" } else { 'none' })" $bc
    if ($g.backup -and -not $g.backup_ok) { Show-In "      older than the driver change of $since" $bc }
    if (-not $open) { Show-In '      Remove and Install stay locked until the restore point is ticked.' Gray }
    Show ''
    foreach ($k in $choices.Keys) {
      if ($k -eq 'A' -and -not $add) { continue }
      $text = $(if ($k -eq '4' -and $chosen.Count) { "Install $($chosen[0].name)" } else { $choices[$k][0] })
      if ($choices[$k][3] -and -not $open) { Show-In ("  $($k.PadRight(3))$text".PadRight(56) + 'locked') DarkGray } else { Show "  $($k.PadRight(3))$text" }
    }
    Show '  Q  Close'
    $answer = (Read-Host ($Margin + 'Choose')).Trim().ToUpper()
    if ($answer -eq '') { continue }
    # Q closes the window too: the launcher keeps the console open after the script, so that a stop stays readable.
    if ($answer -eq 'Q') { [Environment]::Exit(0) }
    if (-not $choices.Contains($answer) -or ($answer -eq 'A' -and -not $add)) { Show "  '$answer' is not a choice"; continue }
    $choice = $choices[$answer]
    $label = $(if ($answer -eq '4' -and $chosen.Count) { "Install $($chosen[0].name)" } else { $choice[0] })
    if ($answer -eq 'L') {
      if (-not $entries.Count) { Show '  the library is empty'; continue }
      foreach ($e in $entries) { Show "  $($e.letter)  $($e.name)  $($e.version)" }
      $pick = (Read-Host ($Margin + 'Which one')).Trim().ToUpper()
      $hit = @($entries | Where-Object { $_.letter -eq $pick })
      if ($hit.Count) { Set-LibraryValue 'chosen' $hit[0].version; Write-Log "chosen to install: $($hit[0].name) $($hit[0].version)" } else { Show "  '$pick' is not in the library" }
      continue
    }
    if ($choice[3] -and -not $open) { Show '  locked: make a restore point (P) first. It must be newer than the last driver change.'; continue }
    if ($null -eq $choice[1]) {
      if (-not (Ask-YesNo 'Restart the board now? Save your work first.')) { Show '  no restart'; continue }
      & (Join-Path $env:SystemRoot 'System32\shutdown.exe') /r /t 5 /c 'bc250-windows-driver: restart from the install menu'
      Say-Next 'The board restarts in 5 seconds. Wait about 2 minutes after the start, then open this menu again.'
      Start-Sleep -Seconds 4
      [Environment]::Exit(0)
    }
    if ($answer -in @('4', '8', '9', '10') -and -not $chosen.Count) { Show '  choose the driver to install first: L'; continue }
    if ($choice[2] -and -not (Ask-YesNo "$label? This changes the board.")) { Show '  nothing was changed'; continue }
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath) + $choice[1]
    # The chosen version for every step but adding this script's own bundle.
    if ($answer -ne 'A' -and $chosen.Count) { $arguments += @('-From', $chosen[0].folder) }
    & $shell @arguments
    Show "  exit code $LASTEXITCODE"
  }
}

switch ($Action) {
  'status'  { Show-Status; Show-Checks }
  # A part that is run by itself ends a repair that was under way: its record would no longer be true.
  'remove'  { Assert-Safeguards; Clear-Repair; Invoke-Remove }
  'install' { Assert-Safeguards; Clear-Repair; Invoke-Install }
  'finish'  {
    $was = Read-Record
    Clear-Repair; Invoke-Finish
    # A second finish of the same driver is no new driver change.
    if (-not $was -or $was.phase -ne 'finished') { Set-LibraryValue 'last_change' (Get-Date).ToString('o') }
    Show-Checks; Save-Evidence (Get-TesterName $Bundle)
  }
  'repair'  { Assert-Safeguards; Invoke-Repair }
  'menu'    { Show-Menu }
  'library-add'   { Add-ToLibrary }
  'restore-point' { New-RestorePoint }
  'backup'        { Start-Backup }
}
