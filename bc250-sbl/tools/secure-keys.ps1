# SPDX-License-Identifier: GPL-3.0-or-later
# Makes what the Secure Boot answer of bc250-sbl.efi needs, on the build computer: our own two keys, the key lists
# for the board, and the signed Windows policy that names the driver's certificate. Nothing here runs on a board.
# Run it in Windows PowerShell or PowerShell 7:
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 status
#       shows the keys, the files and the backups. It changes nothing.
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 keys
#       makes the platform key (PK) and the key exchange key (KEK) in this user's certificate store, each once: a
#       key that is there is never made again. Their public halves go to the key folder as PK.cer and KEK.cer.
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 lists
#       writes pk.esl, kek.esl and db.esl to <key folder>\board\keys. db.esl holds the two Microsoft certificates
#       that sign Windows' boot manager, taken from the boot files of this Windows and known by their thumbprints.
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 policy [-Bundle <bundle folder>]
#       builds the policy 'BC-250 driver trust' from Windows' own template, names the driver's certificate as a
#       kernel signer and the KEK as the signer of updates, signs it with the KEK and writes it to
#       <key folder>\board as {identifier}.cip. The identifier is made once and kept, the version counts up.
#       -Bundle checks that the driver's certificate is the one that signed that bundle.
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 backup <folder>
#       asks for a password and writes the PK, the KEK and the driver's signing key, private halves included, to the
#       folder as .pfx files, with the public files beside them. It reads each file back. Name another drive.
#   powershell -ExecutionPolicy Bypass -File secure-keys.ps1 retire
#       removes the driver signing certificates of an older date from this user's certificate store, private keys
#       included. The one the build signs with stays. The public half of each is kept in <key folder>\retired.
#       A removed private key cannot be brought back.
# The private keys stay in the certificate store and in the backups. The key folder, C:\Projects\keys\bc250-secure-boot
# unless -KeyDir names another, is outside every repository: the script refuses a folder inside one. The folder
# <key folder>\board holds public files only, and is what goes to the board for board\install.ps1 keys and policy.
# With the KEK's private key, anyone can sign a policy that the board takes. Without it, the policy on a board can
# never be replaced. Every action adds what it prints to <key folder>\log.txt.
param([Parameter(Position=0)][string]$Action = '', [Parameter(Position=1)][string]$Value = '',
      [string]$KeyDir = 'C:\Projects\keys\bc250-secure-boot', [string]$Bundle = '', [string]$Root = '')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$PkSubject = 'CN=BC-250 Secure Boot PK'; $KekSubject = 'CN=BC-250 Secure Boot KEK'
$DriverSubject = 'CN=BC-250 driver test signing'          # as build.ps1 names it
$PolicyName = 'BC-250 driver trust'                       # as install.ps1 looks for it
$Store = 'Cert:\CurrentUser\My'
$Years = 15; $KeyBits = 2048
# The owner of a signature in a key list: ours, and Microsoft's own for its certificates.
$OwnerOurs = [guid]'bc250acf-1f1e-4c0d-9a51-0b0c250acf01'; $OwnerMicrosoft = [guid]'77fa9abd-0359-4d32-bd60-28f4e78f784b'
$X509Type = [guid]'a5c059a1-94e4-4aa7-87b5-ab155c2bf072'
# The certificates that sign Windows' boot manager. bc250-sbl.efi checks the boot manager against db.esl.
$BootCas = @(@{ Name = 'Microsoft Windows Production PCA 2011'; Thumbprint = '580A6F4CC4E4B669B9EBDC1B2B3E087B80D0678D' },
             @{ Name = 'Windows UEFI CA 2023'; Thumbprint = '45A0FA32604773C82433C3B7D59E7466B3AC0C67' })
$BootFiles = @((Join-Path $env:windir 'Boot\EFI\bootmgfw.efi'), (Join-Path $env:windir 'Boot\EFI_EX\bootmgfw_EX.efi'))
# The policy: Windows' template without these rule options, and without its part for user mode.
#   0 Enabled:UMCI, 2 Required:WHQL, 6 Enabled:Unsigned System Integrity Policy, 17 Enabled:Allow Supplemental Policies
$Template = Join-Path $env:windir 'schemas\CodeIntegrity\ExamplePolicies\DefaultWindows_Enforced.xml'
$DropOptions = @(0, 2, 6, 17)
$PolicyContent = '1.3.6.1.4.1.311.79.1'                   # the content type of a signed policy
# signtool, of the kit version that build.ps1 names, beside the repository.
$KitVersion = '10.0.26100.0'
if (-not $Root) { $Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) }
$SignTool = Join-Path $Root "toolchain\nuget\microsoft.windows.sdk.cpp\c\bin\$KitVersion\x64\signtool.exe"

# ---- bytes -------------------------------------------------------------------------------------------------------
# One UEFI signature list with one signature: the type, the sizes, the owner and the body. board\install.ps1 and
# bc250-sbl.efi read this layout, and test\make_fixtures.py writes the same.
function New-Esl([byte[]]$Body, [guid]$Owner, [guid]$Type = $X509Type) {
  $b = New-Object byte[] (44 + $Body.Length)
  $Type.ToByteArray().CopyTo($b, 0)
  [BitConverter]::GetBytes([uint32]$b.Length).CopyTo($b, 16)
  [BitConverter]::GetBytes([uint32](16 + $Body.Length)).CopyTo($b, 24)
  $Owner.ToByteArray().CopyTo($b, 28); $Body.CopyTo($b, 44)
  , $b
}
# The certificates inside the signatures of a signed program file.
function Get-PeCertificates([byte[]]$b) {
  $found = @()
  if (-not $b -or $b.Length -lt 0x40 -or $b[0] -ne 0x4D -or $b[1] -ne 0x5A) { return $found }
  $pe = [BitConverter]::ToInt32($b, 0x3C)
  if ($pe -lt 0 -or $pe + 24 + 240 -gt $b.Length) { return $found }
  $dir = $pe + 24 + $(if ([BitConverter]::ToUInt16($b, $pe + 24) -eq 0x20b) { 112 } else { 96 }) + 32
  $at = [BitConverter]::ToInt32($b, $dir); $end = $at + [BitConverter]::ToInt32($b, $dir + 4)
  while ($at -gt 0 -and $at + 8 -le $end -and $end -le $b.Length) {
    $len = [BitConverter]::ToInt32($b, $at); if ($len -lt 8 -or $at + $len -gt $end) { break }
    if ([BitConverter]::ToUInt16($b, $at + 6) -eq 2) {
      $blob = New-Object byte[] ($len - 8); [Array]::Copy($b, $at + 8, $blob, 0, $len - 8)
      $cms = New-Object Security.Cryptography.Pkcs.SignedCms
      try { $cms.Decode($blob); $found += @($cms.Certificates) } catch { }
    }
    $at += ($len + 7) -band -8
  }
  $found
}
# Who signed a signed policy, after a check of the signature itself.
function Get-PolicySigner([byte[]]$b) {
  $cms = New-Object Security.Cryptography.Pkcs.SignedCms; $cms.Decode($b); $cms.CheckSignature($true)
  [pscustomobject]@{ Thumbprint = $cms.SignerInfos[0].Certificate.Thumbprint; Content = $cms.ContentInfo.ContentType.Value }
}
function Get-FileSha([string]$f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower() }
# Whether a folder lies in a git repository: a private key never goes there.
function Test-InsideRepository([string]$Dir) {
  $d = [IO.Path]::GetFullPath($Dir)
  while ($d) {
    if (Test-Path -LiteralPath (Join-Path $d '.git')) { return $true }
    $up = Split-Path -Parent $d; if (-not $up -or $up -eq $d) { break }; $d = $up
  }
  $false
}

# ---- this computer -----------------------------------------------------------------------------------------------
function Assert-KeyDir {
  if (Test-InsideRepository $KeyDir) { throw "the key folder $KeyDir lies in a git repository. Nothing changed." }
  New-Item -ItemType Directory -Force $KeyDir | Out-Null
}
# The certificate of a subject that can sign: with its private key, not expired, the newest first. As build.ps1.
function Get-StoreCert([string]$Subject) {
  @(Get-ChildItem $Store | Where-Object { $_.Subject -eq $Subject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) } | Sort-Object NotBefore -Descending) | Select-Object -First 1
}
function Read-Record {
  $f = Join-Path $KeyDir 'record.json'
  if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Raw | ConvertFrom-Json }
  else { [pscustomobject]@{ schema = 1; policy_id = ''; policy_version = 0; policy_driver = ''; policy_kek = ''; backups = @() } }
}
function Save-Record($Record) { [IO.File]::WriteAllText((Join-Path $KeyDir 'record.json'), ($Record | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false)) }
function Get-BootCa([string]$Thumbprint) {
  foreach ($f in $BootFiles) {
    if (-not (Test-Path -LiteralPath $f)) { continue }
    $c = @(Get-PeCertificates ([IO.File]::ReadAllBytes($f)) | Where-Object { $_.Thumbprint -eq $Thumbprint })
    if ($c.Count) { return $c[0] }
  }
}

function Invoke-Keys {
  Assert-KeyDir
  foreach ($k in @(@('PK', $PkSubject, 'Custom'), @('KEK', $KekSubject, 'CodeSigningCert'))) {
    $c = Get-StoreCert $k[1]
    if ($c) { "$($k[0]): there already, not made again. $($k[1]), thumbprint $($c.Thumbprint), until $($c.NotAfter.ToString('dd-MM-yyyy'))" }
    else {
      $c = New-SelfSignedCertificate -Type $k[2] -Subject $k[1] -CertStoreLocation $Store -KeyAlgorithm RSA -KeyLength $KeyBits -HashAlgorithm SHA256 -KeyExportPolicy Exportable -KeyUsage DigitalSignature -NotAfter (Get-Date).AddYears($Years)
      "$($k[0]): made. $($k[1]), thumbprint $($c.Thumbprint), RSA $KeyBits, until $($c.NotAfter.ToString('dd-MM-yyyy'))"
    }
    [IO.File]::WriteAllBytes((Join-Path $KeyDir "$($k[0]).cer"), $c.Export('Cert'))
  }
  if (-not @((Read-Record).backups).Count) { "No backup of the private keys yet: run 'backup <folder>' before anything goes to a board." }
}

function Invoke-Lists {
  Assert-KeyDir
  $pk = Get-StoreCert $PkSubject; $kek = Get-StoreCert $KekSubject
  if (-not $pk -or -not $kek) { throw "the PK or the KEK is not in this user's certificate store. Run 'keys' first. Nothing changed." }
  $db = @()
  foreach ($ca in $BootCas) {
    $c = Get-BootCa $ca.Thumbprint
    if (-not $c) { throw "the certificate '$($ca.Name)' ($($ca.Thumbprint)) is in none of the boot files of this Windows: $($BootFiles -join ', '). Nothing changed." }
    $db += , (New-Esl $c.RawData $OwnerMicrosoft)
    "db: $($ca.Name), thumbprint $($c.Thumbprint)"
  }
  $out = Join-Path $KeyDir 'board\keys'; New-Item -ItemType Directory -Force $out | Out-Null
  $all = New-Object System.Collections.Generic.List[byte]; foreach ($l in $db) { $all.AddRange([byte[]]$l) }
  $files = [ordered]@{ 'pk.esl' = (New-Esl $pk.RawData $OwnerOurs); 'kek.esl' = (New-Esl $kek.RawData $OwnerOurs); 'db.esl' = $all.ToArray() }
  foreach ($n in $files.Keys) { [IO.File]::WriteAllBytes((Join-Path $out $n), [byte[]]$files[$n]); "$(Join-Path $out $n): $(([byte[]]$files[$n]).Length) bytes, $(Get-FileSha (Join-Path $out $n))" }
  "pk.esl holds the PK $($pk.Thumbprint), kek.esl the KEK $($kek.Thumbprint)"
  "For the board: board\install.ps1 keys <the folder $out, copied to the board>"
}

function Invoke-Policy {
  Assert-KeyDir
  $kek = Get-StoreCert $KekSubject; $drv = Get-StoreCert $DriverSubject
  if (-not $kek) { throw "the KEK is not in this user's certificate store. Run 'keys' first. Nothing changed." }
  if (-not $drv) { throw "no certificate '$DriverSubject' with its private key in this user's certificate store: the build's signing certificate. Nothing changed." }
  if ($Bundle) {
    $want = [string](Get-Content -LiteralPath (Join-Path $Bundle 'bundle.json') -Raw | ConvertFrom-Json).certificate_thumbprint
    if ($want -ne $drv.Thumbprint) { throw "the bundle in $Bundle was signed with $want, and the policy would name $($drv.Thumbprint). Nothing changed." }
    "the bundle in $Bundle was signed with the certificate the policy names"
  }
  if (-not (Test-Path -LiteralPath $SignTool)) { throw "signtool is missing: $SignTool. Nothing changed." }
  if (-not (Test-Path -LiteralPath $Template)) { throw "Windows' policy template is missing: $Template. Nothing changed." }
  Import-Module ConfigCI
  $work = Join-Path $KeyDir 'policy'; New-Item -ItemType Directory -Force $work | Out-Null
  $x = Join-Path $work 'policy.xml'; $kekCer = Join-Path $work 'KEK.cer'; $drvCer = Join-Path $work 'driver.cer'
  [IO.File]::WriteAllBytes($kekCer, $kek.Export('Cert')); [IO.File]::WriteAllBytes($drvCer, $drv.Export('Cert'))
  $rec = Read-Record; $version = [int]$rec.policy_version + 1
  Copy-Item -LiteralPath $Template -Destination $x -Force
  foreach ($o in $DropOptions) { Set-RuleOption -FilePath $x -Option $o -Delete }
  Add-SignerRule -FilePath $x -CertificatePath $kekCer -Update
  Add-SignerRule -FilePath $x -CertificatePath $drvCer -Kernel
  Set-CIPolicyIdInfo -FilePath $x -PolicyName $PolicyName -ResetPolicyID -WarningAction SilentlyContinue | Out-Null
  [xml]$d = Get-Content -LiteralPath $x -Raw
  foreach ($s in @($d.SiPolicy.SigningScenarios.SigningScenario | Where-Object { $_.Value -eq '12' })) { [void]$d.SiPolicy.SigningScenarios.RemoveChild($s) }
  if ($rec.policy_id) { $d.SiPolicy.PolicyID = [string]$rec.policy_id; $d.SiPolicy.BasePolicyID = [string]$rec.policy_id }
  $id = [string]$d.SiPolicy.PolicyID
  if ($id -notmatch '\A\{[0-9A-Fa-f-]{36}\}\z') { throw "the policy has no identifier: '$id'" }
  $d.Save($x)
  Set-CIPolicyVersion -FilePath $x -Version "1.0.0.$version"
  $cip = Join-Path $work "$id.cip"; $p7 = "$cip.p7"
  foreach ($f in $cip, $p7) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
  ConvertFrom-CIPolicy -XmlFilePath $x -BinaryFilePath $cip -WarningAction SilentlyContinue | Out-Null
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $said = (& $SignTool sign /fd sha256 /p7 $work /p7co $PolicyContent /p7ce Embedded /sha1 $kek.Thumbprint $cip 2>&1 | ForEach-Object { [string]$_ }) -join ' '; $code = $LASTEXITCODE }
  finally { $ErrorActionPreference = $old }
  if ($code -ne 0 -or -not (Test-Path -LiteralPath $p7)) { throw "signtool did not sign the policy (exit $code): $said" }
  $signer = Get-PolicySigner ([IO.File]::ReadAllBytes($p7))
  if ($signer.Thumbprint -ne $kek.Thumbprint -or $signer.Content -ne $PolicyContent) { throw "the signed policy is not signed by the KEK: signer $($signer.Thumbprint), content $($signer.Content)" }
  $board = Join-Path $KeyDir 'board'; New-Item -ItemType Directory -Force $board | Out-Null
  $out = Join-Path $board "$id.cip"; Copy-Item -LiteralPath $p7 -Destination $out -Force
  $rec.policy_id = $id; $rec.policy_version = $version; $rec.policy_driver = $drv.Thumbprint; $rec.policy_kek = $kek.Thumbprint
  Save-Record $rec
  "policy '$PolicyName' $id, version 1.0.0.$version"
  "kernel signer: $DriverSubject, thumbprint $($drv.Thumbprint)"
  "signed by, and updates only by: $KekSubject, thumbprint $($kek.Thumbprint)"
  "rule options left: $((@($d.SiPolicy.Rules.Rule | ForEach-Object { $_.Option }) -join ', '))"
  "$($out): $((Get-Item -LiteralPath $out).Length) bytes, $(Get-FileSha $out)"
  "For the board: board\install.ps1 policy <that file, copied to the board>"
}

# Writes the PK, the KEK and the driver's signing key with their private halves to $Folder, under $Password, and
# reads them back. Without the driver's key no new driver can be signed for a board that trusts its certificate.
function Export-KeyBackup([string]$Folder, [securestring]$Password) {
  if (Test-InsideRepository $Folder) { throw "the folder $Folder lies in a git repository. Nothing changed." }
  $pk = Get-StoreCert $PkSubject; $kek = Get-StoreCert $KekSubject
  if (-not $pk -or -not $kek) { throw "the PK or the KEK is not in this user's certificate store. Run 'keys' first. Nothing changed." }
  $drv = Get-StoreCert $DriverSubject
  if (-not $drv) { throw "the driver's signing certificate ($DriverSubject) is not in this user's certificate store with its private key: build the driver on this computer first. Nothing changed." }
  New-Item -ItemType Directory -Force $Folder | Out-Null
  foreach ($k in @(@('PK', $pk), @('KEK', $kek), @('driver', $drv))) {
    $f = Join-Path $Folder "bc250-secure-boot-$($k[0]).pfx"
    Export-PfxCertificate -Cert $k[1] -FilePath $f -Password $Password | Out-Null
    $back = @((Get-PfxData -FilePath $f -Password $Password).EndEntityCertificates)
    if ($back.Count -ne 1 -or $back[0].Thumbprint -ne $k[1].Thumbprint -or -not $back[0].HasPrivateKey) { throw "$f does not read back as the $($k[0]) with its private key" }
    [IO.File]::WriteAllBytes((Join-Path $Folder "$($k[0]).cer"), $k[1].Export('Cert'))
    "$($f): reads back with the password, thumbprint $($k[1].Thumbprint), with its private key"
  }
  foreach ($extra in 'record.json', 'policy\policy.xml') {
    $from = Join-Path $KeyDir $extra
    if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination (Join-Path $Folder (Split-Path -Leaf $extra)) -Force }
  }
  $rec = Read-Record
  $rec.backups = @(@($rec.backups) + [pscustomobject]@{ time = (Get-Date).ToString('dd-MM-yyyy HH:mm:ss'); folder = [IO.Path]::GetFullPath($Folder); pk = $pk.Thumbprint; kek = $kek.Thumbprint; driver = $drv.Thumbprint })
  Save-Record $rec
  "Keep the password in a password manager. Without the KEK's private key the policy on a board can never be replaced."
  "Without the driver's private key no new driver can be signed for a board with this policy."
}
function Invoke-Backup([string]$Folder) {
  Assert-KeyDir
  if (-not $Folder) { throw "give the folder for the backup, on another drive. Nothing changed." }
  $one = Read-Host 'Password for the key files' -AsSecureString; $two = Read-Host 'The same password once more' -AsSecureString
  $a = (New-Object Net.NetworkCredential '', $one).Password; $b = (New-Object Net.NetworkCredential '', $two).Password
  if (-not $a) { throw 'an empty password. Nothing changed.' }
  if ($a -cne $b) { throw 'the two passwords differ. Nothing changed.' }
  Export-KeyBackup $Folder $one
  if ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Folder)) -eq [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($KeyDir))) { "This backup is on the drive of the key folder. Make one on another drive too." }
}

# The driver signing certificates in this user's store that the build does not sign with: every one of that name but
# the one Get-StoreCert gives.
function Get-OldDriverCerts {
  $now = Get-StoreCert $DriverSubject
  if (-not $now) { return @() }
  return @(Get-ChildItem $Store | Where-Object { $_.Subject -eq $DriverSubject -and $_.Thumbprint -ne $now.Thumbprint } | Sort-Object NotBefore)
}
# Removes them, private keys included. The public half of each is kept in <key folder>\retired first.
function Invoke-Retire {
  Assert-KeyDir
  $now = Get-StoreCert $DriverSubject; $old = @(Get-OldDriverCerts)
  if (-not $old.Count) { "no driver certificate of an older date in this user's certificate store. Nothing changed."; return }
  $rec = Read-Record
  foreach ($c in $old) { if ($rec.policy_driver -eq $c.Thumbprint) { throw "the policy names the driver certificate $($c.Thumbprint), and the build signs with $($now.Thumbprint). Run 'policy' first. Nothing changed." } }
  $dir = Join-Path $KeyDir 'retired'; New-Item -ItemType Directory -Force $dir | Out-Null
  foreach ($c in $old) {
    $f = Join-Path $dir "driver-$($c.Thumbprint).cer"; [IO.File]::WriteAllBytes($f, $c.Export('Cert'))
    Remove-Item -LiteralPath (Join-Path $Store $c.Thumbprint) -DeleteKey
    # Windows keeps a copy of a self-signed certificate, without its key, among the intermediate certificates
    foreach ($copy in @(Get-ChildItem Cert:\CurrentUser\CA | Where-Object { $_.Thumbprint -eq $c.Thumbprint })) { Remove-Item -LiteralPath (Join-Path 'Cert:\CurrentUser\CA' $copy.Thumbprint) -ErrorAction SilentlyContinue }
    "removed the driver certificate $($c.Thumbprint) of $($c.NotBefore.ToString('dd-MM-yyyy')), with its private key. Its public half is kept as $f"
  }
  "The build signs with $($now.Thumbprint). A removed private key cannot be brought back."
}

function Show-Status {
  "key folder: $KeyDir" + $(if (Test-Path -LiteralPath $KeyDir) { '' } else { ' (not there yet)' })
  $pk = Get-StoreCert $PkSubject; $kek = Get-StoreCert $KekSubject; $drv = Get-StoreCert $DriverSubject
  foreach ($k in @(@('PK', $PkSubject, $pk), @('KEK', $KekSubject, $kek), @('driver', $DriverSubject, $drv))) {
    "$($k[0]): " + $(if ($k[2]) { "$($k[1]), thumbprint $($k[2].Thumbprint), until $($k[2].NotAfter.ToString('dd-MM-yyyy')), with its private key" } else { "NOT in this user's certificate store ($($k[1]))" })
  }
  $older = @(Get-OldDriverCerts)
  if ($older.Count) { "driver certificates of an older date: $($older.Count), not used by the build ('retire' removes them)" }
  $rec = $(if (Test-Path -LiteralPath $KeyDir) { Read-Record } else { $null })
  $need = @()
  if (-not $pk -or -not $kek) { $need += "the keys ('keys')" }
  foreach ($n in 'pk.esl', 'kek.esl', 'db.esl') {
    $f = Join-Path $KeyDir "board\keys\$n"
    if (Test-Path -LiteralPath $f) { "board\keys\${n}: $((Get-Item -LiteralPath $f).Length) bytes, $(Get-FileSha $f)" } else { "board\keys\${n}: not there"; $need += "$n ('lists')" }
  }
  if ($rec -and $rec.policy_id) {
    $f = Join-Path $KeyDir "board\$($rec.policy_id).cip"
    "policy $($rec.policy_id), version 1.0.0.$($rec.policy_version): " + $(if (Test-Path -LiteralPath $f) { "$((Get-Item -LiteralPath $f).Length) bytes, $(Get-FileSha $f)" } else { 'the file is NOT there' })
    if ($drv -and $rec.policy_driver -ne $drv.Thumbprint) { "the policy names the driver certificate $($rec.policy_driver), and the build signs with $($drv.Thumbprint): run 'policy' again"; $need += "a policy for the present driver certificate ('policy')" }
    if ($kek -and $rec.policy_kek -ne $kek.Thumbprint) { "the policy was signed with another KEK, $($rec.policy_kek)"; $need += "a policy signed with the present KEK ('policy')" }
  } else { 'policy: not made'; $need += "the policy ('policy')" }
  $mine = @(@($(if ($rec) { $rec.backups })) | Where-Object { $_ -and $pk -and $kek -and $_.pk -eq $pk.Thumbprint -and $_.kek -eq $kek.Thumbprint })
  if ($mine.Count) { foreach ($b in $mine) { "backup of these keys: $($b.time), in $($b.folder)" + $(if ([IO.File]::Exists([IO.Path]::Combine([string]$b.folder, 'bc250-secure-boot-KEK.pfx'))) { '' } else { ' (not reachable now)' }) + $(if ($drv -and $b.driver -ne $drv.Thumbprint) { ", WITHOUT the driver's signing key" }) }
    if ($drv -and -not @($mine | Where-Object { $_.driver -eq $drv.Thumbprint }).Count) { $need += "a backup that holds the driver's signing key ('backup <folder>')" } }
  else { 'backup of these keys: none'; $need += "a backup of the private keys ('backup <folder>')" }
  "ready for the board: " + $(if ($need.Count) { "NO, missing: $($need -join '; ')" } else { 'yes' })
}

function Write-Out { process { $_; try { Add-Content -LiteralPath (Join-Path $KeyDir 'log.txt') -Value ("{0}  {1}  {2}" -f (Get-Date -Format 'dd-MM-yyyy HH:mm:ss'), $Action, $_) } catch { } } }
if ($Action -eq 'selftest-load') { return }          # test\secure-keys_test.ps1 loads the functions and calls them itself
switch ($Action) {
  'status' { Show-Status }
  'keys'   { Invoke-Keys | Write-Out }
  'lists'  { Invoke-Lists | Write-Out }
  'policy' { Invoke-Policy | Write-Out }
  'backup' { Invoke-Backup $Value | Write-Out }
  'retire' { Invoke-Retire | Write-Out }
  default  { Get-Content -LiteralPath $PSCommandPath -TotalCount 29 | Select-Object -Skip 1; exit 1 }
}
