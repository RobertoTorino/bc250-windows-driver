# SPDX-License-Identifier: GPL-3.0-or-later
"""The dashboard's tiles: what each one runs or opens. A tile runs the same command as the build's menu
(build.ps1 -Menu), which stays. A tile is one of three kinds:
    pane      its steps run hidden, one after the other, and their lines show in the window's output. One at a time.
    console   its script runs in a console window of its own: it asks a question, or it runs until it is closed.
    open      a folder or a file opens.
No Qt here: --list and the tests read the tiles without a window."""

from __future__ import annotations

import sys
from dataclasses import dataclass, field
from pathlib import Path

from . import ICON, REPO

# The build's folders are beside the repository, as build.ps1 has them: its -Root, its work folder and the bundle.
ROOT = REPO.parent
WORK = ROOT / "scratch" / "bc250-windows-driver"
BUNDLE = WORK / "out" / "bundle"
# The dashboard runs in the project's venv, so the checks and the tests take its Python.
PYTHON = sys.executable
BUILD = ["-NoProfile", "-File", "build.ps1", "-Root", str(ROOT)]


@dataclass(frozen=True)
class Tile:
    group: str                      # its tab
    title: str                      # the name on the tile
    text: str                       # the line under the name
    kind: str                       # pane, console or open
    files: tuple[str, ...] = ()     # what it needs in the repository, for --list
    steps: tuple[tuple[str, tuple[str, ...]], ...] = field(default=())     # pane: (program, arguments) each
    script: str = ""                # console: the script, and its action
    action: str = ""
    target: Path | None = None      # open: the folder or the file
    missing: str = ""               # open: what is said when the folder is not there yet


def step(program: str, *arguments: str) -> tuple[str, tuple[str, ...]]:
    return program, arguments


TILES: tuple[Tile, ...] = (
    Tile("Build", "Build needs", "Each part, there or not", "pane", ("build.ps1",),
         (step("pwsh", *BUILD, "-Check"),)),
    Tile("Build", "Patches", "Applies them, builds nothing", "pane", ("build.ps1",),
         (step("pwsh", *BUILD, "-PatchesOnly"),)),
    Tile("Build", "Build", "The package and the bundle", "pane", ("build.ps1",), (step("pwsh", *BUILD),)),
    Tile("Build", "Bundle folder", "What goes to the board", "open", target=BUNDLE,
         missing="there is no bundle yet"),

    Tile("Checks", "Rules", "The repository's own rules", "pane", ("tools/check_repo.py",),
         (step(PYTHON, "-B", r"tools\check_repo.py"),)),
    Tile("Checks", "Scripts", "In both PowerShells", "pane", ("tools/check-scripts.ps1",),
         (step("powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", r"tools\check-scripts.ps1"),
          step("pwsh", "-NoProfile", "-File", r"tools\check-scripts.ps1"))),
    Tile("Checks", "Tests", r"The tests in tools\tests", "pane", ("tools/tests",),
         (step(PYTHON, "-B", "-m", "pytest", r"tools\tests", "-q", "-p", "no:cacheprovider"),)),
    Tile("Checks", "Text check", "The writing rules and LanguageTool", "pane", ("tools/text_check.py",),
         (step(PYTHON, "-B", r"tools\text_check.py"),)),

    Tile("Dependencies", "Dependencies", "All four checks", "pane",
         ("tools/check_deps.py",), (step(PYTHON, "-B", r"tools\check_deps.py", "--all"),)),
    Tile("Dependencies", "Upstream", "What its new release changed", "pane", ("tools/check_deps.py",),
         (step(PYTHON, "-B", r"tools\check_deps.py", "--upstream"),)),

    Tile("Release", "Commit and push", "After the checks, then waits for CI", "console",
         ("tools/release.ps1",), script=r"tools\release.ps1", action="push"),
    Tile("Release", "Release", "Tags this commit and publishes it", "console", ("tools/release.ps1",),
         script=r"tools\release.ps1", action="release"),

    Tile("Wiki and files", "Wiki", "In the browser, offline", "console", ("tools/wiki.ps1",),
         script=r"tools\wiki.ps1"),
    Tile("Wiki and files", "CHANGELOG", "Every change, newest first", "open", ("CHANGELOG",),
         target=REPO / "CHANGELOG"),
    Tile("Wiki and files", "Repository", "The project's own files", "open", target=REPO,
         missing="the folder is gone"),
    Tile("Wiki and files", "Build folder", "The source and the output", "open",
         target=WORK, missing="there is no build folder yet"),
)
GROUPS: tuple[str, ...] = tuple(dict.fromkeys(tile.group for tile in TILES))
# The line under the title: what the open tab is for
HINTS = {
    "Build": "Click a tile. The build runs here, and its output shows below.",
    "Checks": "Click a tile. The check runs here, and its output shows below.",
    "Dependencies": "Click a tile. It compares the pins with what is out now.",
    "Release": "Click a tile. It opens in a window of its own and asks before it writes.",
    "Wiki and files": "Click a tile. It shows the wiki, or opens a file or a folder.",
}


def shown(tile: Tile) -> str:
    """The command of a tile, as one line."""
    if tile.kind == "pane":
        return "  then  ".join(" ".join((Path(program).name, *arguments)) for program, arguments in tile.steps)
    if tile.kind == "console":
        return f"pwsh -NoProfile -File {tile.script} {tile.action}".rstrip()
    return str(tile.target)


def icon_path(tile: Tile) -> Path:
    """A tile's icon: the project's icon, for every tile."""
    return ICON


def problems() -> list[str]:
    """Each file a tile names that is not there, and each tile without its icon."""
    found = [f"{tile.title}: MISSING {name}" for tile in TILES for name in tile.files if not (REPO / name).exists()]
    if not ICON.is_file():
        found.append(f"the tiles' icon is gone: {ICON.relative_to(REPO).as_posix()}")
    return found


def list_tiles() -> int:
    """--list: the tiles with their commands, then the problems; exit code 1 when there is one."""
    for tile in TILES:
        print(f"{tile.group} | {tile.title} | {tile.kind} | {shown(tile)}")
    bad = problems()
    for line in bad:
        print(f"  {line}")
    print(f"{len(TILES)} tiles, {len(bad)} problems")
    return 1 if bad else 0
