<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# bc250-windows-driver

The BC-250's GPU driver for Windows, built from the source of
[D-Ogi/amdgpu-wddm](https://github.com/D-Ogi/amdgpu-wddm) without its safeguards.
The repository holds patches, a build script and an install of its own. It holds no copy of upstream's source.

Always make a restore point and keep a restorable backup of the board before every install.

## Build

On the development machine, double-click `build.cmd`. It opens a menu with the build and its checks.
`dashboard.cmd` opens the same tools in a window, a tile each.
The build is also a command, in PowerShell 7:

```
pwsh -File build.ps1
```

The build downloads upstream's source at the pinned commit and applies the patches in `patches`.
It compiles `bc250kmd.sys` and makes the signed driver package.
The result is the bundle folder `scratch\bc250-windows-driver\out\bundle`, beside the repository, and the same
folder as one zip.

The build needs:

- the WDK and SDK NuGet packages in `toolchain\nuget`, as upstream's `docs/build.md` describes
- the MSVC version that `build.ps1` names
- Python and git
- a code-signing certificate `CN=BC-250 driver test signing` in the user's certificate store

The build only makes files. The driver only installs and runs on a BC-250 board.

## Install

The driver is installed with the bc250-windows app, on the board.
How to install it: [Install in the wiki](https://robertotorino.github.io/bc250-windows-driver/install/).

## License

Upstream's files are under the PolyForm Noncommercial License 1.0.0, upstream's license. So are the patches, which
hold lines of upstream's source, and the driver that the build makes. The text is in [LICENSE.md](LICENSE.md).

Our own files are under GPL-3.0-or-later: the build, the install, the tools, the dashboard, the tests, the wiki and
sbl. That is the board's program that runs before Windows, in the folder `bc250-sbl`. The bundle carries some of our
files, and they keep this license. The text is in [LICENSE](LICENSE).

This project is not upstream's. Its builds are not releases of D-Ogi/amdgpu-wddm.

Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).

Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.

## Disclaimer

bc250-windows-driver is an independent community project. It is not affiliated with or endorsed by AMD, ASRock, Microsoft or D-Ogi, the author of amdgpu-wddm. BC-250 is AMD's product name. Windows, PowerShell and Visual Studio are Microsoft's. Vulkan belongs to the Khronos Group. The name amdgpu-wddm belongs to its owner. The project uses these names only to say what it works with. All other product and company names belong to their owners.
