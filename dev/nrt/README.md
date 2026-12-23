<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# GPU Driver Release Tool

GPU Driver Release Tool shows a release of bc250-windows-driver as numbered steps, in their order. It is ported from
the bc250-windows suite's Nexus Release Tool, and keeps its icons. Only the step to do now has its pill lit:

1. **Git pull** brings in what GitHub has that this checkout lacks.
2. **Commit** checks the repository's rules, then commits every change as "see changelog". When the version's tag
   exists, it writes the next build first: `$Build` one higher in `build.ps1`, with its CHANGELOG entry.
3. **Push** runs the checks CI runs here (`dev\nrt\draft.ps1 checks`), then pushes main.
4. **CI passes** has nothing to press. It waits until GitHub's CI passed on that commit.
5. **Run CI again** starts CI's failed jobs again, for a failure of GitHub's own.
6. **Start release** runs `dev\nrt\draft.ps1 draft`. It builds, writes the notes and makes the release a draft on
   GitHub.
7. **Test** has nothing to press. You test the draft's build on the BC-250 with install.ps1.
8. **Publish** publishes the draft after a good test. GitHub makes its tag.
9. **Not OK** leaves it a draft. The fix goes through Commit again, and the next Start release replaces the draft.
10. **Open release** opens the draft, or the last release, on GitHub.

After Commit the tool goes on by itself, as Nexus Release Tool does: Push follows the commit, and Start release
follows when CI passes. It stops at the test. Commit asks one question for all of it. The **Contents** tab shows the
next release: its version, its tag and the CHANGELOG entries since the last release. The **Commands** tab runs the
steps' commands with Git Bash in the checkout, and takes commands of your own.

The header shows whether GitHub built the last push, how many of GitHub's API requests are left, GitHub's status and
the tokens Claude Code used today on this computer. The box under the pills follows GitHub's runs on the newest push.

GPU Driver Release Tool is a development app. It runs from the checkout it lives in. It has no releases of its own.

## Start it

From the repository's root, with the project's venv `.venv-windows`:

| | Windows |
|---|---|
| Open it | `dev\nrt\run.ps1` |
| The next release, as text | `dev\nrt\run.ps1 --list` |
| Start-menu entry and Desktop shortcut | `dev\nrt\install.ps1` |

The installer takes these options:

- `--no-desktop-shortcut`
- `--uninstall`
- `--uninstall --purge`, which also removes the command log and the settings

The installer copies nothing. The menu entry starts the app of the checkout you installed it from.

It needs Git for Windows, PowerShell 7 and the GitHub CLI `gh`, signed in. The command log and the settings are in
`%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-release-tool`. A new run starts with Commit, which deletes the logs of
the runs before.

## License

GPL-3.0-or-later, see [LICENSE](LICENSE).
