<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

<section class="home-hero" markdown>
<div class="home-hero__pictures" markdown>
![Placeholder for a picture of the board](images/placeholder-picture.svg){ .home-hero__board }
![The project's icon: a graphics card with an arrow that points at its chip](images/gpu-driver.webp){ .home-hero__second }
</div>
<div class="home-hero__text" markdown>
# bc250-windows-driver { .home-hero__lead }
<p class="home-hero__claim">Fast build of the BC-250's GPU driver for Windows.</p>
<div class="home-hero__intro" markdown>
This project builds the BC-250's GPU driver for Windows from the source of
[D-Ogi/amdgpu-wddm](https://github.com/D-Ogi/amdgpu-wddm).
It only builds the kernel driver `bc250kmd.sys` and uses its own installer.
You need bc250-windows for a safe install of the driver package.

!!! warning "Backups and Restore points"

    Make a restore point before every install.
    Make a backup of the board before every install.
    Read the install and backup chapters in the Wiki.
    
</div>
</div>
</section>

<section class="home-section home-section--dark" markdown>
<div class="home-section__inner" markdown>
## What you find here

<div class="home-grid" markdown>
<div class="home-card" markdown>
#### :material-hammer-wrench: Build

[Build](build.md) says how the driver package is made.
</div>
<div class="home-card" markdown>
#### :material-tray-arrow-down: Install

[Install](install.md) says how the driver gets on the board.
</div>
<div class="home-card" markdown>
#### :material-trash-can-outline: Remove

[Remove](remove.md), in the Development chapter, says what the remove takes away and what stays.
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
## Chosen approach

After many hours of testing we concluded the driver is very stable and decided for an approach that:
- only builds the driver and builds the driver fast
- makes a driver installation simple and quick
- uses our own safe driver installation app
- leaves absolutely nothing behind after a remove
</div>

<div markdown>
## What the build leaves out
The patches in `patches` take the following out of the kernel driver:

- the boot-loop guard
- the desktop path closure
- the clock closure
- the graphics core fallback

Every start counts as confirmed.

One patch adds a [CU unlock](manual-install.md#cu-unlock) for development. It is off until you set it.

One patch reads the second part of the screen's data again when that read fails. Windows then keeps knowing the screen
under one name, with one display scale. One patch makes the driver's log 8 times longer, 8192 lines.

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
- the EFI stage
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

<section class="home-section home-section--accent" markdown>
<div class="home-section__inner" markdown>
## What you need

Most that is left out of upstream's release has safe alternatives in the bc-250-windows release:

- driver installation app
- Windows suite
- its own EFI stage
- safe Core and CU unlocks
- system tuning
- wallpapers
- logging
- and more

[Install](install.md){ .md-button .md-button--primary }
[Remove](remove.md){ .md-button }
</div>
</section>

## Disclaimer

<!-- disclaimer -->

## License

Upstream's files are under the PolyForm Noncommercial License 1.0.0, upstream's license. So are the patches, which
hold lines of upstream's source, and the driver that the build makes. The text is in `LICENSE.md` in the repository.

Our own files are under GPL-3.0-or-later: the build, the install, the tools, the dashboard, the tests, the wiki and
sbl. That is the board's program that runs before Windows, in the folder `bc250-sbl`. The bundle carries some of our
files, and they keep this license. The text is in `LICENSE` in the repository.

This project is not upstream's. Its builds are not releases of D-Ogi/amdgpu-wddm.

Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).

Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this project.

</div>
</section>
