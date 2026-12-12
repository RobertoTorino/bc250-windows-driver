<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

<section class="home-hero" markdown>
<div class="home-hero__pictures" markdown>
![Placeholder for a picture of the board](images/placeholder-picture.svg){ .home-hero__board }
![Placeholder for a second picture](images/placeholder-icon.svg){ .home-hero__second }
</div>
<div class="home-hero__text" markdown>
# bc250-windows-driver { .home-hero__lead }
<p class="home-hero__claim">The BC-250's GPU driver for Windows, built without upstream's safeguards.</p>
<div class="home-hero__intro" markdown>
This project builds the BC-250's GPU driver for Windows from the source of
[D-Ogi/amdgpu-wddm](https://github.com/D-Ogi/amdgpu-wddm).
It builds the kernel driver `bc250kmd.sys` without upstream's safeguards.
It installs the driver with an install of its own.

!!! warning "No safeguards"

    The driver has no boot-loop guard and no automatic fallbacks.
    A start that fails is not caught.
    Make a restorable backup of the board before every install.
</div>
</div>
</section>

<section class="home-section home-section--dark" markdown>
<div class="home-section__inner" markdown>
## What you find here

<div class="home-grid" markdown>
<div class="home-card" markdown>
#### :material-hammer-wrench: Build

[Build](build.md) says how the driver package is made on the development machine.
</div>
<div class="home-card" markdown>
#### :material-tray-arrow-down: Install

[Install](install.md) gives the steps on the board.
</div>
<div class="home-card" markdown>
#### :material-trash-can-outline: Remove

[Remove](remove.md) says what the remove takes away and what stays.
</div>
<div class="home-card" markdown>
#### :material-source-branch: Development

[Development](development.md) describes the repository, its checks and its workflows.
</div>
<div class="home-card" markdown>
#### :material-package-variant-closed: Dependencies

[Dependencies](dependencies.md) lists what the project depends on, with each pin.
</div>
<div class="home-card" markdown>
#### :material-eye-off-outline: Privacy

[Privacy](privacy.md) names what goes over the network, and what stays on the board.
</div>
</div>
</div>
</section>

<section class="home-section home-section--light" markdown>
<div class="home-section__inner home-split" markdown>
<div markdown>
## What the build leaves out

The patches in `patches` take these safeguards out of the kernel driver:

- the boot-loop guard, which refuses the driver after 2 unconfirmed starts
- the desktop path closure
- the clock closure
- the graphics core fallback

Every start counts as confirmed.

[Build](build.md){ .md-button }
</div>
![Placeholder for a picture of the build](images/placeholder-picture.svg){ .home-split__picture }
</div>
</section>

<section class="home-section home-section--accent" markdown>
<div class="home-section__inner" markdown>
## What the install leaves out

The install puts the driver on the board, and the tools the driver needs. It leaves out the rest of upstream's
release:

- the control app
- the EFI stage, `bc250-stage.efi`
- the confirmation tasks
- the core and CU unlocks
- system tuning, HIP and the models
- wallpapers, the start picture and upscaling

[Install](install.md){ .md-button .md-button--primary }
[Remove](remove.md){ .md-button }
</div>
</section>

<section class="home-section home-notes" markdown>
<div class="home-section__inner" markdown>
## What comes from upstream unchanged

Only `bc250kmd.sys` is built from source. The user-mode files of the driver package come unchanged from upstream's
release zip of the same tag. So do the four tools the install copies.

## Disclaimer

<!-- disclaimer -->

## License

PolyForm Noncommercial License 1.0.0, upstream's license.

This project is not upstream's. Its builds are not releases of D-Ogi/amdgpu-wddm.

Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).

Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.

</div>
</section>
