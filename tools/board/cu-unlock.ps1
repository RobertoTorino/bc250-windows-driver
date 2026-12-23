# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# The CU unlock with this board's own masks, for a driver built with patches\0003-cu-unlock.patch. It does what
# bc250-cu-unlock.sh of bc250-bazzite does on Linux. This script only writes the driver's setting: the driver itself
# writes the masks to the GPU, at the end of its next start. Nothing changes on the running desktop.
# Run in an administrator PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 status                      the setting and the driver's log
#   powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 once -Results <file>        for the next start only
#   powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 install -Results <file>     at every start
#   powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 uninstall                   24 CUs from the next start
#
# <file> is the board's own results file, bc250-cu-unlock-results-<board>.json. -Masks 0x1f,0x1f,0x0f,0x1f names the
# masks by hand instead, in quotes. The order is SE0.SH0, SE0.SH1, SE1.SH0, SE1.SH1. Windows PowerShell 5.1.
param([Parameter(Position=0)][ValidateSet('status', 'once', 'install', 'uninstall')][string]$Action = 'status',
      [string]$Results = '', [string]$Masks = '')
$ErrorActionPreference = 'Stop'
$ServiceKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\bc250kmd'
$Key = "$ServiceKey\Parameters"
$Cli = Join-Path $env:ProgramFiles 'amdgpu-wddm\tools\bc250kmd_cli.exe'
$Rows = 'SE0.SH0', 'SE0.SH1', 'SE1.SH0', 'SE1.SH1'

function Get-WgpCount([int]$Mask) { $n = 0; for ($b = 0; $b -lt 8; $b++) { if ($Mask -band (1 -shl $b)) { $n++ } }; $n }

# "0x1f,0x1f,0x0f,0x1f" as four numbers. Every row needs 3, 4 or 5 of its 5 WGPs, as in bc250-cu-unlock.sh.
function ConvertTo-MaskList([string]$Text) {
  if ($Text -notmatch '\A0x[0-9a-fA-F]{1,2}(,0x[0-9a-fA-F]{1,2}){3}\z') { throw "masks must look like 0x0f,0x0f,0x0f,0x0f, not '$Text'" }
  $list = @($Text -split ',' | ForEach-Object { [Convert]::ToInt32($_.Substring(2), 16) })
  for ($i = 0; $i -lt 4; $i++) {
    if ($list[$i] -gt 31) { throw "$($Rows[$i]) has 5 WGPs, the mask $('0x{0:x2}' -f $list[$i]) names more" }
    if ((Get-WgpCount $list[$i]) -lt 3) { throw "$($Rows[$i]) needs at least 3 WGPs, the mask $('0x{0:x2}' -f $list[$i]) has fewer" }
  }
  $list
}

function Format-Masks([int[]]$List) { ($List | ForEach-Object { '0x{0:x2}' -f $_ }) -join ',' }
function Get-CuCount([int[]]$List) { $n = 0; foreach ($m in $List) { $n += 2 * (Get-WgpCount $m) }; $n }

# The masks of a results file: the ones tested together, only when that test passed and no WGP in them failed alone.
function Get-ResultMasks([string]$Path) {
  $r = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
  $f = $r.files
  if (-not $f.'umr-config' -or -not $f.'umr-runs.tsv') { throw "$Path has no test of the masks together" }
  if ($f.'umr-config' -notmatch '(?m)^BASE=(\S+)') { throw "$Path names no masks" }
  $text = $Matches[1].ToLowerInvariant()
  $list = ConvertTo-MaskList $text
  $last = @($f.'umr-runs.tsv' -split "\r?\n" | Where-Object { $_ } | ForEach-Object { , ($_ -split "\t") } |
    Where-Object { $_[3] -eq 'control' -and $_[4] -eq $text }) | Select-Object -Last 1
  if (-not $last -or $last[5] -ne 'PASS') { throw "$Path has no passed test of $text together" }
  foreach ($line in @("$($f.'bisect-runs.tsv')" -split "\r?\n" | Where-Object { $_ })) {
    $c = $line -split "\t"
    if ($c[3] -notmatch '\ASE([01])\.SH([01])\.WGP([0-4])\z' -or $c[5] -in 'PASS', 'ABORTED') { continue }
    $row = 2 * [int]$Matches[1] + [int]$Matches[2]
    if ($list[$row] -band (1 -shl [int]$Matches[3])) { throw "$Path has $($c[3]) in its masks, and a test of it gave $($c[5])" }
  }
  if ($f.'tools-wizard' -match '(?m)^level=(\d+)' -and [int]$Matches[1] -ne (Get-CuCount $list)) {
    throw "$Path says $($Matches[1]) CUs, its masks give $(Get-CuCount $list)"
  }
  $list
}

# One byte per row, SE0.SH0 in the lowest, as the driver reads it.
function ConvertTo-Packed([int[]]$List) { $List[0] -bor ($List[1] -shl 8) -bor ($List[2] -shl 16) -bor ($List[3] -shl 24) }
function ConvertFrom-Packed([int]$Value) { 0, 8, 16, 24 | ForEach-Object { ($Value -shr $_) -band 255 } }

function Get-Setting([string]$Name) {
  $p = Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue
  if ($p -and $p.PSObject.Properties[$Name]) { $p.$Name } else { $null }
}
function Remove-Setting([string]$Name) { if ($null -ne (Get-Setting $Name)) { Remove-ItemProperty -LiteralPath $Key -Name $Name } }

function Assert-Board {
  $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'run this in an administrator PowerShell' }
  if (-not @(Get-CimInstance Win32_VideoController | Where-Object { $_.PNPDeviceID -match 'VEN_1002&DEV_13FE' }).Count) { throw 'no BC-250 GPU (1002:13FE) on this computer' }
  if (-not (Test-Path -LiteralPath $Key)) { throw 'the driver bc250kmd is not installed' }
}

# Whether the installed driver file knows the setting. Upstream's own build and our older ones would ignore it.
function Test-DriverKnowsUnlock {
  $image = (Get-ItemProperty -LiteralPath $ServiceKey).ImagePath -replace '\A\\SystemRoot\\', "$env:SystemRoot\" -replace '\A\\\?\?\\', ''
  if ($image -match '\Asystem32\\') { $image = Join-Path $env:SystemRoot $image }
  [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($image)).Contains(("CuUnlockMasks".ToCharArray() -join "$([char]0)"))
}

function Show-Choice([int[]]$List) {
  "masks $(Format-Masks $List), $(Get-CuCount $List) CUs"
  $se0 = (Get-WgpCount $List[0]) + (Get-WgpCount $List[1]); $se1 = (Get-WgpCount $List[2]) + (Get-WgpCount $List[3])
  if ($se0 -ne $se1) { "the two shader engines run in step ($se0 and $se1 WGPs), so this runs about as fast as $(4 * [Math]::Min($se0, $se1)) CUs" }
}

if ($Action -in 'once', 'install') {
  if ([bool]$Results -eq [bool]$Masks) { throw 'name the results file with -Results, or the masks with -Masks' }
  Assert-Board
  if (-not (Test-DriverKnowsUnlock)) { throw 'the installed driver has no CU unlock of its own: install a build with 0003-cu-unlock.patch first' }
  $list = $(if ($Results) { Get-ResultMasks $Results } else { ConvertTo-MaskList $Masks })
  Show-Choice $list
  # The masks go first and come back last, so a stop halfway leaves 24 CUs.
  Remove-Setting 'CuUnlockMasks'
  if ($Action -eq 'once') {
    do { $request = Get-Random -Minimum 1 -Maximum 2147483647 } while ($request -eq (Get-Setting 'CuUnlockOnce'))
    New-ItemProperty -LiteralPath $Key -Name CuUnlockOnce -PropertyType DWord -Value $request -Force | Out-Null
  } else { Remove-Setting 'CuUnlockOnce' }
  New-ItemProperty -LiteralPath $Key -Name CuUnlockMasks -PropertyType DWord -Value (ConvertTo-Packed $list) -Force | Out-Null
  if ($Action -eq 'once') { 'set for the next start only. The start after it runs 24 CUs again.' } else { 'set for every start, from the next restart.' }
  'Restart the board, then run: cu-unlock.ps1 status'
} elseif ($Action -eq 'uninstall') {
  Assert-Board
  Remove-Setting 'CuUnlockMasks'
  Remove-Setting 'CuUnlockOnce'
  'removed. The board runs 24 CUs from the next restart.'
} else {
  Assert-Board
  $value = Get-Setting 'CuUnlockMasks'
  if ($null -eq $value) { 'setting: none, 24 CUs' } else {
    $list = @(ConvertFrom-Packed $value)
    "setting: $(Format-Masks $list), $(Get-CuCount $list) CUs, $(if (Get-Setting 'CuUnlockOnce') { 'for one start' } else { 'at every start' })"
  }
  if (-not (Test-DriverKnowsUnlock)) { 'the installed driver has no CU unlock of its own' }
  if (-not (Test-Path -LiteralPath $Cli)) { "no $Cli, so the log cannot be read" } else {
    'the driver since its start, the last line counts:'
    $lines = @(& $Cli log 2>&1 | ForEach-Object { [string]$_ } | Where-Object { $_ -match 'cuunlock:|cumode: applied' })
    if ($lines.Count) { $lines | ForEach-Object { "  $_" } } else { '  its log no longer holds the lines of its start' }
  }
}
