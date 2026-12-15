# SPDX-License-Identifier: GPL-3.0-or-later
# Starts GPU Driver Release Tool with the project's venv, .venv-windows, on the checkout it lives in. Each step that
# commits, pushes or releases runs only when you press its pill, and a step that reaches GitHub asks first.
#
#   dev\nrt\run.ps1            # open the window
#   dev\nrt\run.ps1 --list     # the next release: its version, its tag and what changed since the last one
$ErrorActionPreference = 'Stop'
$app = $PSScriptRoot
$repo = (Resolve-Path (Join-Path $app '..\..')).Path
if ($args -contains '-h' -or $args -contains '--help') {
    Get-Content -LiteralPath $PSCommandPath | Select-Object -Skip 1 -First 5 | ForEach-Object { $_ -replace '^# ?', '' }
    exit 0
}
$python = Join-Path $repo '.venv-windows\Scripts\python.exe'
if ($env:PYTHON) { $python = $env:PYTHON }
if (-not (Test-Path -LiteralPath $python)) {
    Write-Host "No venv in $repo. Create it from the repository's root:" -ForegroundColor Red
    Write-Host '  py -m venv .venv-windows; .venv-windows\Scripts\python.exe -m pip install -r requirements-dev.txt'
    exit 1
}
if ($args -contains '--list') {
    & $python (Join-Path $app 'gpu_driver_release_tool\plan.py')
    exit $LASTEXITCODE
}
Set-Location -LiteralPath $app
& $python -m gpu_driver_release_tool @args
exit $LASTEXITCODE
