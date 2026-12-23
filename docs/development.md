<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Development

This chapter helps you work on the project. It shows how the repository is laid out and how its checks run.
[Install by hand](manual-install.md) gives the install's steps on the board, and the commands of the safeguards.
[Remove](remove.md) says what the remove takes away and what stays.

## Layout

The repository holds no copy of upstream's source, no firmware and no signing key.

```
build.ps1                     the build: source, patches, compile, package, signature, bundle
build.cmd                     opens the build's menu on a double-click
wiki.cmd                      shows the wiki on this computer, on a double-click (tools/wiki.ps1)
dashboard.cmd                 opens Windows Driver Dashboard on a double-click (tools/dashboard)
install.ps1                   the install and the remove, which run on the board only
install.cmd                   opens the install's menu on the board, on a double-click
patches/                      our changes to upstream's source, applied in the order of their names
bc250-sbl/                    sbl, the board's program that runs before Windows: source, tests and the built file
tools/check_repo.py           the check of the repository's rules
tools/check-scripts.ps1       the syntax check of the PowerShell scripts
tools/text_check.py           the text and grammar check
tools/text_check/             LanguageTool's container recipe, and the list of known words
tools/deps.toml               the list of the project's dependencies
tools/check_deps.py           the checks of that list: what is there, newer versions, known vulnerabilities
tools/release.ps1             the two release steps: commit and push, and tag and publish
tools/dashboard/              Windows Driver Dashboard, a window with a tile for each tool
tools/board/                  the scripts for tests on the board, which the install leaves out
tools/mkdocs/disclaimer.py    the disclaimer's one text, and the hook that puts it in the wiki
tools/mkdocs/home.py          the hook that gives the home page its own template
tools/mkdocs/overrides/       the wiki's own header, and the home page's template
tools/tests/                  the tests of the license, the disclaimer and the Privacy page
dev/                          the development apps, each in a folder of its own
dev/dash/                     GPU Driver Dashboard, which starts the development apps
dev/nrt/                      GPU Driver Release Tool, a release as numbered steps
LICENSE.md                    the PolyForm Noncommercial License's text, for upstream's files and the patches
LICENSE                       the GPL's text, for our own files
docs/ mkdocs.yml              this wiki (MkDocs Material)
docs/stylesheets/wiki.css     the wiki's design, with every color named at the top
docs/images/                  the project's icon, and the wiki's placeholders for the other icons and pictures
.github/workflows/            CI and the wiki's publication
CHANGELOG                     every change, newest first
CLAUDE.md                     the project's rules
```

## The dashboard

Windows Driver Dashboard is one window with a tile for each tool of the project.
Double-click `dashboard.cmd` to open it. It opens full screen.
The first time, `dashboard.cmd` makes the venv `.venv-windows` with `requirements-dev.txt`. That needs the network once.
The dashboard keeps no settings. The build's menu, `build.cmd`, stays and runs the same commands.

Click a tile to run its tool. Hold the pointer over a tile to see its command.

| Group | Tile | What it does |
| --- | --- | --- |
| Build | Build needs | lists each part the build needs, and whether it is there |
| Build | Patches | applies the patches, and builds nothing |
| Build | Build | makes the driver package and the bundle |
| Build | Bundle folder | opens the folder that goes to the board |
| Checks | Rules | runs `tools/check_repo.py` |
| Checks | Scripts | parses every script, in Windows PowerShell and then in PowerShell 7 |
| Checks | Tests | runs the tests in `tools/tests` |
| Checks | Text check | runs the [text check](#the-text-check) |
| Dependencies | Dependencies | runs every check of the [dependency list](dependencies.md) |
| Dependencies | Upstream | shows what a new release of upstream's changed |
| Release | Commit and push | commits and pushes after the checks, and waits for CI |
| Release | Release | makes [a release](#a-release) |
| Wiki and files | Wiki | shows [the wiki](#the-wiki) on your computer |
| Wiki and files | CHANGELOG | opens the file in Notepad |
| Wiki and files | Repository | opens the project's own folder |
| Wiki and files | Build folder | opens the folder with the source and the build's output |

The tiles of Build, Checks and Dependencies show their output under the tiles.
One of them runs at a time. **Stop** at the top right ends it, with every program it started.
The last line says how it ended: "done", or "stopped" with the exit code.

The tiles of Release and Wiki open a PowerShell window of their own.
The release steps ask a question there, and the wiki runs until you close its window.

The keys work as well as the pointer:

| Key | What it does |
| --- | --- |
| Arrow keys | move to the nearest tile or button |
| Enter | presses the tile or button |
| Q and E, or Page Up and Page Down | open the tab before or after |
| Esc | closes the dashboard |

When you close the dashboard while a tool runs, it asks first. Closing then stops that tool.

The window has the design of the bc250-windows suite's Nexus Dashboard, in this wiki's colors.
The colors are in `tools/dashboard/theme.py`, by their names in `docs/stylesheets/wiki.css`.
Each tile shows the project's icon, `docs/images/gpu-driver.webp`.

`python -m dashboard --list`, run in the folder `tools`, opens no window.
It lists the tiles with their commands, and checks that every file a tile names is there. It needs no PyQt6.

## The development apps

The development apps are in `dev/`, each in a folder of its own, as in the bc250-windows suite.
Each app runs from the checkout and has no releases of its own.
It has its own `run.ps1`, `install.ps1`, README, CHANGELOG and tests.

**GPU Driver Dashboard**, in `dev/dash`, is the first. It starts the other apps. Run `dev\dash\run.ps1` to open it.
`dev\dash\install.ps1` adds a Start-menu entry and a Desktop shortcut.
Its README says what an app needs to get a tile.

| Tab | What it does |
| --- | --- |
| Development | starts each app in `dev/` in a window of its own |
| Wiki | serves this wiki from the checkout, here or on your network |

Its tests run with `python -m pytest dev/dash/tests`.

**GPU Driver Release Tool**, in `dev/nrt`, shows a release as numbered steps, from Git pull to Publish.
It is ported from the bc250-windows suite's Nexus Release Tool. Run `dev\nrt\run.ps1` to open it, or start it from the
dashboard. `dev\nrt\run.ps1 --list` prints the next release as text. Its README describes each step.
It needs Git for Windows, PowerShell 7 and the GitHub CLI `gh`, signed in.
Its tests run with `python -m pytest dev/nrt/tests`.

## The checks

None of the checks compiles, installs or runs the driver.

| Check | Command | What it shows |
| --- | --- | --- |
| Rules | `python tools/check_repo.py` | license lines, line endings, the notices, the CHANGELOG's form |
| Scripts | `powershell -NoProfile -File tools\check-scripts.ps1` | every script parses in Windows PowerShell |
| Scripts | `pwsh -NoProfile -File tools\check-scripts.ps1` | every script parses in PowerShell 7 |
| Patches | `pwsh -File build.ps1 -PatchesOnly` | every patch applies to the pinned commit |
| Wiki | `mkdocs build --strict` | the wiki builds without a warning |
| Text | `python tools/text_check.py` | the writing rules, spelling and grammar |
| Dependencies | `python tools/check_deps.py` | every pin in the list is the one its file holds |
| Tests | `python -m pytest tools/tests` | the license, the disclaimer and the Privacy page match the files |

The script check reads the scripts and runs none of them. `install.ps1` never runs on the development machine.

## The text check

`tools/text_check.py` reads the README, `WORKFLOW.md` and the wiki's pages. It runs two checks:

- The writing rules look for a sentence over 30 words, a semicolon between facts and more than four words in
  parentheses. They also look for British spelling, and for a word that has a plainer one.
- LanguageTool checks spelling and grammar in American English.

LanguageTool runs in a podman container on your computer. On Windows the check uses the podman in WSL.
The container has no network, so no text leaves the computer.
The first run builds the container's image once, and downloads about 250 MB for it.

Name files or folders to check only those:

```
python tools/text_check.py docs/build.md
```

`--rules-only` runs the writing rules alone and needs no podman. CI runs that form.

A name that LanguageTool does not know goes in `tools/text_check/words.txt`, one per line.
Code blocks are skipped, and a code span reads as one neutral word.

## CI

`.github/workflows/ci.yml` runs the checks on every push and pull request. Of the text check it runs the writing rules.
It builds no driver. The build needs the signing certificate, which is never in the repository.

`.github/workflows/docs.yml` builds the wiki from `main` and publishes it at the wiki's address.
The repository's About box links to that address, under Website.
`.github/workflows/upstream.yml` looks once a day for a new release of upstream's. It opens an issue when there is
one, as [Dependencies](dependencies.md#the-notice) describes.

Dependabot opens one pull request a week when an action the workflows use has a new release.

## The tests

The tests in `tools/tests` read files and run nothing of the driver. They need `pytest`, from `requirements-dev.txt`.

- `test_license.py` checks that both license texts are there and that every file names its own license.
  It also checks that upstream's two `Required Notice:` lines are where they must be.
- `test_disclaimer.py` checks that the README and the wiki show the same disclaimer.
- `test_privacy.py` checks that `install.ps1` holds nothing that goes over the network.
  It also checks that the Privacy page names the files the install writes, and how the text check and the wiki keep
  to themselves.
- `test_release.py` checks that the release script asks before it writes, and writes nothing in a dry run.
- `test_deps.py` checks the [dependency list](dependencies.md) against the files, and the wiki's table against the list.
- `test_dashboard.py` checks that the dashboard's tiles name files that are there, and that this page names every tile.
  It also checks that the colors are the wiki's, and runs tiles in the window without showing it.

The disclaimer's text is in `tools/mkdocs/disclaimer.py`. Change it there and in the README together.

A new download in a script needs its host on the Privacy page. No test checks that: it is part of the check before a
release.

## A release

A release is source only: a tag and its notes. It holds no driver file.
The notes give the SHA-256 of the unsigned `bc250kmd.sys`, which anyone who builds the tag can compare.

Two choices of the [build's menu](build.md#run-the-build) do the repeated steps. Each asks one question before it writes.

**Choice 8** commits and pushes:

1. It runs the checks CI runs, and stops when one fails.
2. It shows what changed. The commit message is always `see changelog`, so you type none.
3. It commits, pushes `main` and waits for CI on that commit.

The first time, it also asks whether to set up the wiki's address. It then turns the address on, and puts it in the
repository's About box under Website.

**Choice 9** releases:

1. It checks that `main` is clean, pushed and green in CI, and that the tag is new.
2. It builds, and takes the SHA-256 of the unsigned driver file.
3. It writes the release notes from the build's own facts and shows them.
4. It tags the commit, pushes the tag and publishes the release on GitHub.

The tag is `v` with the version `build.ps1` names. A second release of the same pin needs a higher `$Build` there first.

To see what a step would do, run it with `-DryRun`. It runs every check and shows each command, and writes nothing:

```
pwsh -File tools\release.ps1 release -DryRun
```

## The wiki

The wiki's pages are in `docs`. To read the wiki on your computer, double-click `wiki.cmd`.
It builds the pages and opens them in the browser, from an address only your computer can reach.
A page shows a change as soon as you save its file. Close the window to stop it.

The script needs the network only once, for the venv and for the fonts. After that the wiki shows offline.

By hand, install the requirements once in a venv:

```
py -m venv .venv-windows
.venv-windows/Scripts/python.exe -m pip install -r requirements-dev.txt
```

The first build downloads the wiki's fonts into `.cache`. On Windows that build can stop with
"External asset path escapes its configured directory". Run it again, and it goes on with the fonts it has.

Then look at the wiki while you write:

```
.venv-windows/Scripts/python.exe -m mkdocs serve
```

### The wiki's design

The wiki is dark blue.
`docs/stylesheets/wiki.css` names every color at the top. Change a color there, and every part that uses it follows.

The home page is `docs/index.md`, in full-width sections on the template `tools/mkdocs/overrides/home.html`.
That template also holds the home page's footer, with its links.
`tools/mkdocs/overrides/partials/header.html` is the header of every page.

The project's icon is in `docs/images`, in three sizes. The other icons and pictures are placeholders:

| File | Where it shows |
| --- | --- |
| `gpu-driver.webp`, 512 pixels | the home page, the dashboard's tiles and its window |
| `gpu-driver-256.webp` | the header |
| `gpu-driver-48.png` | the browser's tab |
| `placeholder-icon.svg` | the top of each page |
| `placeholder-picture.svg` | the home page's pictures |

To put a real picture in, add its file to `docs/images` and name it where the placeholder is named.
The header's icon and the tab's icon are `logo` and `favicon` in `mkdocs.yml`.
A page's icon is the line above its title.

## A new patch

1. Run the build once, so `scratch\bc250-windows-driver\src` holds the patched source.
2. Change the source there.
3. Write the difference as a new file in `patches`, with the next number in its name.
4. Open the patch with the SPDX line and upstream's two `Required Notice:` lines, as the other patches do.
5. Run `pwsh -File build.ps1 -PatchesOnly`.

A patch keeps the line endings of the file it changes. `.gitattributes` tells git not to convert it.

## Move the pin

The build takes one release of upstream's and no other: [the pin](build.md#the-pin).
To move the pin is to name a new release of upstream's there. The next build then uses that release.
The pin moves only when the new release changes the driver.

1. Check that the patches apply to the new release's commit. Nothing in the repository changes for this:

    ```
    pwsh -File build.ps1 -PatchesOnly -TryCommit <the commit of upstream's new tag>
    ```

2. In `build.ps1`, change the pin:
    - `$Tag` to the new tag, such as `v0.7.216.117-tester.39v5`
    - `$Commit` to the commit that tag names
    - `$UpstreamVersion` to the tag without its `v`
    - `$Build` back to `1`, for the first build of the new pin
    - `$ReleaseSha256` to the SHA-256 of upstream's release zip, from the `nagi-update.json` of that release
3. Change the tag in the other files that name it:
    - `tools/deps.toml`, the line `pin =`
    - `docs/dependencies.md`, the row of amdgpu-wddm
    - line 3 of each patch in `patches`
4. Add an entry to `CHANGELOG` that starts with `Added.`, names the new tag and says that the patches apply.
5. Run choice 2 of the build's menu, then choice 3. The build stops when upstream's source names another firmware
   commit than `$FirmwareCommit`.
6. Test the new driver on the board.
7. Release it with choices 8 and 9, as [A release](#a-release) describes.

## The development machine

- PowerShell 7 and Windows PowerShell
- Python and git
- the WDK and SDK NuGet packages, and the MSVC version `build.ps1` names
- MkDocs Material, from `requirements-dev.txt`
- podman in WSL, for the text check's grammar part
