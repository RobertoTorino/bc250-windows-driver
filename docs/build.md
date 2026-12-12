<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Build

The build runs on the development machine. It only makes files. It installs nothing, and the driver never runs
on the development machine.

## What the build needs

- PowerShell 7, Python and git
- the WDK and SDK NuGet packages in `toolchain\nuget`, as upstream's `docs/build.md` describes
- the MSVC version that `build.ps1` names in `$Msvc`
- a code-signing certificate `CN=BC-250 driver test signing` with its private key, in your user's certificate store

The certificate's private key stays in the certificate store. It is never in the repository.

## Run the build

Double-click `build.cmd`. It opens a menu, so you type no command:

| Choice | What it does |
| --- | --- |
| 1 | Lists what the build needs, and whether each part is there |
| 2 | Checks that the patches apply, and builds nothing |
| 3 | Builds |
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
```

The build takes these steps:

1. It downloads upstream's source at the pinned commit, and checks that the archive is that commit.
2. It unpacks a fresh copy and applies the patches in `patches`.
3. It compiles and links `bc250kmd.sys` with upstream's own build script.
4. It downloads the eight AMD firmware files at the pinned commit and checks each SHA-256.
5. It takes the driver package from upstream's release zip of the same tag, and checks the zip's SHA-256.
6. It puts our `bc250kmd.sys` and the firmware in the package, and our name on the device.
7. It makes a new catalog, and signs the driver file and the catalog.
8. It makes the bundle.

A step that fails stops the build with its reason.

## Where the files go

Downloads and output go beside the repository, in the folder that holds it:

| Folder | What it holds |
| --- | --- |
| `ref` | upstream's source archive, upstream's release zip and the firmware |
| `toolchain\nuget` | the WDK and SDK packages |
| `scratch\bc250-windows-driver\src` | the patched source |
| `scratch\bc250-windows-driver\out` | the build's output |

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
- `board`, with `restart-log.ps1` and `refresh-test.ps1` for [tests on the board](board-tests.md). The install leaves
  them out.
- upstream's `LICENSE.md`, `NOTICE`, `THIRD-PARTY.md` and `licenses`
- `bundle.json`, the list of every file with its SHA-256

The install checks every file against `bundle.json` before it changes anything.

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
