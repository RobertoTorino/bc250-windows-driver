<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->
# bc250-windows-driver

The BC-250's GPU driver for Windows, built from the source of
[D-Ogi/amdgpu-wddm](https://github.com/D-Ogi/amdgpu-wddm) without its safeguards.
The repository holds patches, a build script and an install of its own. It holds no copy of upstream's source.

The driver has no boot-loop guard and no automatic fallbacks. A start that fails is not caught.
Keep a restorable backup of the board before every install.

## Build

On the development machine, double-click `build.cmd`. It opens a menu with the build and its checks.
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

The build only makes files. The driver never runs on the development machine.

## Install on the board

Copy the bundle's zip to the BC-250 and unpack it. Test signing must be on.
Double-click `install.cmd` for a menu with the steps below. Each step is also a command, in PowerShell as an
administrator in the bundle folder.

1. Read what is on the board. This changes nothing, and writes only the script's log.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 status
    ```

2. Remove an earlier bc250kmd driver, upstream's or ours. Then restart the board.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 remove
    ```

3. Install. The GPU changes to the driver at the next restart. Then restart the board.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 install
    ```

4. Wait about 2 minutes after the start. Then finish the settings.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 finish
    ```

`install` stops before any change when the board does not start clean, and says why.
Two switches change what it does:

- `-NoStateSteps` leaves out the two steps of upstream's state worker. The driver then makes its own settings store.
- `-CarryOver` takes over the settings of a removed driver, when the state worker finds its removal record.

The script refuses on a computer without the BC-250's GPU, PCI `1002:13FE`.
It writes its log and its record in `C:\ProgramData\bc250-windows-driver`.

## What the install leaves out

- the control app
- the EFI stage
- the confirmation tasks
- system tuning, HIP and the models
- the Vulkan loader and the Visual C++ runtime, which `status` reports

## License

PolyForm Noncommercial License 1.0.0, upstream's license.

This project is not upstream's. Its builds are not releases of D-Ogi/amdgpu-wddm.

Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).

Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.

## Disclaimer

bc250-windows-driver is an independent community project. It is not affiliated with or endorsed by AMD, ASRock, Microsoft or D-Ogi, the author of amdgpu-wddm. BC-250 is AMD's product name. Windows, PowerShell and Visual Studio are Microsoft's. Vulkan belongs to the Khronos Group. The name amdgpu-wddm belongs to its owner. The project uses these names only to say what it works with. All other product and company names belong to their owners.
