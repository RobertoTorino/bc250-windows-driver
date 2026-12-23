# SPDX-License-Identifier: GPL-3.0-or-later
# GPU Driver Release Tool's two scripts, which it runs from its pills. They ask nothing: the tool asks first.
#
#   pwsh -NoProfile -File dev\nrt\draft.ps1 checks   runs the checks CI runs, here, before the tool's git push
#   pwsh -NoProfile -File dev\nrt\draft.ps1 draft    builds, writes the release notes from the build's own facts,
#                                                    and makes the release a draft on GitHub on this commit
#
# The draft waits for the test on the BC-250. The tool's Publish makes it a release, and GitHub then makes its tag on
# the commit. A draft of the same tag that is there already is replaced. The notes are those of tools\release.ps1.
param([Parameter(Mandatory)][ValidateSet('checks', 'draft')][string]$Action)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $root
$Branch = 'main'

function Stop-Here([string]$Text) { "STOPPED: $Text"; exit 2 }
function Get-BuildValue([string]$Name) {
  $m = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'build.ps1')), "(?m)^\`$$Name = '?([^'\r\n]+?)'?\s*$")
  if (-not $m.Success) { Stop-Here "build.ps1 names no `$$Name" }
  return $m.Groups[1].Value
}
$python = Join-Path $root '.venv-windows\Scripts\python.exe'
if (-not (Test-Path $python)) { Stop-Here 'the project has no venv yet.' }

if ($Action -eq 'checks') {
  'local checks'
  $checks = @(
    @('the rules', $python, @('-B', 'tools\check_repo.py')),
    @('the dependency list', $python, @('-B', 'tools\check_deps.py')),
    @('the writing rules', $python, @('-B', 'tools\text_check.py', '--rules-only')),
    @('the tests', $python, @('-B', '-m', 'pytest', 'tools\tests', '-q', '-p', 'no:cacheprovider')),
    @('the scripts, Windows PowerShell', 'powershell', @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools\check-scripts.ps1')),
    @('the scripts, PowerShell 7', 'pwsh', @('-NoProfile', '-File', 'tools\check-scripts.ps1')),
    @('the patches', 'pwsh', @('-NoProfile', '-File', 'build.ps1', '-PatchesOnly')),
    # Beside the repository, as the build's output. Not --quiet: it hides the warnings --strict stops at.
    @('the wiki', $python, @('-B', '-m', 'mkdocs', 'build', '--strict', '--site-dir', (Join-Path (Split-Path -Parent $root) 'scratch\bc250-windows-driver\site'))))
  # Each development app's own tests
  foreach ($tests in @(Get-ChildItem (Join-Path $root 'dev') -Directory | ForEach-Object { Join-Path $_.FullName 'tests' } | Where-Object { Test-Path $_ })) {
    $app = Split-Path -Leaf (Split-Path -Parent $tests)
    $checks += , @("the tests of dev\$app", $python, @('-B', '-m', 'pytest', $tests, '-q', '-p', 'no:cacheprovider'))
  }
  foreach ($c in $checks) {
    $said = & $c[1] @($c[2]) 2>&1
    # On Windows the wiki's font plugin can trip over its own downloads while its cache is empty. That says nothing
    # about the wiki, and the next build finds the fonts there.
    for ($again = 1; $again -le 3 -and $LASTEXITCODE -ne 0 -and "$said" -match 'External asset path escapes'; $again++) {
      $said = & $c[1] @($c[2]) 2>&1
    }
    if ($LASTEXITCODE -ne 0) { $said | Select-Object -Last 15 | ForEach-Object { "    $_" }; Stop-Here "the check of $($c[0]) failed. Nothing was pushed." }
    "  passed: $($c[0])"
  }
  'local checks: all passed'
  exit 0
}

# draft
foreach ($tool in 'git', 'gh') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-Here "$tool is not on this computer" } }
if ((& git branch --show-current) -ne $Branch) { Stop-Here "the checkout is not on $Branch" }
$head = (& git rev-parse HEAD).Trim()
$version = (Get-BuildValue 'UpstreamVersion').Split('-')[0] + '-bc250.' + (Get-BuildValue 'Build')
$tag = "v$version"
"draft $tag on $($head.Substring(0, 7))"
$problems = @()
if (@(& git status --short).Count) { $problems += 'The checkout has changes that are not committed.' }
$remote = ((& git ls-remote origin "refs/heads/$Branch") -split '\s+')[0]
if ($remote -ne $head) { $problems += "$Branch on GitHub is not this commit." }
if (@(& git tag -l $tag).Count -or @(& git ls-remote --tags origin "refs/tags/$tag").Count) {
  $problems += "The tag $tag exists already. A new release of the same pin needs a higher `$Build in build.ps1."
}
& gh auth status 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { $problems += 'gh is not signed in to GitHub.' }
if ($problems.Count) { $problems | ForEach-Object { "  - $_" }; Stop-Here 'no draft was made.' }

'build: the release names the hash of what it builds'
& pwsh -NoProfile -File (Join-Path $root 'build.ps1') | Where-Object { $_ -match '^(version|built|bundle:)|SHA-256' } | ForEach-Object { "  $_" }
if ($LASTEXITCODE -ne 0) { Stop-Here 'the build failed. No draft was made.' }
$sys = Join-Path (Split-Path -Parent $root) 'scratch\bc250-windows-driver\out\bc250kmd.unsigned.sys'
if (-not (Test-Path $sys)) { Stop-Here "there is no $sys after the build." }
$hash = (Get-FileHash $sys -Algorithm SHA256).Hash

# The notes, from the build's own facts, as tools\release.ps1 writes them. The two Required Notice lines are the
# README's, word for word.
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

# A draft of this tag from before, which the test turned down: replaced by this one
$isDraft = (& gh release view $tag --json isDraft --jq .isDraft 2>$null)
if ($LASTEXITCODE -eq 0 -and "$isDraft".Trim() -ne 'true') { Remove-Item $notesFile -Force; Stop-Here "$tag is published already." }
if ($LASTEXITCODE -eq 0) {
  "  gh release delete $tag --yes (the draft from before)"
  & gh release delete $tag --yes
  if ($LASTEXITCODE -ne 0) { Remove-Item $notesFile -Force; Stop-Here "the draft from before could not be deleted." }
}
"  gh release create $tag --draft --target $($head.Substring(0, 7))"
& gh release create $tag --draft --target $head --title "bc250-windows-driver $version" --notes-file $notesFile
$code = $LASTEXITCODE
Remove-Item $notesFile -Force
if ($code -ne 0) { Stop-Here 'gh release create failed. No draft was made.' }
"draft: $tag. Test it on the BC-250, then Publish or Not OK in GPU Driver Release Tool."
