<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

1. Always start first with a check and analysis of upstream changes, report back what a change could bring us and decide if a change needs to be implemented here.
2. The repository holds no copy of upstream's source.
3. The build downloads upstream's source at the pinned tag and checks its hash. Downloads and build output go beside
   the repository, in `C:\Projects\toolchain`, `C:\Projects\ref` and `C:\Projects\scratch`.
4. The build names its compiler version. It never takes the newest one installed.
5. We build the kernel driver `bc250kmd.sys` from source. The user-mode files come unchanged from upstream's release
   zip of the same tag.
6. The pin moves only when a new upstream release changes the driver.
   The driver's version is upstream's four numbers with our label, such as `0.7.216.115-bc250.1`. The last number
   counts our builds of one pin. The device is named `BC-250 GPU (bc250-windows-driver)`.
7. A change to the driver's code only removes a safeguard. A change to upstream's build script only serves our build.
8. The build leaves out these safeguards:
    - the boot-loop guard, which refuses the driver after 2 unconfirmed starts
    - the desktop path closure
    - the clock closure, for each of its three reasons
    - the graphics core fallback
9. The install leaves out everything that isn't the driver:
    - the control app
    - the EFI stage, `bc250-stage.efi`
    - the core and CU unlocks
    - system tuning, HIP and the models
    - wallpapers, the start picture and upscaling
10. The install never runs upstream's installer or uninstaller.
11. The install puts the driver's tools in `C:\Program Files\amdgpu-wddm\tools`.
12. The install starts from clean settings, or it says what it carries over.
13. The remove never depends on a removal record of upstream's.
14. Every file is under the PolyForm Noncommercial License 1.0.0, upstream's license.
15. Every text file opens with `SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0`, in the comment of its format.
16. Upstream's two `Required Notice:` lines travel with every copy of any part of upstream's software.
17. No code under another license goes into this repository.
18. The AMD firmware files are never committed. The build or the install downloads them from linux-firmware at a
    pinned commit and checks each SHA-256.
19. A signing certificate's private key is never in the repository.
20. Git write actions are only done by the owner: no commit, tag, push, clone, add, mv or rm. Read-only git commands
    are fine.
21. Releases are the owner's.
22. Never assume anything. Find the fact in the code, the files or the board's output, or ask the owner.
23. What upstream or another project reports is a lead, not a fact. We test it on the board.
24. The project stands alone. Nothing outside the repository is edited, besides the build's folders `ref`, `scratch`
    and `toolchain`.
25. Every change gets an entry in `CHANGELOG`: a `Changelog: DD-MM-YYYY HH:MM:SS` line in Europe/Amsterdam time, a
    blank line, then plain sentences, newest first. An entry starts with `Breaking.`, `Added.` or `Fixed.`.
26. Text is American English, in short plain sentences. Every text file is LF.
27. Play a sound when the work is finished, or when it stops for a question.
28. The install, the remove and the driver never run on the development machine. They run on a BC-250 only. The install
    and the remove refuse on a machine without the BC-250's GPU, PCI `1002:13FE`.
29. The owner runs every board step that restarts the board. Claude gives the commands one at a time.
30. A restorable backup is made before any board change.
