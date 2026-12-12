# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Takes a picture of everything on the board where a driver install can leave something, and compares two pictures.
# Take one before an install and one after the remove: the comparison shows every file, key, value, task, service,
# certificate, setting and driver package that differs. That is the proof that remove leaves nothing behind.
#
#   powershell -ExecutionPolicy Bypass -File footprint.ps1 take <name>
#       writes the picture to the folder footprint-<name> beside this script. It changes nothing else on the board.
#   powershell -ExecutionPolicy Bypass -File footprint.ps1 compare <name before> <name after>
#       lists what is in one picture and not in the other, and writes the list to footprint-<before>-<after>.txt.
#
# Run it in an administrator PowerShell. A picture holds the whole registry of the computer and of every account,
# so it holds names and settings of the board: keep it on the board, or read it before you share it.
# Windows PowerShell 5.1.
param([Parameter(Position = 0, Mandatory = $true)][ValidateSet('take', 'compare')][string]$Action,
      [Parameter(Position = 1, Mandatory = $true)][string]$Name,
      [Parameter(Position = 2)][string]$Other = '')
$ErrorActionPreference = 'Stop'
if ($Name -notmatch '\A[A-Za-z0-9_-]+\z' -or ($Other -and $Other -notmatch '\A[A-Za-z0-9_-]+\z')) { throw 'a name holds only letters, digits, - and _' }

function Get-Folder([string]$N) { return Join-Path $PSScriptRoot "footprint-$N" }

# The heavy work is compiled C#: a picture holds millions of lines, and PowerShell loops take hours on them.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class Footprint {
  // Every file below a folder, as "path|size", to Depth levels. A folder that cannot be read is listed as such, and
  // the walk goes on. Links to other folders are listed and not followed.
  public static List<string> Files(string root, int depth) {
    List<string> found = new List<string>();
    Stack<KeyValuePair<DirectoryInfo, int>> stack = new Stack<KeyValuePair<DirectoryInfo, int>>();
    stack.Push(new KeyValuePair<DirectoryInfo, int>(new DirectoryInfo(root), 0));
    while (stack.Count > 0) {
      KeyValuePair<DirectoryInfo, int> item = stack.Pop();
      try {
        foreach (FileInfo f in item.Key.EnumerateFiles()) found.Add(f.FullName + "|" + f.Length);
        foreach (DirectoryInfo d in item.Key.EnumerateDirectories()) {
          found.Add(d.FullName + "\\|dir");
          if (item.Value + 1 < depth && (d.Attributes & FileAttributes.ReparsePoint) == 0)
            stack.Push(new KeyValuePair<DirectoryInfo, int>(d, item.Value + 1));
        }
      } catch (Exception) { found.Add(item.Key.FullName + "\\|not readable"); }
    }
    return found;
  }

  // A .reg export as one line per value: "[key]|name=data". Long values that reg.exe breaks over lines are joined.
  // A key that starts with from is written as starting with to.
  public static List<string> Registry(string file, string from, string to) {
    List<string> found = new List<string>();
    string key = null;
    StringBuilder pending = null;
    foreach (string raw in File.ReadLines(file, Encoding.Unicode)) {
      string line;
      if (pending != null) {
        pending.Append(raw.TrimStart());
        if (raw.EndsWith("\\")) { pending.Length -= 1; continue; }
        line = pending.ToString(); pending = null;
      } else if (raw.EndsWith("\\")) {
        pending = new StringBuilder(raw, 0, raw.Length - 1, raw.Length * 4); continue;
      } else line = raw;
      if (line.StartsWith("[") && line.EndsWith("]")) {
        key = line.Substring(1, line.Length - 2);
        if (from.Length > 0 && key.StartsWith(from, StringComparison.OrdinalIgnoreCase)) key = to + key.Substring(from.Length);
        found.Add("[" + key + "]");
      } else if (line.Length > 0 && key != null) found.Add("[" + key + "]|" + line);
    }
    return found;
  }

  // Writes the lines sorted, each once, and returns how many.
  public static int Save(string path, IEnumerable<string> lines) {
    SortedSet<string> set = new SortedSet<string>(StringComparer.Ordinal);
    foreach (string l in lines) if (!string.IsNullOrEmpty(l)) set.Add(l);
    File.WriteAllLines(path, set, new UTF8Encoding(false));
    return set.Count;
  }

  // The lines of file a that are not in file b, in the order of file a.
  public static List<string> Only(string a, string b) {
    HashSet<string> other = new HashSet<string>(File.ReadLines(b), StringComparer.Ordinal);
    List<string> found = new List<string>();
    foreach (string l in File.ReadLines(a)) if (!other.Contains(l)) found.Add(l);
    return found;
  }
}
'@

function Save-Lines([string]$Folder, [string]$File, $Lines) {
  if ($Lines -isnot [System.Collections.Generic.List[string]]) { $Lines = [string[]]@($Lines) }
  $n = [Footprint]::Save((Join-Path $Folder $File), $Lines)
  Write-Host "  $File`: $n lines, $([int]$script:Clock.Elapsed.TotalSeconds) seconds"
}

function Invoke-Take {
  $me = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'run this in an administrator PowerShell' }
  $folder = Get-Folder $Name
  if (Test-Path -LiteralPath $folder) { throw "$folder exists already: take another name" }
  [void][IO.Directory]::CreateDirectory($folder)
  $script:Clock = [Diagnostics.Stopwatch]::StartNew()
  $temp = Join-Path $folder 'export.reg'

  # The registry: the computer's two hives, and every account's hive. A hive that is not loaded is loaded for the
  # export and unloaded after it.
  Write-Host 'registry'
  $reg = New-Object System.Collections.Generic.List[string]
  foreach ($h in 'HKLM\SOFTWARE', 'HKLM\SYSTEM') {
    & reg.exe export $h $temp /y | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "reg export $h failed" }
    $reg.AddRange([Footprint]::Registry($temp, '', ''))
  }
  foreach ($k in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList')) {
    $sid = $k.PSChildName
    $path = [Environment]::ExpandEnvironmentVariables([string](Get-ItemProperty -LiteralPath $k.PSPath).ProfileImagePath)
    $loaded = Test-Path -LiteralPath "Registry::HKEY_USERS\$sid"
    $hive = "HKU\$sid"
    if (-not $loaded) {
      $dat = Join-Path $path 'NTUSER.DAT'
      if (-not (Test-Path -LiteralPath $dat)) { continue }
      $hive = 'HKU\footprint'
      & reg.exe load $hive $dat 2>&1 | Out-Null
      if ($LASTEXITCODE -ne 0) { $reg.Add("[HKEY_USERS\$sid]|not readable"); continue }
    }
    try {
      & reg.exe export $hive $temp /y | Out-Null
      if ($LASTEXITCODE -eq 0) { $reg.AddRange([Footprint]::Registry($temp, 'HKEY_USERS\footprint', "HKEY_USERS\$sid")) }
      else { $reg.Add("[HKEY_USERS\$sid]|not readable") }
    } finally {
      if (-not $loaded) { [GC]::Collect(); & reg.exe unload $hive 2>&1 | Out-Null }
    }
  }
  Remove-Item -LiteralPath $temp -Force
  Save-Lines $folder 'registry.txt' $reg

  # The files: where a driver, its installer or its user-mode drivers can write.
  Write-Host 'files'
  $files = New-Object System.Collections.Generic.List[string]
  $w = $env:windir
  foreach ($r in @(@('C:\', 1), @($env:ProgramData, 99), @($env:ProgramFiles, 99), @(${env:ProgramFiles(x86)}, 99),
                   @("$w\System32", 1), @("$w\SysWOW64", 1), @("$w\System32\drivers", 99), @("$w\System32\DriverStore\FileRepository", 2),
                   @("$w\INF", 1), @("$w\Temp", 99), @("$w\ServiceState", 99), @("$w\System32\config\systemprofile\AppData", 99),
                   @("$w\ServiceProfiles", 99))) {
    if (Test-Path -LiteralPath $r[0]) { $files.AddRange([Footprint]::Files($r[0], $r[1])) }
  }
  foreach ($p in @(Get-ChildItem -LiteralPath 'C:\Users' -Directory -Force)) {
    $files.AddRange([Footprint]::Files($p.FullName, 1))
    $a = Join-Path $p.FullName 'AppData'
    if (Test-Path -LiteralPath $a) { $files.AddRange([Footprint]::Files($a, 99)) }
  }
  Save-Lines $folder 'files.txt' $files

  # The rest: tasks, services, devices, driver packages, certificates, the machine's variables and the start options.
  Write-Host 'tasks, services, devices, packages, certificates, variables, start options'
  Save-Lines $folder 'tasks.txt' (Get-ScheduledTask | ForEach-Object { "$($_.TaskPath)$($_.TaskName)|$((@($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" })) -join '; ')" })
  Save-Lines $folder 'services.txt' (@(Get-CimInstance Win32_SystemDriver) + @(Get-CimInstance Win32_Service) | ForEach-Object { "$($_.Name)|$($_.StartMode)|$($_.PathName)" })
  Save-Lines $folder 'devices.txt' (Get-CimInstance Win32_PnPSignedDriver | ForEach-Object { "$($_.DeviceID)|$($_.DriverProviderName)|$($_.DriverVersion)|$($_.InfName)" })
  Save-Lines $folder 'packages.txt' (& pnputil.exe /enum-drivers | Where-Object { $_ -match ':' } | ForEach-Object { $_.Trim() })
  Save-Lines $folder 'certificates.txt' (Get-ChildItem Cert:\LocalMachine -Recurse | Where-Object { $_.Thumbprint } | ForEach-Object { "$($_.PSParentPath -replace '^.*::', '')|$($_.Thumbprint)|$($_.Subject)" })
  Save-Lines $folder 'variables.txt' ([Environment]::GetEnvironmentVariables('Machine').GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
  Save-Lines $folder 'boot.txt' ((& bcdedit.exe /enum all) + (& bcdedit.exe /enum firmware) | Where-Object { $_ -and $_ -notmatch '\A-+\z' })
  Write-Host "the picture is in $folder"
}

function Invoke-Compare {
  $a = Get-Folder $Name; $b = Get-Folder $Other
  foreach ($f in $a, $b) { if (-not (Test-Path -LiteralPath $f)) { throw "no picture $f" } }
  $report = New-Object System.Collections.Generic.List[string]
  $report.Add("footprint: $Name compared with $Other")
  $total = 0
  foreach ($part in 'registry', 'files', 'tasks', 'services', 'devices', 'packages', 'certificates', 'variables', 'boot') {
    $gone = [Footprint]::Only((Join-Path $a "$part.txt"), (Join-Path $b "$part.txt"))
    $new = [Footprint]::Only((Join-Path $b "$part.txt"), (Join-Path $a "$part.txt"))
    $report.Add(''); $report.Add("== $part`: $($new.Count) only in $Other, $($gone.Count) only in $Name")
    foreach ($l in $new) { $report.Add("+ $l") }
    foreach ($l in $gone) { $report.Add("- $l") }
    $total += $new.Count + $gone.Count
  }
  $out = Join-Path $PSScriptRoot "footprint-$Name-$Other.txt"
  [IO.File]::WriteAllLines($out, [string[]]$report, (New-Object Text.UTF8Encoding $false))
  Write-Host "$total differences, listed in $out"
}

if ($Action -eq 'take') { Invoke-Take } else {
  if (-not $Other) { throw 'compare takes two names: the picture before and the picture after' }
  Invoke-Compare
}
