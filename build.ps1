# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the BC-250's kernel driver bc250kmd.sys from upstream's source (D-Ogi/amdgpu-wddm) with the patches in
# the folder "patches". Nothing of upstream's source is in this repository: the script downloads it at the pinned
# commit. Run in PowerShell 7:
#   pwsh -File build.ps1
#       downloads the source when it is not there yet, unpacks a fresh copy, applies the patches, then compiles and
#       links with upstream's own build script. Then it makes the driver package: upstream's payload\kmd from the
#       release zip of the same tag, with our bc250kmd.sys and the eight AMD firmware files, a new catalog and the
#       signature of the certificate "BC-250 driver test signing" in this user's certificate store. Last it makes
#       the bundle, the folder that goes to the board: the package, the certificate, install.ps1, the tools and the Secure Boot loader bc250-sbl.efi.
#   pwsh -File build.ps1 -Flavour lab
#       the same build with upstream's raw test commands in the kernel driver and in bc250kmd_cli.exe, for the
#       driver's developer. It has a folder and a version of its own, and leaves the normal build as it is. The
#       user-mode files are the same in both: upstream publishes no lab files.
#   pwsh -File build.ps1 -PatchesOnly
#       stops after the patches: the check that they still apply to the pinned commit. It needs no WDK, no compiler
#       and no certificate, so CI runs it.
#   pwsh -File build.ps1 -PatchesOnly -TryCommit <commit>
#       the same check against another commit of upstream's, such as a new release. It unpacks into a folder of
#       its own and removes it afterward, so the source of the pin stays as it is.
#   pwsh -File build.ps1 -Check
#       builds nothing: lists what the build needs, and for each whether it is there.
#   pwsh -File build.ps1 -Menu
#       a menu with the choices above, so that nothing has to be typed. build.cmd starts it on a double-click.
# The build only makes files. It installs nothing, and the driver never runs on the development machine.
# Downloads and output go beside the repository: <Root>\ref, <Root>\scratch and <Root>\toolchain. The WDK and SDK
# NuGet packages must be in <Root>\toolchain\nuget, as upstream's docs/build.md describes.
param([string]$Root = (Split-Path -Parent $PSScriptRoot), [switch]$PatchesOnly, [switch]$Check, [switch]$Menu, [string]$TryCommit = '',
  [ValidateSet('release', 'lab')][string]$Flavour = 'release')
$ErrorActionPreference = 'Stop'
# The pin. Commit is the one upstream's tag names. Msvc is the compiler version, as VC\Tools\MSVC names its folder.
$Tag = 'v0.7.216.122-tester.39v10'
$Commit = 'e5210d3a93f61b0c64e2f0c20817f640b3ab3b44'
$UpstreamVersion = '0.7.216.122-tester.39v10'
if ($TryCommit) {
  if (-not $PatchesOnly) { throw '-TryCommit goes with -PatchesOnly: only the pinned commit is built' }
  if ($TryCommit -notmatch '\A[0-9a-f]{40}\z') { throw "-TryCommit takes a full commit ID, 40 hexadecimal characters" }
  $Commit = $TryCommit
}
# Our version: upstream's four numbers, so that every part of the package agrees on them, with our own label.
# Build counts our builds of this pin.
$Build = 7
$Lab = $Flavour -eq 'lab'
$Version = ($UpstreamVersion -split '-')[0] + "-bc250.$Build" + $(if ($Lab) { '.lab' })
$DeviceLabel = 'bc250-windows-driver'
$Msvc = '14.44.35207'
$KitVersion = '10.0.26100.0'
# The linux-firmware commit the eight AMD firmware files come from. Upstream's source names the same commit, and
# the build stops when the two differ.
$FirmwareCommit = '2b8daaf611fbade74f26a5b58ec1defe6a02f5e0'
# Upstream's release zip of the same tag, for the user-mode files. The SHA-256 is the one in its nagi-update.json.
$ReleaseZip = Join-Path $Root "ref\amdgpu-wddm-release\amdgpu-wddm-tester-$UpstreamVersion.zip"
$ReleaseSha256 = '18D346B041738AB85C9D68292E2B94233E624BEEB1990B2E7B5DE643C932E992'
$CertSubject = 'CN=BC-250 driver test signing'

$Zip = Join-Path $Root "ref\amdgpu-wddm-$Commit.zip"
$Work = Join-Path $Root 'scratch\bc250-windows-driver'
$Src = Join-Path $Work $(if ($TryCommit) { 'src-try' } elseif ($Lab) { 'src-lab' } else { 'src' })
$Out = Join-Path $Work $(if ($Lab) { 'out-lab' } else { 'out' })
$Kits = Join-Path $Root 'toolchain\nuget'
$Inf2Cat = Join-Path $Kits "microsoft.windows.wdk.x64\c\bin\$KitVersion\x86\Inf2Cat.exe"
$SignTool = Join-Path $Kits "microsoft.windows.sdk.cpp\c\bin\$KitVersion\x64\signtool.exe"
# Windows' own tar. In Git Bash, Git's tar comes first on the PATH, and it takes the C: of a path for a host.
$Tar = Join-Path $env:SystemRoot 'System32\tar.exe'

if ($Menu) {
  # Each choice runs this script again in a process of its own, so that a build that stops leaves the menu open.
  $choices = [ordered]@{ '1' = @('Check what the build needs', '-Check'); '2' = @('Check the patches only', '-PatchesOnly'); '3' = @('Build', $null)
    'L' = @("Build the lab version, for the driver's developer", @('-Flavour', 'lab')) }
  while ($true) {
    ''
    "bc250-windows-driver $Version"
    foreach ($k in $choices.Keys) { "  $k  $($choices[$k][0])" }
    '  4  Open the bundle folder'
    '  5  Check the text and grammar'
    '  6  Check the dependencies: there, newer versions, upstream and known vulnerabilities'
    '  7  View the wiki on this computer'
    '  8  Commit and push, after the checks, and wait for CI'
    '  9  Release: tag this commit and publish the release'
    '  Q  Close'
    $answer = (Read-Host 'Choose').Trim().ToUpper()
    if ($answer -eq 'Q' -or $answer -eq '') { return }
    if ($answer -eq '4') {
      $b = Join-Path $Out 'bundle'
      if (Test-Path $b) { Invoke-Item $b } else { "  there is no bundle yet: $b" }
    } elseif ($answer -eq '8' -or $answer -eq '9') {
      & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'tools\release.ps1') $(if ($answer -eq '8') { 'push' } else { 'release' })
      "  $(if ($LASTEXITCODE -eq 0) { 'done' } else { "stopped, exit code $LASTEXITCODE" })"
    } elseif ($answer -eq '7') {
      # A window of its own, so that the menu goes on while the wiki is served.
      Start-Process pwsh -ArgumentList '-NoProfile', '-File', (Join-Path $PSScriptRoot 'tools\wiki.ps1')
      '  the wiki opens in the browser. Close its window to stop it.'
    } elseif ($answer -eq '5' -or $answer -eq '6') {
      if ($answer -eq '5') { & python -B (Join-Path $PSScriptRoot 'tools\text_check.py') }
      else { & python -B (Join-Path $PSScriptRoot 'tools\check_deps.py') --all }
      "  $(if ($LASTEXITCODE -eq 0) { 'done' } else { "stopped, exit code $LASTEXITCODE" })"
    } elseif ($choices.Contains($answer)) {
      $more = @(); if ($choices[$answer][1]) { $more = @($choices[$answer][1]) }
      & pwsh -NoProfile -File $PSCommandPath -Root $Root @more
      "  $(if ($LASTEXITCODE -eq 0) { 'done' } else { "stopped, exit code $LASTEXITCODE" })"
    } else { "  '$answer' is not a choice" }
  }
}

if ($Check) {
  # The same places the build looks in, and nothing else. The compiler is found as upstream's build script finds it.
  $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
  $cl = $null
  if (Test-Path $vswhere) {
    $cl = & $vswhere -all -products * -property installationPath | ForEach-Object { Join-Path $_ "VC\Tools\MSVC\$Msvc\bin\Hostx64\x64\cl.exe" } |
      Where-Object { Test-Path $_ } | Select-Object -First 1
  }
  $certs = @(Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq $CertSubject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) } | Sort-Object NotBefore -Descending)
  $patches = @(Get-ChildItem (Join-Path $PSScriptRoot 'patches') -Filter *.patch)
  $needed = @(
    @('PowerShell 7', ($PSVersionTable.PSVersion.Major -ge 7), [string]$PSVersionTable.PSVersion),
    @('git', [bool](Get-Command git -ErrorAction SilentlyContinue), 'applies the patches'),
    @('tar', (Test-Path $Tar), 'unpacks the source'),
    @('python', [bool](Get-Command python -ErrorAction SilentlyContinue), 'fetches the firmware'),
    @('the WDK package', (Test-Path (Join-Path $Kits 'microsoft.windows.wdk.x64')), $Kits),
    @('Inf2Cat', (Test-Path $Inf2Cat), $Inf2Cat),
    @('signtool', (Test-Path $SignTool), $SignTool),
    @("MSVC $Msvc", [bool]$cl, $(if ($cl) { $cl } else { 'not installed' })),
    @('the certificate', [bool]$certs.Count, $(if ($certs.Count) { "$CertSubject, thumbprint $($certs[0].Thumbprint)" } else { "$CertSubject, with its private key, in this user's store" })),
    @('the patches', [bool]$patches.Count, "$($patches.Count) in the folder patches"))
  $missing = 0
  'needed:'
  foreach ($n in $needed) { if (-not $n[1]) { $missing++ }; "  {0,-8} {1,-18} {2}" -f $(if ($n[1]) { 'there' } else { 'MISSING' }), $n[0], $n[2] }
  'downloaded by the build when it is not there:'
  foreach ($d in @(@("upstream's source", $Zip), @("upstream's release zip", $ReleaseZip))) { "  {0,-8} {1,-22} {2}" -f $(if (Test-Path $d[1]) { 'there' } else { 'not yet' }), $d[0], $d[1] }
  $bj = Join-Path $Out 'bundle\bundle.json'
  "the bundle: $(if (Test-Path $bj) { "version $((Get-Content $bj -Raw | ConvertFrom-Json).version), in $(Split-Path $bj)" } else { 'not built yet' })"
  if ($missing) { "$missing missing: the build cannot run"; exit 1 }
  'everything the build needs is there'
  return
}

if (-not $PatchesOnly -and -not (Test-Path (Join-Path $Kits 'microsoft.windows.wdk.x64'))) { throw "$Kits holds no WDK package: see upstream's docs/build.md, Prerequisites" }

"version: $Version, from upstream's $Tag, commit $Commit"
if (-not (Test-Path $Zip)) {
  New-Item -ItemType Directory -Force (Split-Path $Zip) | Out-Null
  "  downloading to $Zip"
  Invoke-WebRequest "https://github.com/D-Ogi/amdgpu-wddm/archive/$Commit.zip" -OutFile $Zip
}
# GitHub writes the commit into the archive's comment. A zip of another commit stops here.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [IO.Compression.ZipFile]::OpenRead($Zip); $comment = $z.Comment; $z.Dispose()
if ($comment -ne $Commit) { throw "$Zip is not commit $Commit, its comment says '$comment'" }

"unpack: a fresh copy in $Src"
New-Item -ItemType Directory -Force $Work | Out-Null
if (Test-Path $Src) { Remove-Item $Src -Recurse -Force }
New-Item -ItemType Directory -Force $Src | Out-Null
# The archive holds one top folder, which is left out of the paths. The folders the kernel driver's build never
# reads stay packed: they are most of the archive.
& $Tar -xf $Zip -C $Src --strip-components=1 --exclude='*/evidence/*' --exclude='*/experiments/*' --exclude='*/compute/*' --exclude='*/docs/*'
if ($LASTEXITCODE -ne 0) { throw "unpacking $Zip failed ($LASTEXITCODE)" }
if (-not (Test-Path (Join-Path $Src 'driver\kmd\build.ps1'))) { throw "$Zip holds no driver\kmd\build.ps1" }

"patches"
Push-Location $Src
try {
  foreach ($p in Get-ChildItem (Join-Path $PSScriptRoot 'patches') -Filter *.patch | Sort-Object Name) {
    # No line-ending conversion: a patch carries the line endings of the file it changes.
    & git -c core.autocrlf=false apply --whitespace=nowarn $p.FullName
    if ($LASTEXITCODE -ne 0) { throw "$($p.Name) does not apply to commit $Commit" }
    "  applied $($p.Name)"
  }
} finally { Pop-Location }
if ($PatchesOnly) {
  # A file a virus scanner still reads stays, and the next try removes the folder before it unpacks.
  if ($TryCommit) { try { Remove-Item $Src -Recurse -Force } catch { } }
  "patches only: every patch applies to commit $Commit"
  return
}

"compile and link, with upstream's driver\kmd\build.ps1"
if (Test-Path $Out) { Remove-Item $Out -Recurse -Force }
& pwsh -NoProfile -File (Join-Path $Src 'driver\kmd\build.ps1') -Kits $Kits -Out $Out -CompileOnly -MsvcVersion $Msvc -PackageVersion $Version -Flavour $Flavour |
  Where-Object { $_ -match '^(msvc:|flavour|stack budget|flavour gate|compiled)|error|warning|failed|rc-header' }
if ($LASTEXITCODE -ne 0) { throw "upstream's build script failed ($LASTEXITCODE)" }
$sys = Join-Path $Out 'bc250kmd.unsigned.sys'
if (-not (Test-Path $sys)) { throw "the build wrote no $sys" }
"built: $sys"
"  SHA-256 $((Get-FileHash $sys -Algorithm SHA256).Hash), $((Get-Item $sys).Length) bytes"

"firmware: the eight AMD files, with upstream's tools\firmware\fetch_firmware.py"
$Fw = Join-Path $Root 'ref\linux-firmware\amdgpu'
$pin = Get-Content (Join-Path $Src 'tools\firmware\cyan_skillfish2.json') -Raw | ConvertFrom-Json
if ($pin.commit -ne $FirmwareCommit) { throw "the source fetches the firmware at commit $($pin.commit), this script names $FirmwareCommit" }
& python -B (Join-Path $Src 'tools\firmware\fetch_firmware.py') fetch --out $Fw | ForEach-Object { "  $_" }
if ($LASTEXITCODE -ne 0) { throw "fetching the firmware failed ($LASTEXITCODE)" }
foreach ($f in $pin.files) {
  $p = Join-Path $Fw $f.name
  if (-not (Test-Path $p) -or (Get-FileHash $p -Algorithm SHA256).Hash -ine $f.sha256) { throw "firmware differs from upstream's pin: $($f.name)" }
}

"package: upstream's payload\kmd from the release zip, with our bc250kmd.sys and the firmware"
if (-not (Test-Path $ReleaseZip)) {
  New-Item -ItemType Directory -Force (Split-Path $ReleaseZip) | Out-Null
  "  downloading to $ReleaseZip"
  Invoke-WebRequest "https://github.com/D-Ogi/amdgpu-wddm/releases/download/$Tag/$(Split-Path -Leaf $ReleaseZip)" -OutFile $ReleaseZip
}
if ((Get-FileHash $ReleaseZip -Algorithm SHA256).Hash -ine $ReleaseSha256) { throw "$ReleaseZip is not the pinned release zip" }
$Pkg = Join-Path $Out 'package'
New-Item -ItemType Directory -Force $Pkg | Out-Null
$prefix = "amdgpu-wddm-tester-$UpstreamVersion/files/payload/kmd/"
$z = [IO.Compression.ZipFile]::OpenRead($ReleaseZip)
try {
  foreach ($e in $z.Entries | Where-Object { $_.FullName.StartsWith($prefix) -and -not $_.FullName.EndsWith('/') }) {
    $to = Join-Path $Pkg $e.FullName.Substring($prefix.Length).Replace('/', '\')
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $to, $true)
  }
} finally { $z.Dispose() }
if (-not (Test-Path (Join-Path $Pkg 'bc250kmd.inf'))) { throw "$ReleaseZip holds no $prefix" }
# Upstream's catalog names upstream's driver file, so it goes. Ours is made below.
Remove-Item (Join-Path $Pkg 'bc250kmd.cat') -Force
Copy-Item $sys (Join-Path $Pkg 'bc250kmd.sys') -Force
foreach ($f in $pin.files) { Copy-Item (Join-Path $Fw $f.name) $Pkg -Force }
# The INF: our name on the device, and our package in the comment that names the build. Each replacement must
# hit exactly once, or the release's INF is not the one this script knows.
$infPath = Join-Path $Pkg 'bc250kmd.inf'
$inf = [IO.File]::ReadAllText($infPath)
$edits = @(
  @('DeviceName  = "BC-250 GPU (amdgpu-wddm)"', "DeviceName  = `"BC-250 GPU ($DeviceLabel)`""),
  @('DeviceNameOberon = "AMD Oberon GPU (amdgpu-wddm)"', "DeviceNameOberon = `"AMD Oberon GPU ($DeviceLabel)`""))
foreach ($e in $edits) {
  if (([regex]::Matches($inf, [regex]::Escape($e[0]))).Count -ne 1) { throw "bc250kmd.inf: expected one '$($e[0])'" }
  $inf = $inf.Replace($e[0], $e[1])
}
$identity = [regex]'(?m)^; release \S+, bc250kmd\.sys SHA256 [0-9A-F]{64}, submitted driver payload SHA256 [0-9A-F]{64}'
if ($identity.Matches($inf).Count -ne 1) { throw "bc250kmd.inf: expected one identity comment of upstream's release" }
$inf = $identity.Replace($inf, "; bc250-windows-driver $Version, bc250kmd.sys built from upstream's $Tag with this project's patches")
[IO.File]::WriteAllText($infPath, $inf, (New-Object Text.UTF8Encoding $false))

"catalog and signature"
$cert = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq $CertSubject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) } | Sort-Object NotBefore -Descending | Select-Object -First 1
if (-not $cert) { throw "no certificate '$CertSubject' with a private key in this user's store" }
& $inf2cat "/driver:$Pkg" '/os:10_X64' | Where-Object { $_ -match 'error|warning|Signability|Catalog generation' } | ForEach-Object { "  $_" }
if ($LASTEXITCODE -ne 0) { throw "Inf2Cat failed ($LASTEXITCODE)" }
# The catalog is made before the driver file is signed: it holds the file's hash without its signature.
foreach ($f in 'bc250kmd.sys', 'bc250kmd.cat') {
  & $signtool sign /fd SHA256 /sha1 $cert.Thumbprint (Join-Path $Pkg $f) | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "signing $f failed ($LASTEXITCODE)" }
}
# The certificate goes beside the package, not into it: the catalog does not list it.
Export-Certificate -Cert $cert -FilePath (Join-Path $Out 'bc250-driver-test-signing.cer') | Out-Null
"package: $Pkg, $(@(Get-ChildItem $Pkg -Recurse -File).Count) files"
"  signed by '$CertSubject', thumbprint $($cert.Thumbprint)"
"  bc250kmd.sys SHA-256 $((Get-FileHash (Join-Path $Pkg 'bc250kmd.sys') -Algorithm SHA256).Hash)"

"bundle: what goes to the board"
# The package, the certificate, our install and the driver's tools from the release zip: its command-line program
# with its library, vulkaninfo, and upstream's state worker for the two state steps of the install.
$Bundle = Join-Path $Out 'bundle'
New-Item -ItemType Directory -Force (Join-Path $Bundle 'tools') | Out-Null
Copy-Item $Pkg (Join-Path $Bundle 'package') -Recurse
Copy-Item (Join-Path $Out 'bc250-driver-test-signing.cer') $Bundle
Copy-Item (Join-Path $PSScriptRoot 'install.ps1') $Bundle
Copy-Item (Join-Path $PSScriptRoot 'install.cmd') $Bundle
# Our scripts for tests on the board, in a folder of their own: the install copies only the driver's tools.
New-Item -ItemType Directory -Force (Join-Path $Bundle 'board') | Out-Null
foreach ($s in 'restart-log.ps1', 'refresh-test.ps1', 'footprint.ps1', 'capture.ps1', 'reset-kit.ps1', 'cu-unlock.ps1') { Copy-Item (Join-Path $PSScriptRoot "tools\board\$s") (Join-Path $Bundle 'board') }
"sbl: the Secure Boot loader, for a board whose BIOS has no Secure Boot"
# Built on Linux with gnu-efi and committed as a prebuilt binary with its checksum, the way the board files are
# kept. This build only checks it against its checksum and carries it to the board; it does not rebuild it, and it
# does not run its install: setting up Secure Boot with it is a separate, deliberate board step.
$SblSrc = Join-Path $PSScriptRoot 'bc250-sbl\board'
if (-not (Test-Path $SblSrc)) { throw "no bc250-sbl\board folder: the Secure Boot loader is missing" }
$sblEfi = Join-Path $SblSrc 'bc250-sbl.efi'; $sblSumFile = Join-Path $SblSrc 'bc250-sbl.efi.sha256'
if (-not (Test-Path $sblEfi) -or -not (Test-Path $sblSumFile)) { throw "bc250-sbl\board holds no bc250-sbl.efi and its .sha256" }
$sblWant = ((Get-Content $sblSumFile | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -First 1) -split '\s+')[0]
$sblHave = (Get-FileHash $sblEfi -Algorithm SHA256).Hash
if ($sblHave -ine $sblWant) { throw "bc250-sbl.efi is $sblHave, its .sha256 says $sblWant" }
$Sbl = Join-Path $Bundle 'sbl'
New-Item -ItemType Directory -Force $Sbl | Out-Null
Copy-Item (Join-Path $SblSrc '*') $Sbl -Recurse
# Our own files in the bundle are under the GPL: its text goes with them, beside upstream's LICENSE.md.
Copy-Item (Join-Path $PSScriptRoot 'LICENSE') $Bundle
"  bc250-sbl.efi SHA-256 $sblHave, with its install and verify scripts"
$files = "amdgpu-wddm-tester-$UpstreamVersion/files/"
$tools = 'bc250kmd_cli.exe', 'bc250control.dll', 'vulkaninfo.exe', 'amdgpu-state-installer.exe'
$z = [IO.Compression.ZipFile]::OpenRead($ReleaseZip)
try {
  foreach ($e in $z.Entries | Where-Object { -not $_.FullName.EndsWith('/') }) {
    if (-not $e.FullName.StartsWith($files)) { continue }
    $rel = $e.FullName.Substring($files.Length)
    if ($rel.StartsWith('payload/tools/') -and $tools -contains $rel.Substring(14)) { $to = Join-Path $Bundle "tools\$($rel.Substring(14))" }
    elseif ($rel -match '\Apayload/redist/VulkanRT-X64-[0-9.]+-Installer\.exe\z') { $to = Join-Path $Bundle "redist\$($rel.Substring(15))" }
    elseif ($rel -in 'LICENSE.md', 'NOTICE', 'THIRD-PARTY.md' -or $rel.StartsWith('licenses/')) { $to = Join-Path $Bundle $rel.Replace('/', '\') }
    else { continue }
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $to, $true)
  }
} finally { $z.Dispose() }
if ($Lab) {
  # Upstream's release zip has the release tools, which do not know the lab commands. Upstream's own script builds and
  # tests the lab ones, with the compiler of this build in place of upstream's clang.
  "lab tools: bc250kmd_cli.exe and bc250control.dll, with upstream's tools\win\bc250kmd_cli\build.ps1"
  $cli = Join-Path $Out 'cli'
  # One of upstream's tests wants this folder. Upstream's scripts take the newest compiler, so the copy gets ours.
  New-Item -ItemType Directory -Force (Join-Path $Root 'scratch\tmp') | Out-Null
  $finder = Join-Path $Src 'tools\build\umd-compiler.ps1'
  $text = [IO.File]::ReadAllText($finder)
  $newest = '$version = (Get-Content -LiteralPath $versionFile -Raw).Trim()'
  if (([regex]::Matches($text, [regex]::Escape($newest))).Count -ne 1) { throw "umd-compiler.ps1: expected one '$newest'" }
  [IO.File]::WriteAllText($finder, $text.Replace($newest, "`$version = '$Msvc'"))
  & pwsh -NoProfile -File (Join-Path $Src 'tools\win\bc250kmd_cli\build.ps1') -Kits $Kits -Out $cli -Lab -Compiler msvc -MsvcReason 'bc250-windows-driver builds with one compiler' |
    Where-Object { $_ -match '^(Visual Studio tools|  PASS|  FAIL|  PASS:)|error|failed' }
  if ($LASTEXITCODE -ne 0) { throw "building the lab tools failed ($LASTEXITCODE)" }
  foreach ($f in 'bc250kmd_cli.exe', 'bc250control.dll') { Copy-Item (Join-Path $cli $f) (Join-Path $Bundle "tools\$f") -Force }
}
foreach ($t in $tools) { if (-not (Test-Path (Join-Path $Bundle "tools\$t"))) { throw "$ReleaseZip holds no payload/tools/$t" } }
# LunarG's Vulkan Runtime installer, which upstream's release carries: Windows has no Vulkan loader of its own, and
# four of the driver's libraries load vulkan-1.dll. The install runs it when a loader is missing or older.
$loader = @(Get-ChildItem (Join-Path $Bundle 'redist') -Filter 'VulkanRT-X64-*-Installer.exe' -File -ErrorAction SilentlyContinue)
if ($loader.Count -ne 1) { throw "$ReleaseZip holds $($loader.Count) Vulkan Runtime installers in payload/redist, not 1" }
$loaderVersion = $loader[0].VersionInfo.FileVersion
if ($loader[0].Name -ne "VulkanRT-X64-$loaderVersion-Installer.exe") { throw "$($loader[0].Name) has the file version $loaderVersion" }
"  Vulkan loader: $($loader[0].Name)"
# The install checks every file against this list before it changes anything. The product version is the one the
# INF gives the driver, which the state worker must be told.
if ($inf -notmatch '(?m)^PackageProductVersion = "([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)"') { throw 'bc250kmd.inf: no PackageProductVersion' }
$product = $Matches[1]
$list = foreach ($f in Get-ChildItem $Bundle -Recurse -File | Where-Object { $_.FullName -ine (Join-Path $Bundle 'install.ps1') } | Sort-Object FullName) {
  [ordered]@{ path = $f.FullName.Substring($Bundle.Length + 1).Replace('\', '/'); sha256 = (Get-FileHash $f.FullName -Algorithm SHA256).Hash; size = $f.Length }
}
$record = [ordered]@{ schema = 1; version = $Version; upstream_tag = $Tag; upstream_commit = $Commit; product_version = $product
  inf_sha256 = (Get-FileHash (Join-Path $Bundle 'package\bc250kmd.inf') -Algorithm SHA256).Hash
  sys_sha256 = (Get-FileHash (Join-Path $Bundle 'package\bc250kmd.sys') -Algorithm SHA256).Hash
  certificate_thumbprint = $cert.Thumbprint
  vulkan_loader = [ordered]@{ path = "redist/$($loader[0].Name)"; version = $loaderVersion }
  files = @($list) }
[IO.File]::WriteAllText((Join-Path $Bundle 'bundle.json'), ($record | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
"bundle: $Bundle, $(@($list).Count) files and install.ps1"
# A new release can write to a new place. The build stops when install.ps1's remove does not know it.
& python -B (Join-Path $PSScriptRoot 'tools\check_remove.py') $Bundle
if ($LASTEXITCODE -ne 0) { throw 'the remove does not know every place of this release: see the lines above, then install.ps1 and tools\check_remove.py' }
# One file to carry to the board: the bundle folder as a zip, with the folder as its top entry.
$BundleZip = Join-Path $Out "bc250-windows-driver-$Version.zip"
if (Test-Path $BundleZip) { Remove-Item $BundleZip -Force }
Compress-Archive -Path $Bundle -DestinationPath $BundleZip
"one file for the board: $BundleZip, $([math]::Round((Get-Item $BundleZip).Length / 1MB, 1)) MB"
