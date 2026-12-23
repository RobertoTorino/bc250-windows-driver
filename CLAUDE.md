<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# bc250-windows-driver rules

1. Always start first with a check and analysis of upstream changes, report back what a change could bring us and decide if a change needs to be implemented here.
2. When something I ask for can't be done as asked, say so and give the other ways to reach what I'm actually after: think past the literal question to the goal behind it.
3. Play a sound when the work is finished, or when it stops for a question.
4. Before a release, check each of these and say in the handover what is done and what is left:
    - the wiki: the app's chapter and every other chapter that names what changed
    - the website: the app's line in Nexus Website's `copy.md`, and the article written into `bc250-suite`
    - the CHANGELOGs: an entry with its kind for each part that changed, the website's included
    - `CHANGES.md` in the workspace root: what the other suites need to copy
    - `portal/apps.toml`: the app's entry, and its `board_change` matching the wiki box
    - the READMEs, the home page and the apps lists
    - the Privacy page and the disclaimer: every app that goes over the network, and every name that belongs to someone else
    - the Deps catalog, `DESIGN.md` and `ALL-TESTS.md`
    - the default designs, one for the apps and one for the portal: every color, font and size a change adds
    - the tests of what changed, the installer test and the text check
5. The repository holds no copy of upstream's source.
6. The build downloads upstream's source at the pinned tag and checks its hash. Downloads and build output go beside
   the repository, in `C:\Projects\toolchain`, `C:\Projects\ref` and `C:\Projects\scratch`.
7. The build names its compiler version. It never takes the newest one installed.
8. We build the kernel driver `bc250kmd.sys` from source. The user-mode files come unchanged from upstream's release
   zip of the same tag.
9. The pin moves only when a new upstream release changes the driver.
   The driver's version is upstream's four numbers with our label, such as `0.7.216.115-bc250.1`. The last number
   counts our builds of one pin. The device is named `BC-250 GPU (bc250-windows-driver)`.
10. The build leaves out these safeguards:
    - the boot-loop guard, which refuses the driver after 2 unconfirmed starts
    - the desktop path closure
    - the clock closure, for each of its three reasons
    - the graphics core fallback
    And check for new safeguards that can be left out.
11. The install leaves out everything that isn't the driver:
    - the control app
    - the EFI stage, `bc250-stage.efi`
    - the core and CU unlocks
    - system tuning, HIP and the models
    - wallpapers, the start picture and upscaling
    And check for new additions that can be left out.
12. The install never runs upstream's installer or uninstaller unless a test is needed.
--WE DON'T USE THIS NUMBER! WE JUMP TO 14 AFTER 12--
14. The install puts the driver's tools in `C:\Program Files\amdgpu-wddm\tools`.
15. The install starts from clean settings, or it says what it carries over.
16. The remove never depends on a removal record of upstream's.
17. The PolyForm Noncommercial License 1.0.0, upstream's license, covers upstream's own files and the patches. A patch
    holds lines of upstream's source. Every other file is our own, under GPL-3.0-or-later: `build.ps1`, `install.ps1`,
    their `.cmd` files, the board tools and sbl, the folder `bc250-sbl`. They keep that license when the bundle
    carries them, and the bundle carries the GPL's text.
18. Every file opens with the SPDX line of its license, in the comment of its format:
    `PolyForm-Noncommercial-1.0.0` for a patch, `GPL-3.0-or-later` for every other file.
19. Upstream's two `Required Notice:` lines travel with every copy of any part of upstream's software.
20. The AMD firmware files are never committed. The build or the install downloads them from linux-firmware at a
    pinned commit and checks each SHA-256.
21. A signing certificate's private key is never in the repository.
22. Git write actions are only done by the owner: no commit, tag, push, clone, add, mv or rm. Read-only git commands
    are fine.
23. Releases are the owner's.
24. Every change gets an entry in `CHANGELOG`: a `Changelog: DD-MM-YYYY HH:MM:SS` line in Europe/Amsterdam time, a
    blank line, then plain sentences, newest first. An entry starts with `Breaking.`, `Added.` or `Fixed.`.
25. Text is American English, in short plain sentences. Every text file is LF.
26. The install, the remove and the driver run on a BC-250 only. The install and the remove refuse on a machine without the BC-250's GPU, PCI `1002:13FE`.
27. The owner runs every board step that restarts the board. Claude gives the commands one at a time.
28. A restore point is made before any board change. A restorable backup is optional: it takes about an hour.
29. Users install the driver through the bc250-windows app. The manual steps are only in the wiki's Development chapter, on Install by hand.
30. Our safeguards before every install or update are the stock BIOS P5.00, a restore point and an optional restorable backup
    of the board. 