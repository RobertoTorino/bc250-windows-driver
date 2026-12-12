<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

# Workflow: what was decided

The owner decided these three points on 10-12-2026. Each is built.

| # | Point | Decision | What is built |
| --- | --- | --- | --- |
| 1 | Releases | A release is source only: a tag and its notes. The repeated steps are automated. | `tools/release.ps1`, as choices 8 and 9 of the build's menu. It checks first, writes the notes with the SHA-256 of the unsigned `bc250kmd.sys`, and asks once. |
| 2 | The build | The build stays a script, without commands to type. | `build.cmd` opens a menu. `build.ps1 -Check` lists what the build needs. |
| 3 | The wiki's design | The wiki is dark blue. The icons and pictures are placeholders for now. | `docs/stylesheets/wiki.css`, with every color named at the top. `tools/mkdocs/overrides` holds the header and the home page's template. |

The wiki's Development page describes how each part is used.
