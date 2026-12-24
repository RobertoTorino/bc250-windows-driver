<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# Improvements

Ideas for later. Nothing in this table is built yet. A row with the state "to decide" is a proposal that the owner has not approved.
A row leaves the table when it is built. The CHANGELOG then has it.

| # | Date | What | Where | State |
| --- | --- | --- | --- | --- |
| 1 | 24-12-2026 | The menu of `reset-kit.ps1` gets a new design that looks like the dashboard of NRT. Its name becomes "Nexus SBL Toolkit". The five points of the reset kit go into it, maybe on a tab of their own. Each point is a real switch that shows its state. A switch that cannot be turned shows a message that explains why. That holds for drive encryption going on, and for the backup drive, which turns on by itself when a drive is connected. | `tools/board/reset-kit.ps1` | open |
| 2 | 24-12-2026 | Nexus SBL Toolkit builds the bundle. It runs `build.ps1 -Check` and `build.ps1`, and shows the build in a window that looks like a terminal. Every run is logged, and the log is visible in the tool, as in NRT. | `build.ps1`, the toolkit | open |
| 3 | 24-12-2026 | Proposed: checks before a build, each with a tick. The checkout is committed and pushed. Upstream has no newer release than the pin. The signing certificate is there. The release tool's own checks pass, run without administrator rights as a release does. | the toolkit | to decide |
| 4 | 24-12-2026 | Proposed: checks after a build. Every file of `bundle.json` has its checksum. The bundle carries `sbl` and the board scripts. The policy of `secure-keys.ps1` names the certificate that signed this bundle, and `status` says "ready for the board: yes". | the toolkit | to decide |
| 5 | 24-12-2026 | Proposed: a tab for the board. It shows whether the board answers, copies the bundle and adds it to the library, and runs `capture.ps1` before and after a step. It fetches the captures and the logs of `C:\bc250\logs` to one dated folder on the build computer. | the toolkit | to decide |
| 6 | 24-12-2026 | Proposed: the checklist of `reset-kit.ps1 steps` as a page of the toolkit. It shows what must be right before a step, and each step to a start without test signing with its proof. A step gets a button. | the toolkit | to decide |
| 7 | 24-12-2026 | Proposed: a tab for the keys. It shows the state of `secure-keys.ps1`, the age of the last backup, and whether its drive is connected. | the toolkit | to decide |
| 8 | 24-12-2026 | Asked for by the owner: the release tool shows its steps more clearly. On 24-12-2026 the release looked done while the local checks still ran. The push came at 13:11 and the bundle at 13:13. The view must show which step runs, which steps still come, and one clear end: the bundle is built. | GPU Driver Release Tool, `dev/nrt` | open |
| 9 | 24-12-2026 | Proposed: one bundle name stands for one content. On 24-12-2026 two different bundles were named 0.7.216.122-bc250.5. The draft was built again on a new commit and kept its number. `install.ps1 library-add` then says the version is in the library already, and keeps the old files. The bundle should carry its commit and build time, and `library-add` should compare the content and say so. | `build.ps1`, `install.ps1`, the release tool | to decide |
| 10 | 24-12-2026 | Proposed: the installer of bc250-sbl cleans up the old file names. `persist` points the boot entry to `bc250-sbl.efi`. The files `bc250acpi.efi` and `bc250acpi-previous.efi` stay on the EFI partition. `remove` leaves them too. Seen on Windows on BC-250 on 24-12-2026. | `bc250-sbl/board/install.ps1` | to decide |
