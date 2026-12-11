<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

# bc250-windows-driver

This project builds the BC-250's GPU driver for Windows from the source of
[D-Ogi/amdgpu-wddm](https://github.com/D-Ogi/amdgpu-wddm).
It builds the kernel driver `bc250kmd.sys` without upstream's safeguards.
It installs the driver with an install of its own.

!!! warning "No safeguards"

    The driver has no boot-loop guard and no automatic fallbacks.
    A start that fails is not caught.
    Make a restorable backup of the board before every install.

## What you find here

- [Build](build.md) says how the driver package is made on the development machine.
- [Install](install.md) gives the steps on the board.
- [Remove](remove.md) says what the remove takes away and what stays.
- [Development](development.md) describes the repository, its checks and its workflows.
- [Dependencies](dependencies.md) lists what the project depends on, with each pin.
- [Privacy](privacy.md) names what goes over the network, and what stays on the board.

## What the build leaves out

The patches in `patches` take these safeguards out of the kernel driver:

- the boot-loop guard, which refuses the driver after 2 unconfirmed starts
- the desktop path closure
- the clock closure
- the graphics core fallback

Every start counts as confirmed.

## What the install leaves out

The install puts the driver on the board, and the tools the driver needs. It leaves out the rest of upstream's
release:

- the control app
- the EFI stage, `bc250-stage.efi`
- the confirmation tasks
- the core and CU unlocks
- system tuning, HIP and the models
- wallpapers, the start picture and upscaling
- the Vulkan loader and the Visual C++ runtime, which `status` reports

## What comes from upstream unchanged

Only `bc250kmd.sys` is built from source. The user-mode files of the driver package come unchanged from upstream's
release zip of the same tag. So do the four tools the install copies.

## License

PolyForm Noncommercial License 1.0.0, upstream's license.

This project is not upstream's. Its builds are not releases of D-Ogi/amdgpu-wddm.

Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).

Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.

## Disclaimer

<!-- disclaimer -->
