# SPDX-License-Identifier: GPL-3.0-or-later
# Reads every PowerShell script of the repository with PowerShell's own parser and lists the syntax errors. No
# script is run: install.ps1 never runs on a computer that is not a BC-250. Run it in both PowerShells, since
# install.ps1 is written for Windows PowerShell 5.1 and build.ps1 for PowerShell 7:
#   powershell -NoProfile -File tools\check-scripts.ps1
#   pwsh -NoProfile -File tools\check-scripts.ps1
# It also checks that a script the board runs is plain ASCII: Windows PowerShell reads a file without a byte order
# mark in the system's code page, so another character could change there.
# Exit code 0 when nothing is wrong, 1 otherwise.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$onBoard = @('install.ps1', 'tools\board\restart-log.ps1', 'tools\board\refresh-test.ps1', 'tools\board\footprint.ps1', 'tools\board\capture.ps1', 'tools\board\reset-kit.ps1', 'tools\board\cu-unlock.ps1')
$bad = 0
$scripts = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter *.ps1 | Where-Object { $_.FullName -notmatch '\\(\.git|\.venv[^\\]*|site)\\' })
foreach ($s in $scripts) {
  $name = $s.FullName.Substring($root.Length + 1)
  $tokens = $null; $errors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($s.FullName, [ref]$tokens, [ref]$errors)
  foreach ($e in @($errors)) { "${name}:$($e.Extent.StartLineNumber): $($e.Message)"; $bad++ }
  if ($onBoard -contains $name) {
    $high = @([IO.File]::ReadAllBytes($s.FullName) | Where-Object { $_ -gt 127 }).Count
    if ($high) { "${name}: $high bytes that are not ASCII"; $bad++ }
  }
}
"PowerShell $($PSVersionTable.PSVersion): $($scripts.Count) scripts, $bad problems"
if ($bad) { exit 1 }
