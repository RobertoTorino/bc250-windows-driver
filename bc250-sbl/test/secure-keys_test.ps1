# SPDX-License-Identifier: GPL-3.0-or-later
# Checks tools\secure-keys.ps1 on the build computer, from the keys to the signed policy:
#   powershell -ExecutionPolicy Bypass -File test\secure-keys_test.ps1
# It works with keys of its own. It makes three certificates named "... selftest <number>" in this user's
# certificate store and a folder in the temporary folder, and removes all of them at the end. The real keys and the
# real key folder are not read and not changed. Windows' copies of the three among the intermediate certificates go too. The files it makes are read back with board\install.ps1's own
# functions, the ones a board uses. The policy part needs signtool and Windows' policy template, as the tool does.
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here '..\board\install.ps1') selftest-parse
. (Join-Path $here '..\tools\secure-keys.ps1') selftest-load
$fail = 0
function Check { param([string]$what, $got, $want) if ("$got" -eq "$want") { "  ok   $what" } else { "  FAIL $($what): got '$got', expected '$want'"; $script:fail++ } }
function Throws([scriptblock]$Do) { try { & $Do | Out-Null; 'no error' } catch { "$($_.Exception.Message)" } }

# ---- bytes -------------------------------------------------------------------------------------------------------
$body = [byte[]](1..40)
$l = New-Esl $body $OwnerOurs
Check 'list: its length' $l.Length 84
Check 'list: the type is X509' (New-Object guid (, [byte[]]$l[0..15])) 'a5c059a1-94e4-4aa7-87b5-ab155c2bf072'
Check 'list: the three sizes' "$([BitConverter]::ToUInt32($l, 16)) $([BitConverter]::ToUInt32($l, 20)) $([BitConverter]::ToUInt32($l, 24))" '84 0 56'
Check 'list: the owner' (New-Object guid (, [byte[]]$l[28..43])) 'bc250acf-1f1e-4c0d-9a51-0b0c250acf01'
Check 'list: the body' ($l[44..83] -join ',') ($body -join ',')
Check 'list: the install script reads one signature' (Get-EslCount $l) 1
Check 'two lists: the install script reads two' (Get-EslCount ([byte[]]($l + (New-Esl $body $OwnerMicrosoft)))) 2
Check 'a file that is no program holds no certificates' @(Get-PeCertificates ([byte[]](1..200))).Count 0
foreach ($ca in $BootCas) {
  $c = Get-BootCa $ca.Thumbprint
  Check "boot files of this Windows: $($ca.Name)" $(if ($c) { $c.Thumbprint } else { 'not found' }) $ca.Thumbprint
}

# ---- from the keys to the signed policy --------------------------------------------------------------------------
$tag = 'selftest ' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('bc250-keys-test-' + [guid]::NewGuid().ToString('N'))
$KeyDir = Join-Path $tmp 'keys'
$PkSubject = "CN=BC-250 Secure Boot PK $tag"; $KekSubject = "CN=BC-250 Secure Boot KEK $tag"; $DriverSubject = "CN=BC-250 driver $tag"
$Bundle = ''
try {
  New-Item -ItemType Directory -Force (Join-Path $tmp 'repo\.git'), (Join-Path $tmp 'repo\a\b'), (Join-Path $tmp 'plain') | Out-Null
  Check 'repository: a folder deep in one' (Test-InsideRepository (Join-Path $tmp 'repo\a\b')) $true
  Check 'repository: a folder that is not made yet' (Test-InsideRepository (Join-Path $tmp 'repo\a\new\keys')) $true
  Check 'repository: a folder outside' (Test-InsideRepository (Join-Path $tmp 'plain')) $false
  $real = $KeyDir; $KeyDir = Join-Path $tmp 'repo\a\keys'
  Check 'keys: refused in a repository' ((Throws { Invoke-Keys }) -like '*lies in a git repository. Nothing changed.') $true
  Check 'keys: nothing was made there' (Test-Path $KeyDir) $false
  $KeyDir = $real

  Check 'lists: refused before the keys' ((Throws { Invoke-Lists }) -like "*Run 'keys' first. Nothing changed.") $true
  $out = @(Invoke-Keys)
  Check 'keys: the PK is made' ($out[0] -like "PK: made. $PkSubject, thumbprint *, RSA 2048, until *") $true
  Check 'keys: the KEK is made' ($out[1] -like "KEK: made. $KekSubject, thumbprint *") $true
  Check 'keys: it asks for a backup' ($out[2] -like 'No backup of the private keys yet*') $true
  $pk = Get-StoreCert $PkSubject; $kek = Get-StoreCert $KekSubject
  Check 'keys: both are in the store with their private keys' "$([bool]$pk.HasPrivateKey) $([bool]$kek.HasPrivateKey)" 'True True'
  Check 'keys: 2048 bits' "$($pk.PublicKey.Key.KeySize) $($kek.PublicKey.Key.KeySize)" '2048 2048'
  $again = @(Invoke-Keys)
  Check 'keys again: nothing is made' @($again | Where-Object { $_ -like '*there already, not made again.*' }).Count 2
  Check 'keys again: the same two keys' "$((Get-StoreCert $PkSubject).Thumbprint) $((Get-StoreCert $KekSubject).Thumbprint)" "$($pk.Thumbprint) $($kek.Thumbprint)"
  $pub = New-Object Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList (Join-Path $KeyDir 'KEK.cer')
  Check 'keys: KEK.cer is the KEK without its private key' "$($pub.Thumbprint) $($pub.HasPrivateKey)" "$($kek.Thumbprint) False"

  $out = @(Invoke-Lists)
  $keys = Join-Path $KeyDir 'board\keys'
  $counts = Get-KeyCounts $keys
  Check 'lists: the install script counts 1, 1 and 2 signatures' "$($counts['pk.esl']) $($counts['kek.esl']) $($counts['db.esl'])" '1 1 2'
  Check 'lists: the install script finds no fault in the set' @(Get-KeyProblems $counts).Count 0
  $b = [IO.File]::ReadAllBytes((Join-Path $keys 'kek.esl'))
  Check 'lists: kek.esl holds the KEK itself' ([Convert]::ToBase64String([byte[]]$b[44..($b.Length - 1)])) ([Convert]::ToBase64String($kek.RawData))
  $b = [IO.File]::ReadAllBytes((Join-Path $keys 'pk.esl'))
  Check 'lists: pk.esl holds the PK itself' ([Convert]::ToBase64String([byte[]]$b[44..($b.Length - 1)])) ([Convert]::ToBase64String($pk.RawData))
  $b = [IO.File]::ReadAllBytes((Join-Path $keys 'db.esl'))
  Check 'lists: the first owner in db.esl is Microsoft' (New-Object guid (, [byte[]]$b[28..43])) '77fa9abd-0359-4d32-bd60-28f4e78f784b'
  Check 'lists: no private key file went to the board folder' @(Get-ChildItem (Join-Path $KeyDir 'board') -Recurse -File | Where-Object { $_.Extension -notin '.esl', '.cip' }).Count 0

  Check 'policy: refused without the driver certificate' ((Throws { Invoke-Policy }) -like "no certificate '$DriverSubject' with its private key*Nothing changed.") $true
  $drv = New-SelfSignedCertificate -Type CodeSigningCert -Subject $DriverSubject -CertStoreLocation $Store -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage DigitalSignature -NotAfter (Get-Date).AddDays(2)
  if (-not (Test-Path -LiteralPath $SignTool) -or -not (Test-Path -LiteralPath $Template)) { "  FAIL policy: signtool or Windows' policy template is missing on this computer"; $fail++ }
  else {
    New-Item -ItemType Directory -Force (Join-Path $tmp 'bundle') | Out-Null
    Set-Content -LiteralPath (Join-Path $tmp 'bundle\bundle.json') -Value ('{ "certificate_thumbprint": "' + $kek.Thumbprint + '" }')
    $Bundle = Join-Path $tmp 'bundle'
    Check 'policy: refused for a bundle signed with another certificate' ((Throws { Invoke-Policy }) -like '*was signed with * and the policy would name *Nothing changed.') $true
    Check 'policy: nothing was made' (Test-Path (Join-Path $KeyDir 'policy')) $false
    Set-Content -LiteralPath (Join-Path $tmp 'bundle\bundle.json') -Value ('{ "certificate_thumbprint": "' + $drv.Thumbprint + '" }')
    $out = @(Invoke-Policy)
    $rec = Read-Record; $id = [string]$rec.policy_id
    $file = Join-Path $KeyDir "board\$id.cip"
    Check 'policy: the record has its identifier and version 1' "$($id -match '\A\{[0-9A-Fa-f-]{36}\}\z') $($rec.policy_version)" 'True 1'
    Check 'policy: the install script takes its name' (Get-PolicyId (Split-Path -Leaf $file)) $id.ToUpper()
    Check 'policy: the install script sees it as signed' (Test-SignedPolicy ([IO.File]::ReadAllBytes($file))) $true
    Check 'policy: the install script does not take the policy before the signature' (Test-SignedPolicy ([IO.File]::ReadAllBytes((Join-Path $KeyDir "policy\$id.cip")))) $false
    $signer = Get-PolicySigner ([IO.File]::ReadAllBytes($file))
    Check 'policy: signed by the KEK, as a policy' "$($signer.Thumbprint) $($signer.Content)" "$($kek.Thumbprint) 1.3.6.1.4.1.311.79.1"
    [xml]$d = Get-Content -LiteralPath (Join-Path $KeyDir 'policy\policy.xml') -Raw
    $options = @($d.SiPolicy.Rules.Rule | ForEach-Object { $_.Option })
    Check 'policy: the four rule options are gone' @($options | Where-Object { $_ -in 'Enabled:UMCI', 'Required:WHQL', 'Enabled:Unsigned System Integrity Policy', 'Enabled:Allow Supplemental Policies' }).Count 0
    Check 'policy: other rule options stay' ($options.Count -gt 0) $true
    Check 'policy: only the kernel part is left' (@($d.SiPolicy.SigningScenarios.SigningScenario | ForEach-Object { $_.Value }) -join ',') '131'
    Check 'policy: one signer of updates' @($d.SiPolicy.UpdatePolicySigners.UpdatePolicySigner).Count 1
    Check 'policy: its name' ($d.OuterXml -like "*<String>$PolicyName</String>*") $true
    Check 'policy: a base policy with one identifier' "$($d.SiPolicy.PolicyID) $($d.SiPolicy.BasePolicyID)" "$id $id"
    Check 'policy: version 1.0.0.1' $d.SiPolicy.VersionEx '1.0.0.1'
    Check 'policy: the line of the kernel signer' (@($out | Where-Object { $_ -eq "kernel signer: $DriverSubject, thumbprint $($drv.Thumbprint)" }).Count) 1
    $first = Get-FileSha $file
    Invoke-Policy | Out-Null
    $rec = Read-Record
    [xml]$d = Get-Content -LiteralPath (Join-Path $KeyDir 'policy\policy.xml') -Raw
    Check 'policy again: the same identifier, version 2' "$($rec.policy_id) $($rec.policy_version) $($d.SiPolicy.PolicyID) $($d.SiPolicy.VersionEx)" "$id 2 $id 1.0.0.2"
    Check 'policy again: one policy file for the board, a new one' "$(@(Get-ChildItem (Join-Path $KeyDir 'board') -Filter *.cip).Count) $((Get-FileSha $file) -ne $first)" '1 True'
    $Bundle = ''

    Check 'status: not ready without a backup' (@(Show-Status)[-1] -like "ready for the board: NO, missing: a backup of the private keys*") $true
    $pw = ConvertTo-SecureString 'for this selftest only' -AsPlainText -Force
    Check 'backup: refused in a repository' ((Throws { Export-KeyBackup (Join-Path $tmp 'repo\backup') $pw }) -like '*lies in a git repository. Nothing changed.') $true
    $out = @(Export-KeyBackup (Join-Path $tmp 'backup') $pw)
    Check 'backup: the three files read back' @($out | Where-Object { $_ -like '*.pfx: reads back with the password, thumbprint *, with its private key' }).Count 3
    $back = @((Get-PfxData -FilePath (Join-Path $tmp 'backup\bc250-secure-boot-driver.pfx') -Password $pw).EndEntityCertificates)[0]
    Check 'backup: the driver file holds the signing key of the driver' "$($back.Thumbprint) $($back.HasPrivateKey)" "$($drv.Thumbprint) True"
    $back = @((Get-PfxData -FilePath (Join-Path $tmp 'backup\bc250-secure-boot-KEK.pfx') -Password $pw).EndEntityCertificates)[0]
    Check 'backup: the KEK file holds the KEK with its private key' "$($back.Thumbprint) $($back.HasPrivateKey)" "$($kek.Thumbprint) True"
    Check 'backup: a wrong password does not open it' ((Throws { Get-PfxData -FilePath (Join-Path $tmp 'backup\bc250-secure-boot-KEK.pfx') -Password (ConvertTo-SecureString 'another' -AsPlainText -Force) }) -ne 'no error') $true
    Check 'backup: it is written down' "$(@((Read-Record).backups).Count) $(@((Read-Record).backups)[0].kek) $(@((Read-Record).backups)[0].driver)" "1 $($kek.Thumbprint) $($drv.Thumbprint)"
    Check 'status: ready' @(Show-Status)[-1] 'ready for the board: yes'
    # a backup made before the driver's key was in it
    $rec = Read-Record; $kept = @($rec.backups)[0].driver; @($rec.backups)[0].driver = ''; Save-Record $rec
    $out = @(Show-Status)
    Check 'status: a backup without the driver key is named as such' @($out | Where-Object { $_ -like "backup of these keys: *, WITHOUT the driver's signing key" }).Count 1
    Check 'status: and it does not count' ($out[-1] -like "ready for the board: NO, missing: a backup that holds the driver's signing key*") $true
    $rec = Read-Record; @($rec.backups)[0].driver = $kept; Save-Record $rec
    # the backup's drive is unplugged: a drive letter that does not exist
    $letter = @('Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z') | Where-Object { -not (Test-Path ($_ + ':\')) } | Select-Object -First 1
    $rec = Read-Record; @($rec.backups)[0].folder = $letter + ':\keys\backup'; Save-Record $rec
    $out = @(Show-Status)
    Check 'status: a backup on a drive that is not connected is named as such' @($out | Where-Object { $_ -like "backup of these keys: *, in $($letter):\keys\backup (not reachable now)" }).Count 1
    Check 'status: and it still counts' $out[-1] 'ready for the board: yes'
    # an older driver certificate beside the one the build signs with
    Check 'retire: nothing to do without an older certificate' (@(Invoke-Retire)[0] -like 'no driver certificate of an older date*Nothing changed.') $true
    $older = New-SelfSignedCertificate -Type CodeSigningCert -Subject $DriverSubject -CertStoreLocation $Store -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage DigitalSignature -NotBefore (Get-Date).AddDays(-5) -NotAfter (Get-Date).AddDays(2)
    Check 'retire: the build still signs with the newest' (Get-StoreCert $DriverSubject).Thumbprint $drv.Thumbprint
    Check 'status: the older certificate is named' @(Show-Status | Where-Object { $_ -like 'driver certificates of an older date: 1, not used by the build*' }).Count 1
    $rec = Read-Record; $named = $rec.policy_driver; $rec.policy_driver = $older.Thumbprint; Save-Record $rec
    Check 'retire: refused for the certificate the policy names' ((Throws { Invoke-Retire }) -like "the policy names the driver certificate $($older.Thumbprint)*Nothing changed.") $true
    Check 'retire: and that certificate is still there' (Test-Path -LiteralPath (Join-Path $Store $older.Thumbprint)) $true
    $rec = Read-Record; $rec.policy_driver = $named; Save-Record $rec
    $out = @(Invoke-Retire)
    Check 'retire: the older certificate is gone, with its copy' @(Get-ChildItem $Store, Cert:\CurrentUser\CA | Where-Object { $_.Thumbprint -eq $older.Thumbprint }).Count 0
    Check 'retire: the one the build signs with stays, with its private key' "$((Get-StoreCert $DriverSubject).Thumbprint)" $drv.Thumbprint
    Check 'retire: the public half is kept' (Test-Path -LiteralPath (Join-Path $KeyDir "retired\driver-$($older.Thumbprint).cer")) $true
    Check 'retire: it says what it removed' ($out[0] -like "removed the driver certificate $($older.Thumbprint) of *, with its private key.*") $true
    Check 'status: no older certificate is named anymore' @(Show-Status | Where-Object { $_ -like 'driver certificates of an older date*' }).Count 0
  }
} finally {
  foreach ($c in @(Get-ChildItem $Store | Where-Object { $_.Subject -like "*$tag" })) { Remove-Item -LiteralPath (Join-Path $Store $c.Thumbprint) -DeleteKey -ErrorAction SilentlyContinue }
  # Windows keeps a copy of a self-signed certificate, without its key, among the intermediate certificates.
  foreach ($c in @(Get-ChildItem Cert:\CurrentUser\CA | Where-Object { $_.Subject -like "*$tag" })) { Remove-Item -LiteralPath (Join-Path 'Cert:\CurrentUser\CA' $c.Thumbprint) -ErrorAction SilentlyContinue }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Check 'the end: no certificate of this test is left' @(Get-ChildItem $Store, Cert:\CurrentUser\CA | Where-Object { $_.Subject -like "*$tag" }).Count 0
Check 'the end: no folder of this test is left' (Test-Path -LiteralPath $tmp) $false

if ($fail) { "$fail FAILED"; exit 1 } else { 'ALL OK' }
