<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Dependencies

This page lists everything the project depends on. The list is `tools/deps.toml`, and the table below is written
from it.

A pin is the version the project names. The build and the checks take that version and no other.
Where the pin is `any`, the project names no version.

<!-- dependencies: begin -->
| Dependency | Used for | Pin | Pinned in | Newer versions |
| --- | --- | --- | --- | --- |
| amdgpu-wddm | Upstream's source and release zip, which the build downloads | `v0.7.216.122-tester.39v10` | `build.ps1` | `check_deps.py --newer` |
| linux-firmware | The eight AMD firmware files that the build puts in the driver package | `2b8daaf611fbade74f26a5b58ec1defe6a02f5e0` | `build.ps1` | by hand |
| MSVC | The compiler of the kernel driver | `14.44.35207` | `build.ps1` | by hand |
| Windows SDK and WDK | Headers, libraries, Inf2Cat and signtool | `10.0.26100.0` | `build.ps1` | by hand |
| PowerShell 7 | Runs the build | any | not in this repository | by hand |
| Windows PowerShell 5.1 | Runs the install on the board | any | not in this repository | by hand |
| git | Applies the patches | any | not in this repository | by hand |
| Python | Fetches the firmware, and runs the checks and the tests | `3.12` | `.github/workflows/ci.yml`<br>`.github/workflows/docs.yml`<br>`.github/workflows/upstream.yml` | by hand |
| LanguageTool | Spelling and grammar in the text check | `6.6` | `tools/text_check.py` | `check_deps.py --newer` |
| Fedora | The base image of the text check's container | `44` | `tools/text_check/Containerfile` | by hand |
| OpenJDK | Runs LanguageTool in the container | `25` | `tools/text_check/Containerfile` | by hand |
| podman | Runs the text check's container | any | not in this repository | by hand |
| mkdocs-material | The wiki's theme | any | `requirements-dev.txt` | `check_deps.py --newer` |
| mkdocs | Builds the wiki | `>=1.6,<2` | `requirements-dev.txt` | `check_deps.py --newer` |
| pytest | Runs the tests | any | `requirements-dev.txt` | `check_deps.py --newer` |
| PyQt6 | The windows of the dashboards | `>=6.11,<7` | `requirements-dev.txt`<br>`dev/dash/requirements-dev.txt`<br>`dev/nrt/requirements-dev.txt` | `check_deps.py --newer` |
| Inter | The wiki's text font | any | `mkdocs.yml` | by hand |
| JetBrains Mono | The wiki's code font | any | `mkdocs.yml` | by hand |
| actions/checkout | CI and the wiki's publication | `v7` | `.github/workflows/ci.yml`<br>`.github/workflows/docs.yml`<br>`.github/workflows/upstream.yml` | Dependabot |
| actions/setup-python | CI and the wiki's publication | `v7` | `.github/workflows/ci.yml`<br>`.github/workflows/docs.yml`<br>`.github/workflows/upstream.yml` | Dependabot |
| actions/upload-pages-artifact | The wiki's publication | `v5` | `.github/workflows/docs.yml` | Dependabot |
| actions/deploy-pages | The wiki's publication | `v5` | `.github/workflows/docs.yml` | Dependabot |
<!-- dependencies: end -->

The board needs nothing of this list but Windows PowerShell. Everything the install needs is in the bundle.

## Check the dependencies

The check has four purposes. Choice 6 in the [build's menu](build.md#run-the-build) runs them all, and so does
this command:

```
python tools/check_deps.py --all
```

[Privacy](privacy.md#on-the-development-machine) names every host the check asks.

### Is everything there

```
python tools/check_deps.py --available
```

This looks on your computer and at the download addresses:

- the programs, such as git and podman
- the compiler, the kits and the certificate, which it asks `build.ps1 -Check` about
- the Python packages in the project's venv
- the download addresses of upstream's release, the firmware, LanguageTool and the Fedora image

A part that is not there shows as `MISSING`. An address that does not answer shows as `NO ANSWER`.

### Is a newer version out

```
python tools/check_deps.py --newer
```

This asks GitHub for the newest release or tag, and PyPI for the newest package.
A version past the pin shows as `MOVED PAST THE PIN`. LanguageTool tags a version before its download is out. So for
LanguageTool, a tag counts only when its download answers.

A newer version is a lead, not a task. The pin of upstream's driver moves only when a new release changes the
driver.

### Did upstream change

```
python tools/check_deps.py --upstream
```

This compares the newest upstream release with the commit `build.ps1` pins. When upstream moved, it says:

- how many commits and files changed
- how many of those files are in the driver's source, and how many in the kernel driver's folder
- which changed files our patches change too
- whether the firmware's list changed
- whether our patches still apply to the new release

It ends with what that means for the pin. The pin stays when the driver's source did not change.

For the last point it runs `build.ps1 -PatchesOnly -TryCommit`, which downloads the new release's source.
It unpacks into a folder of its own and removes it afterward.

### The notice

The workflow `.github/workflows/upstream.yml` runs this check on GitHub once a day.
When upstream moved, it opens an issue in this repository with the same facts.
GitHub then notifies you, as it does for any new issue in a repository you watch.
A release gets one issue, also after you close it.

### Is a vulnerability known

```
python tools/check_deps.py --cve
```

This asks OSV.dev, a public database of vulnerabilities in open-source packages. It gathers the CVE entries and
GitHub's advisories. The check asks about the versions in use:

- every Python package in the venv, also the ones the listed packages brought with them
- LanguageTool at its pin
- each action, at the version its tag gives today

A report shows as `FOUND`, with its CVE number and a summary.

OSV.dev does not cover everything. The check does not ask about these:

- the compiler and the kits
- PowerShell, git and podman
- Fedora and OpenJDK
- the fonts
- upstream's driver and the firmware

### Is the list right

```
python tools/check_deps.py
```

This form reads files and goes nowhere. It compares each pin in the list with the file that holds it.
It fails when a file names another version than the list, or names the dependency no more. CI runs this form.

### What fails the check

The check ends with an error when a pin differs, a part is missing, an address does not answer or a vulnerability
is reported. A newer version alone is no error.

## Who watches what

- The checker watches upstream's driver, LanguageTool and the Python packages for newer versions.
- Dependabot watches the actions the workflows use. It opens one pull request a week.
- The rest is watched by hand. The compiler and the kits change only with a new pin of upstream's driver.

## Change a pin

1. Change the version in the file that holds it.
2. Change the pin in `tools/deps.toml`.
3. Run `python tools/check_deps.py --write`, which writes the table on this page.

A new dependency gets an entry in the list in the same change.
