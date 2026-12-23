<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Privacy

This project collects nothing about you. It has no accounts, statistics, analytics or crash reports.
It runs no server that anything could go to.
The one exception is the wiki, which GPU Driver Dashboard can serve on your own network. It only serves pages.

This page covers what the project's own scripts do. The driver's user-mode files and its tools are upstream's,
unchanged. What they do is upstream's to say.

## On the board

`install.ps1` goes nowhere over the network. It downloads nothing and sends nothing.
Everything it needs is in the bundle, and it checks each file against `bundle.json`.

It writes two files on the board, in `C:\ProgramData\bc250-windows-driver`:

- `install.log`, every line the script showed
- `record.json`, what the install changed

Both stay on the board until `remove`, which takes the folder away.
`status` and `remove` write their logs into the bundle folder instead.
The logs name the board's devices, driver packages, certificates and settings.
It can hold a path with the name of your Windows account, such as a shortcut the remove took away.
Read the log before you share it.

`finish` turns off the record of recent launches that upstream's control library keeps for your user.
It also deletes that list when it is there.

The scripts for [tests on the board](board-tests.md) send nothing anywhere either:

- `restart-log.ps1` writes the driver's log to `C:\ProgramData\bc250-windows-driver\restart-log`.
- `cu-unlock.ps1` writes the board's CU masks as a setting of the driver, in the registry.
- `refresh-test.ps1` writes its log to `%LOCALAPPDATA%\bc250-windows-driver\refresh-test`.
- `freeze-watch.ps1` runs on another PC of yours. It connects to the board over SSH, and writes its two logs on that PC.
- `footprint.ps1` writes its pictures beside itself, in the bundle's `board` folder. A picture holds the whole
  registry of the board and of every account.

The driver's log names the board's devices and settings. Read it before you share it.

## On the development machine

The build downloads files, and each download is checked. A server sees your IP address, as any website does.

**GitHub** (`github.com`) serves two downloads:

- upstream's source at the pinned commit
- upstream's release zip of the same tag

**The linux-firmware repository** serves the eight AMD firmware files. Upstream's fetch script takes them from
`git.kernel.org`, or from the copy on `gitlab.com`. Each file's SHA-256 is checked against upstream's pin.

The build sends nothing but these requests. The signing certificate's private key never leaves the computer.

**The venv** is made once, by `dashboard.cmd` or `wiki.cmd`. pip downloads the packages of
`requirements-dev.txt` from `pypi.org` and `files.pythonhosted.org`. After that the dashboard and the wiki need no
network.

**GPU Driver Dashboard**, the development app in `dev/dash`, sends nothing.
It writes the logs of the apps it starts in `%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-dashboard`.
Its Wiki tab serves the wiki at `127.0.0.1`, which only this computer can reach.
With **Wiki on the network** checked, the other devices on your network can open the wiki too, until its server stops.

**The text check** downloads only when it builds its container image, once:

- the base image from `registry.fedoraproject.org`, and Fedora's packages for Java
- LanguageTool from `languagetool.org`, with its SHA-256 checked

When the check runs, its container has no network. No text leaves the computer.

**The dependency check** goes nowhere when it only compares the list with the files. Its other forms ask:

- `--available` asks each download address in the list whether it answers. The hosts are `github.com`,
  `git.kernel.org`, `languagetool.org` and `registry.fedoraproject.org`.
- `--newer` asks `api.github.com` for the newest release or tag of a repository, and `pypi.org` for the newest
  version of a package.
- `--upstream` asks `api.github.com` what changed in the newest upstream release. When there is one, the build
  downloads its source from `github.com` to try the patches.
- `--cve` sends package names and versions to `api.osv.dev`, the OSV.dev vulnerability database.

They send the names and versions in `tools/deps.toml` and of the packages in the venv, and nothing else.

## The wiki

GitHub Pages serves this wiki, so GitHub sees your IP address when you read it.
The wiki has no cookies of its own, no analytics and no trackers.

The wiki's build downloads its fonts from Google Fonts, at `fonts.googleapis.com` and `fonts.gstatic.com`.
The wiki then serves them itself. Your browser asks Google for nothing.

## The repository

The code and the issues are public on [GitHub](https://github.com/RobertoTorino/bc250-windows-driver).
GitHub's own privacy statement covers what GitHub keeps when you use it.
