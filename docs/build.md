<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Build

The build runs on the development machine. It only makes files. It installs nothing, and the driver never runs
on the development machine.

## What the build needs

- PowerShell 7, Python and git
- the WDK and SDK NuGet packages in `toolchain\nuget`, as upstream's `docs/build.md` describes
- the MSVC version that `build.ps1` names in `$Msvc`
- a code-signing certificate `CN=BC-250 driver test signing` with its private key, in your user's certificate store

Make the certificate once, as [The signing certificate](#the-signing-certificate) says. Its private key is never in
the repository.

## The signing certificate

The build signs the driver file and the catalog with the certificate `CN=BC-250 driver test signing`. It takes the
one in your user's certificate store that has its private key.

The certificate and its key are also in one file with a password: `C:\Projects\keys\bc250-driver-test-signing.pfx`.
That file is the backup. It is outside the repositories and never goes into one.
Keep a copy on another drive, and the password in a password manager.
With the file and the password, anyone can sign a driver that the board trusts.

### Make the certificate

Run these commands once, in PowerShell 7. The last one asks for the file's password.

```
$c = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=BC-250 driver test signing' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -KeyUsage DigitalSignature -NotAfter (Get-Date).AddYears(3)
New-Item -ItemType Directory -Force C:\Projects\keys | Out-Null
Export-PfxCertificate -Cert $c -FilePath C:\Projects\keys\bc250-driver-test-signing.pfx -Password (Read-Host 'Password for the file' -AsSecureString)
```

Check that the file opens with the password. It shows the certificate's name and thumbprint:

```
(Get-PfxData -FilePath C:\Projects\keys\bc250-driver-test-signing.pfx -Password (Read-Host 'Password for the file' -AsSecureString)).EndEntityCertificates
```

Then check that the build finds the certificate. Choice 1 of the menu names it as `there`:

```
pwsh -File build.ps1 -Check
```

### Put the certificate back

When the certificate is gone from the store, or on another computer, import the file:

```
Import-PfxCertificate -FilePath C:\Projects\keys\bc250-driver-test-signing.pfx -CertStoreLocation Cert:\CurrentUser\My -Password (Read-Host 'Password for the file' -AsSecureString)
```

### A new certificate on the board

The bundle carries the certificate without its key, and the install makes the board trust it.
A bundle signed with a new certificate therefore installs as any other. `remove` takes the certificates of earlier
bundles off the board.

The bundle `bc250.1` was signed with an earlier certificate, whose key cannot be exported. That key stays in
Windows' key storage of the account that made it, on the development machine.


## Run the build

Double-click `build.cmd`. It opens a menu, so you type no command:

| Choice | What it does |
| --- | --- |
| 1 | Lists what the build needs, and whether each part is there |
| 2 | Checks that the patches apply, and builds nothing |
| 3 | Builds |
| L | Builds the [lab version](#the-lab-version), for the driver's developer |
| 4 | Opens the bundle folder |
| 5 | Runs the [text check](development.md#the-text-check) |
| 6 | Checks the [dependencies](dependencies.md): what is there, newer versions, upstream's changes and known vulnerabilities |
| 7 | Shows the [wiki on your computer](development.md#the-wiki) |
| 8 | Commits and pushes, after the checks, and waits for CI |
| 9 | Makes a [release](development.md#a-release) |
| Q | Closes the menu |

The menu stays open after a choice, also when a build stops.

Each choice is a command too:

```
pwsh -File build.ps1 -Check
pwsh -File build.ps1 -PatchesOnly
pwsh -File build.ps1
pwsh -File build.ps1 -Flavour lab
```

The build takes these steps:

1. It downloads upstream's source at the pinned commit, and checks that the archive is that commit.
2. It unpacks a fresh copy and applies the patches in `patches`.
3. It compiles and links `bc250kmd.sys` with upstream's own build script.
4. It downloads the eight AMD firmware files at the pinned commit and checks each SHA-256.
5. It takes the driver package from upstream's release zip of the same tag, and checks the zip's SHA-256.
6. It puts our `bc250kmd.sys` and the firmware in the package, and our name on the device.
7. It makes a new catalog, and signs the driver file and the catalog.
8. It checks sbl, the board's program that runs before Windows, against its checksum.
9. It makes the bundle.

A step that fails stops the build with its reason.

## Where the files go

Downloads and output go beside the repository, in the folder that holds it:

| Folder | What it holds |
| --- | --- |
| `ref` | upstream's source archive, upstream's release zip and the firmware |
| `toolchain\nuget` | the WDK and SDK packages |
| `scratch\bc250-windows-driver\src` | the patched source |
| `scratch\bc250-windows-driver\out` | the build's output |
| `scratch\bc250-windows-driver\src-lab` and `out-lab` | the same for the lab version |

`-Root` names another folder than the one that holds the repository.

## The bundle

The bundle is the folder `scratch\bc250-windows-driver\out\bundle`. The build also packs it as one zip beside it,
named after the version. That zip is what goes to the board.

A driver package for Windows is a set of files, not one file. The bundle holds:

- `package`, the signed driver package
- `bc250-driver-test-signing.cer`, the certificate without its private key
- `install.ps1`
- `install.cmd`, which opens the install's menu when you double-click it
- `tools`, with `bc250kmd_cli.exe`, `bc250control.dll`, `vulkaninfo.exe` and `amdgpu-state-installer.exe`
- `redist`, with LunarG's Vulkan Runtime installer from upstream's release zip
- `board`, with the scripts for [tests on the board](board-tests.md), and `cu-unlock.ps1` for the
  [CU unlock](manual-install.md#cu-unlock). The install leaves them out.
- `sbl`, with the board's program that runs before Windows, and its scripts. The install leaves it out.
- upstream's `LICENSE.md`, `NOTICE`, `THIRD-PARTY.md` and `licenses`
- `LICENSE`, the GPL's text, for our own files in the bundle
- `bundle.json`, the list of every file with its SHA-256

The install checks every file against `bundle.json` before it changes anything.

## The check of the remove

A new release can write to a folder or a registry key that the remove does not know. It would then stay on the board.
Each build therefore runs `tools/check_remove.py` on the bundle. It reads the package's INF and the paths that the
driver's programs name. The build stops when a place is new. Add that place to the remove in `install.ps1`, and to the
list in `tools/check_remove.py`.

The check cannot see a path that a program puts together from short parts.

## The lab version

The lab version is for a test that the driver's developer asks for. Its kernel driver answers raw test commands, which
read and write the GPU's registers and memory. A wrong command can hang the board. Users get the normal version.

Choice L builds it in a folder of its own. The normal build stays as it is. The version ends in `.lab`, such as
`0.7.216.122-bc250.1.lab`.

Two things differ from the normal version:

- `bc250kmd.sys` has the test commands
- `bc250kmd_cli.exe` and `bc250control.dll` can send them. Upstream's own script builds and tests these two.

The user-mode files are the same in both versions, because upstream publishes no lab files.

The test commands work only with test signing on and `LabDiagnostics` set to 1 in the registry, in
`HKLM\SYSTEM\CurrentControlSet\Services\bc250kmd\Parameters`. The install never sets that value. The setting alone
writes no logs and costs no speed.

## The pin

`build.ps1` names upstream's tag, its commit and the SHA-256 of its release zip. It also names the compiler version
and the linux-firmware commit the firmware files come from.
The build never takes the newest compiler installed.

The pin moves only when a new upstream release changes the driver.

The driver's version is upstream's four numbers with our label and a build number. `$Build` in `build.ps1` counts
our builds of one pin.

## Check what the build needs

Choice 1 builds nothing. It looks in the same places as the build, and names each part as `there` or `MISSING`.
It also says which downloads are there already, and which version the bundle holds.

## Check the patches only

Choice 2 stops after step 2. It shows that every patch still applies to the pinned commit. It needs no WDK, no compiler
and no certificate.
