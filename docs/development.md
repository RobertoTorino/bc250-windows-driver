<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

# Development

This chapter helps you work on the project. It shows how the repository is laid out and how its checks run.

## Layout

The repository holds no copy of upstream's source, no firmware and no signing key.

```
build.ps1                     the build: source, patches, compile, package, signature, bundle
build.cmd                     opens the build's menu on a double-click
wiki.cmd                      shows the wiki on this computer, on a double-click (tools/wiki.ps1)
install.ps1                   the install and the remove, which run on the board only
install.cmd                   opens the install's menu on the board, on a double-click
patches/                      our changes to upstream's source, applied in the order of their names
tools/check_repo.py           the check of the repository's rules
tools/check-scripts.ps1       the syntax check of the PowerShell scripts
tools/text_check.py           the text and grammar check
tools/text_check/             LanguageTool's container recipe, and the list of known words
tools/deps.toml               the list of the project's dependencies
tools/check_deps.py           the checks of that list: what is there, newer versions, known vulnerabilities
tools/release.ps1             the two release steps: commit and push, and tag and publish
tools/board/                  the scripts for tests on the board, which the install leaves out
tools/mkdocs/disclaimer.py    the disclaimer's one text, and the hook that puts it in the wiki
tools/tests/                  the tests of the license, the disclaimer and the Privacy page
LICENSE.md                    the license's text
docs/ mkdocs.yml              this wiki (MkDocs Material)
docs/stylesheets/wiki.css     the wiki's colors, all named in one block
docs/images/                  the project's icon, as the wiki's logo and favicon
.github/workflows/            CI and the wiki's publication
CHANGELOG                     every change, newest first
CLAUDE.md                     the project's rules
```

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

- `test_license.py` checks that the license's text is there and that every file names the same license.
  It also checks that upstream's two `Required Notice:` lines are where they must be.
- `test_disclaimer.py` checks that the README and the wiki show the same disclaimer.
- `test_privacy.py` checks that the Privacy page names every host the project's files name.
  It also checks that `install.ps1` holds nothing that goes over the network.
- `test_release.py` checks that the release script asks before it writes, and writes nothing in a dry run.
- `test_deps.py` checks the [dependency list](dependencies.md) against the files, and the wiki's table against the list.

The disclaimer's text is in `tools/mkdocs/disclaimer.py`. Change it there and in the README together.

A new download in a script needs its host on the Privacy page, or `test_privacy.py` fails.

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

The tag is `v` with the version `build.ps1` names. A second release of the same pin needs a higher `` there first.

To see what a step would do, run it with `-DryRun`. It runs every check and shows each command, and writes nothing:

```npwsh -File tools\release.ps1 release -DryRun
```n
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
