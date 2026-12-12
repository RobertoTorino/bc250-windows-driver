# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Saves the GPU driver's log at every restart and shutdown, and once after every start. The driver keeps its log in
# memory only, so a start loses the lines of the run before it. A scheduled task, "bc250 restart log", runs as SYSTEM:
#   - when Windows logs event 1074 (a program or a person asked for a restart or shutdown), right at its start
#   - 90 seconds after each start, which records the driver's "previous-end" value for the run before it
# Each run writes one file to C:\ProgramData\bc250-windows-driver\restart-log: <time>-<trigger>.txt with
# bc250kmd_cli log, log summary and health read. Nothing is deleted, the files stay until a person removes them.
# Run in an administrator PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File restart-log.ps1 install    the task and its worker script
#   powershell -ExecutionPolicy Bypass -File restart-log.ps1 status     the task, its last run and the saved files
#   powershell -ExecutionPolicy Bypass -File restart-log.ps1 remove     the task and the worker script; the saved files stay
#
# The task's own run is "restart-log.ps1 save <trigger>", from the copy in the folder above. Windows PowerShell 5.1.
param([Parameter(Position=0)][ValidateSet('install', 'status', 'remove', 'save')][string]$Action = 'status',
      [Parameter(Position=1)][string]$Trigger = 'manual')
$ErrorActionPreference = 'Stop'
$TaskName = 'bc250 restart log'
$Folder = Join-Path $env:ProgramData 'bc250-windows-driver\restart-log'
$Worker = Join-Path $Folder 'restart-log.ps1'
$Cli = Join-Path $env:ProgramFiles 'amdgpu-wddm\tools\bc250kmd_cli.exe'

function Assert-Admin {
  $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'run this in an administrator PowerShell' }
}

# The task as XML: Register-ScheduledTask has no event trigger of its own.
function Get-TaskXml {
  $run = "-NoProfile -ExecutionPolicy Bypass -File &quot;$Worker&quot; save task"
  @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Saves the GPU driver's log at each restart and after each start (bc250-windows-driver, board\restart-log.ps1)</Description></RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="System"&gt;&lt;Select Path="System"&gt;*[System[EventID=1074]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <BootTrigger><Delay>PT90S</Delay></BootTrigger>
  </Triggers>
  <Principals><Principal id="system"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
    <Priority>4</Priority>
  </Settings>
  <Actions Context="system">
    <Exec><Command>powershell.exe</Command><Arguments>$run</Arguments></Exec>
  </Actions>
</Task>
"@
}

switch ($Action) {
  'save' {
    # The task passes "task" for both of its triggers. An event 1074 of the last 30 seconds makes it a restart.
    $up = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    if ($Trigger -eq 'task') {
      $asked = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1074; StartTime = (Get-Date).AddSeconds(-30) } -MaxEvents 1 -ErrorAction SilentlyContinue)
      $Trigger = $(if ($asked.Count) { 'restart' } else { 'after-start' })
    }
    if (-not (Test-Path $Folder)) { New-Item -ItemType Directory -Force $Folder | Out-Null }
    $file = Join-Path $Folder ("{0}-{1}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $Trigger)
    $lines = @("time $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), started $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('yyyy-MM-dd HH:mm:ss')), up $([int]$up.TotalSeconds) s")
    foreach ($a in @(@('health', 'read'), @('log', 'summary'), @('log'))) {
      $lines += ''; $lines += "== bc250kmd_cli $($a -join ' ')"
      if (Test-Path $Cli) { $lines += @(& $Cli @a 2>&1 | ForEach-Object { [string]$_ }) } else { $lines += "no $Cli" }
    }
    [IO.File]::WriteAllLines($file, [string[]]$lines)
  }
  'install' {
    Assert-Admin
    New-Item -ItemType Directory -Force $Folder | Out-Null
    Copy-Item -LiteralPath $PSCommandPath -Destination $Worker -Force
    $xml = Join-Path $env:TEMP 'bc250-restart-log.xml'
    [IO.File]::WriteAllText($xml, (Get-TaskXml), [Text.Encoding]::Unicode)
    try { & schtasks.exe /Create /TN $TaskName /XML $xml /F | Out-Host; if ($LASTEXITCODE) { throw "schtasks /Create failed with $LASTEXITCODE" } }
    finally { Remove-Item -LiteralPath $xml -Force -ErrorAction SilentlyContinue }
    & $Worker save manual
    "installed. A test file was written now; the task saves the next one at the next restart: $Folder"
  }
  'status' {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $t) { "task '$TaskName': absent" } else {
      $i = $t | Get-ScheduledTaskInfo
      "task '$TaskName': $($t.State), last run $($i.LastRunTime), result $($i.LastTaskResult)"
    }
    "worker: $(if (Test-Path $Worker) { $Worker } else { 'absent' })"
    "saved files in ${Folder}:"
    Get-ChildItem -LiteralPath $Folder -Filter '*.txt' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { "  $($_.Name) ($($_.Length) bytes)" }
  }
  'remove' {
    Assert-Admin
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; "task removed" } else { 'no task' }
    if (Test-Path $Worker) { Remove-Item -LiteralPath $Worker -Force; 'worker script removed' }
    "the saved files stay in $Folder"
  }
}
