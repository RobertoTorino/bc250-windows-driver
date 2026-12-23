# SPDX-License-Identifier: GPL-3.0-or-later
# The two repeated steps of a release, each with its checks first and one question before anything is written.
# The build's menu starts them (build.cmd, choices 8 and 9), so no git or gh command has to be typed:
#   pwsh -File tools\release.ps1 push       runs the local checks, shows what changed, commits it as
#                                           "see changelog", pushes main, and waits for CI on that commit
#   pwsh -File tools\release.ps1 release    checks that main is clean, pushed and green in CI and that the tag is
#                                           new, builds, writes the release notes from the build's own facts,
#                                           then tags the commit, pushes the tag and makes the GitHub release
#   -DryRun                                 runs every check and shows each command instead of running it
# A release is source only: the tag and its notes. The notes give the SHA-256 of the unsigned bc250kmd.sys, which
# anyone who builds the tag can compare. Nothing is uploaded.
# The version is the one build.ps1 names. A new release of the same pin needs a higher $Build there first.
param([Parameter(Mandatory)][ValidateSet('push', 'release')][string]$Action, [switch]$DryRun)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$Branch = 'main'

function Stop-Here([string]$Text) { "STOPPED: $Text"; exit 2 }
# A command that writes: shown in a dry run, run otherwise. It stops the script when it fails.
function Invoke-Write([string]$File, [string[]]$Arguments) {
  $shown = "$File " + (($Arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' ')
  # A path under the temp folder holds the user's name, so it is shown without its folder.
  $shown = $shown.Replace([IO.Path]::GetTempPath(), '')
  if ($DryRun) { "  would run: $shown"; return }
  "  $shown"
  & $File @Arguments
  if ($LASTEXITCODE -ne 0) { Stop-Here "'$shown' failed with exit code $LASTEXITCODE" }
}
function Get-BuildValue([string]$Name) {
  $m = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'build.ps1')), "(?m)^\`$$Name = '?([^'\r\n]+?)'?\s*$")
  if (-not $m.Success) { Stop-Here "build.ps1 names no `$$Name" }
  return $m.Groups[1].Value
}
function Confirm-Step([string]$Question) {
  if ($DryRun) { Write-Host "  would ask: $Question (yes or no)"; return $true }
  Write-Host $Question
  while ($true) {
    $answer = (Read-Host 'Type yes or no').Trim().ToLower()
    if ($answer -eq 'yes') { return $true }
    if ($answer -eq 'no') { return $false }
    Write-Host "  '$answer' is neither. Type the whole word."
  }
}
function Get-Python {
  $venv = Join-Path $root '.venv-windows\Scripts\python.exe'
  if (-not (Test-Path $venv)) { Stop-Here 'the project has no venv yet. Choose "View the wiki" once, which makes it.' }
  return $venv
}
# The checks CI runs, here first: a push that fails in CI costs a second push.
function Invoke-LocalChecks {
  $python = Get-Python
  $checks = @(
    @('the rules', $python, @('-B', 'tools\check_repo.py')),
    @('the dependency list', $python, @('-B', 'tools\check_deps.py')),
    @('the writing rules', $python, @('-B', 'tools\text_check.py', '--rules-only')),
    @('the tests', $python, @('-B', '-m', 'pytest', 'tools\tests', '-q', '-p', 'no:cacheprovider')),
    @('the scripts, Windows PowerShell', 'powershell', @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools\check-scripts.ps1')),
    @('the scripts, PowerShell 7', 'pwsh', @('-NoProfile', '-File', 'tools\check-scripts.ps1')),
    @('the patches', 'pwsh', @('-NoProfile', '-File', 'build.ps1', '-PatchesOnly')))
  foreach ($c in $checks) {
    $said = & $c[1] @($c[2]) 2>&1
    if ($LASTEXITCODE -ne 0) { $said | Select-Object -Last 15 | ForEach-Object { "    $_" }; Stop-Here "the check of $($c[0]) failed. Nothing was committed." }
    "  passed: $($c[0])"
  }
}
# CI's result for one commit: 'success', 'failure', another conclusion, or 'none' when no run exists yet.
function Get-CiState([string]$Sha) {
  $runs = @(& gh run list --workflow ci.yml --commit $Sha --json status,conclusion,url 2>$null | ConvertFrom-Json)
  if (-not $runs.Count) { return @{ state = 'none'; url = '' } }
  if ($runs[0].status -ne 'completed') { return @{ state = 'running'; url = $runs[0].url } }
  return @{ state = [string]$runs[0].conclusion; url = $runs[0].url }
}
function Wait-Ci([string]$Sha) {
  "CI on commit $($Sha.Substring(0, 7)): waiting, up to 20 minutes"
  foreach ($i in 1..80) {
    $ci = Get-CiState $Sha
    if ($ci.state -notin @('none', 'running')) { return $ci }
    Start-Sleep -Seconds 15
  }
  return $ci
}

foreach ($tool in 'git', 'gh') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-Here "$tool is not on this computer" } }
if ((& git branch --show-current) -ne $Branch) { Stop-Here "the checkout is not on $Branch" }
$head = (& git rev-parse HEAD).Trim()

if ($Action -eq 'push') {
  'local checks'
  Invoke-LocalChecks
  $changes = @(& git status --short)
  $remote = ((& git ls-remote origin "refs/heads/$Branch") -split '\s+')[0]
  if (-not $changes.Count -and $remote -eq $head) { "nothing to commit, and $Branch is pushed already"; exit 0 }
  if ($changes.Count) {
    "what changed: $($changes.Count) entries"
    $changes | ForEach-Object { "  $_" }
    # One message for every commit, never typed: what changed is in the CHANGELOG.
    $message = 'see changelog'
    if (-not (Confirm-Step "Commit these $($changes.Count) entries as '$message' and push ${Branch}?")) { Stop-Here 'nothing was committed.' }
    Invoke-Write 'git' @('add', '-A')
    Invoke-Write 'git' @('commit', '-m', $message)
  } elseif (-not (Confirm-Step "Push ${Branch}?")) { Stop-Here 'nothing was pushed.' }
  # The wiki's address, set up once. Two settings on GitHub make it: the address itself, which GitHub serves from
  # what the Wiki workflow builds, and the Website field of the repository's About box, which links to it.
  $repo = (& gh repo view --json nameWithOwner --jq .nameWithOwner).Trim()
  $wiki = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'mkdocs.yml')), '(?m)^site_url:\s*(\S+)').Groups[1].Value
  if (-not $wiki) { Stop-Here 'mkdocs.yml names no site_url' }
  & gh api "repos/$repo/pages" 2>&1 | Out-Null
  $served = ($LASTEXITCODE -eq 0)
  $linked = ((& gh repo view --json homepageUrl --jq .homepageUrl).Trim() -eq $wiki)
  if ($served -and $linked) { "  the wiki's address is set up: $wiki" }
  elseif (Confirm-Step "The wiki's address $wiki is not set up yet. Set it up, and put it in About/Website?") {
    if (-not $served) { Invoke-Write 'gh' @('api', '-X', 'POST', "repos/$repo/pages", '-f', 'build_type=workflow', '--silent') }
    if (-not $linked) { Invoke-Write 'gh' @('repo', 'edit', $repo, '--homepage', $wiki) }
  }
  Invoke-Write 'git' @('push', 'origin', $Branch)
  if ($DryRun) { 'dry run: nothing was written'; exit 0 }
  $head = (& git rev-parse HEAD).Trim()
  $ci = Wait-Ci $head
  "CI: $($ci.state)  $($ci.url)"
  if ($ci.state -ne 'success') { exit 1 }
  exit 0
}

# release
$version = (Get-BuildValue 'UpstreamVersion').Split('-')[0] + '-bc250.' + (Get-BuildValue 'Build')
$tag = "v$version"
"release $tag"
$problems = @()
if (@(& git status --short).Count) { $problems += 'The checkout has changes that are not committed. Choose "Commit and push" first.' }
$remote = ((& git ls-remote origin "refs/heads/$Branch") -split '\s+')[0]
if ($remote -ne $head) { $problems += "$Branch on GitHub is not this commit. Choose `"Commit and push`" first." }
if (@(& git tag -l $tag).Count -or @(& git ls-remote --tags origin "refs/tags/$tag").Count) {
  $problems += "The tag $tag exists already. A new release of the same pin needs a higher `$Build in build.ps1."
}
& gh auth status 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { $problems += 'gh is not signed in to GitHub.' }
else {
  $ci = Get-CiState $head
  if ($ci.state -eq 'running') { $ci = Wait-Ci $head }
  if ($ci.state -ne 'success') { $problems += "CI on this commit is '$($ci.state)', not success. $($ci.url)" }
}
if ($problems.Count) {
  $problems | ForEach-Object { "  - $_" }
  if (-not $DryRun) { Stop-Here 'nothing was tagged.' }
  '  dry run: going on to show the rest'
}

'build: the tag is released with the hash of what it builds'
$work = Join-Path (Split-Path -Parent $root) 'scratch\bc250-windows-driver\out'
if (-not $DryRun) {
  & pwsh -NoProfile -File (Join-Path $root 'build.ps1') | Where-Object { $_ -match '^(version|built|bundle:)|SHA-256' } | ForEach-Object { "  $_" }
  if ($LASTEXITCODE -ne 0) { Stop-Here 'the build failed. Nothing was tagged.' }
}
$sys = Join-Path $work 'bc250kmd.unsigned.sys'
if (-not (Test-Path $sys)) { Stop-Here "there is no $sys. Build first." }
$hash = (Get-FileHash $sys -Algorithm SHA256).Hash

# The notes, from the build's own facts. The two Required Notice lines are the README's, word for word.
$notices = @(Get-Content (Join-Path $root 'README.md') | Where-Object { $_ -like 'Required Notice:*' })
if ($notices.Count -ne 2) { Stop-Here "README.md holds $($notices.Count) Required Notice lines, not 2" }
$patches = @(Get-ChildItem (Join-Path $root 'patches') -Filter *.patch | Sort-Object Name | ForEach-Object { "- ``$($_.Name)``" })
$notes = @(
  "The BC-250's GPU driver for Windows, built from the source of D-Ogi/amdgpu-wddm without its safeguards.",
  '',
  'This release is source only. It holds no driver file: you build the driver yourself, as the wiki describes.',
  '',
  '## What it builds',
  '',
  "- version ``$version``",
  "- upstream's tag ``$(Get-BuildValue 'Tag')``, commit ``$(Get-BuildValue 'Commit')``",
  "- compiler MSVC ``$(Get-BuildValue 'Msvc')``, kits ``$(Get-BuildValue 'KitVersion')``",
  "- firmware from linux-firmware, commit ``$(Get-BuildValue 'FirmwareCommit')``",
  "- SHA-256 of the unsigned ``bc250kmd.sys``: ``$hash``",
  '',
  'A build of this tag with that compiler gives the same unsigned file. Compare its SHA-256 with the one above.',
  '',
  '## The patches',
  '',
  $patches,
  '',
  'They take out the boot-loop guard, the desktop path closure, the clock closure and the graphics core fallback.',
  'The driver has no safeguards. Make a restorable backup of the board before every install.',
  '',
  '## License',
  '',
  "The patches are under the PolyForm Noncommercial License 1.0.0, upstream's license.",
  'Our own files are under GPL-3.0-or-later.',
  'This project is not upstream''s. Its builds are not releases of D-Ogi/amdgpu-wddm.',
  '',
  $notices[0],
  '',
  $notices[1]) | ForEach-Object { $_ }
$notesFile = Join-Path ([IO.Path]::GetTempPath()) "bc250-windows-driver-$tag-notes.md"
[IO.File]::WriteAllText($notesFile, ($notes -join "`n") + "`n", (New-Object Text.UTF8Encoding $false))
'the release notes:'
$notes | ForEach-Object { "  | $_" }

if (-not (Confirm-Step "Tag commit $($head.Substring(0, 7)) as $tag, push the tag and publish the release?")) {
  Remove-Item $notesFile -Force
  Stop-Here 'nothing was tagged.'
}
Invoke-Write 'git' @('tag', '-a', $tag, '-m', "bc250-windows-driver $version", $head)
Invoke-Write 'git' @('push', 'origin', $tag)
Invoke-Write 'gh' @('release', 'create', $tag, '--verify-tag', '--title', "bc250-windows-driver $version", '--notes-file', $notesFile)
Remove-Item $notesFile -Force
if ($DryRun) { 'dry run: nothing was written' } else { "released: $tag" }
