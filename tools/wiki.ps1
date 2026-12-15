# SPDX-License-Identifier: GPL-3.0-or-later
# Shows the wiki on this computer, without GitHub: it builds the pages from the folder "docs" and opens them in
# the browser, at http://127.0.0.1:8000/bc250-windows-driver/. Only this computer can reach that address. A page shows a change as soon
# as its file is saved. Close the window, or press Ctrl+C, to stop. wiki.cmd starts this script on a double-click:
#   pwsh -File tools\wiki.ps1
# The network is needed twice, both only once: for the venv with MkDocs when the project has none yet, and for the
# wiki's fonts, which the first build downloads into the folder ".cache". After that the wiki shows offline.
#   pwsh -File tools\wiki.ps1 -NoBrowser    the same, without opening the browser
param([switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$python = Join-Path $root '.venv-windows\Scripts\python.exe'
# A venv without MkDocs, as one whose install stopped halfway, gets the requirements too.
$ready = $false
if (Test-Path $python) { & $python -c 'import mkdocs' 2>$null; $ready = $LASTEXITCODE -eq 0 }
if (-not $ready) {
  'the venv: making .venv-windows with the wiki''s requirements (once)'
  if (-not (Test-Path $python)) {
    & py -m venv (Join-Path $root '.venv-windows')
    if ($LASTEXITCODE -ne 0) { throw "making the venv failed ($LASTEXITCODE)" }
  }
  & $python -m pip install -q -r (Join-Path $root 'requirements-dev.txt')
  if ($LASTEXITCODE -ne 0) { throw "installing the wiki's requirements failed ($LASTEXITCODE)" }
}
# A build first, so that the fonts are there before the pages are served. On Windows the build that downloads the
# fonts can stop on its path check, and the next one goes on with the fonts it has: three tries.
foreach ($try in 1..3) {
  $said = & $python -m mkdocs build --strict --site-dir (Join-Path $root 'site') 2>&1
  if ($LASTEXITCODE -eq 0) { break }
  if ($try -eq 3) { $said | Where-Object { "$_" -match 'ERROR|WARNING' } | ForEach-Object { "  $_" }; throw 'the wiki does not build' }
}
'the wiki: http://127.0.0.1:8000/bc250-windows-driver/  (Ctrl+C stops it)'
$open = @(); if (-not $NoBrowser) { $open = @('--open') }
& $python -m mkdocs serve @open --dev-addr 127.0.0.1:8000
