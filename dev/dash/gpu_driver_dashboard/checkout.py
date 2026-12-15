# SPDX-License-Identifier: GPL-3.0-or-later
"""What the dashboard finds in the checkout: the development apps in dev/ with their names, icons and start scripts
(run.ps1), and the checkout's last commit. An app starts in a process group of its own, so it keeps running when the
dashboard closes. Its output goes to a log in the dashboard's folder."""

from __future__ import annotations

import os
import re
import subprocess
from dataclasses import dataclass
from pathlib import Path

from . import APP_ID, CHECKOUT, data_dir

LOG_HOME = data_dir()
LOG_DIR = LOG_HOME / "apps"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
NEW_GROUP = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
_CONSTANT = re.compile(r'^(APP_NAME|APP_ID)\s*=\s*"([^"]+)"', re.M)


@dataclass(frozen=True)
class DevApp:
    """One development app of dev/, started with its run script."""

    folder: Path                        # dev/<name>/
    app_id: str
    name: str
    icon: Path | None

    @property
    def key(self) -> str:
        return self.folder.name

    @property
    def script(self) -> Path:
        return self.folder / "run.ps1"

    @property
    def runs_here(self) -> bool:
        return self.script.is_file()

    @property
    def log(self) -> Path:
        return LOG_DIR / f"{self.key}.log"


def dev_apps(root: Path = CHECKOUT, me: str = APP_ID) -> list[DevApp]:
    """Every development app in dev/ but this one, by name. An app is a folder with a package with APP_NAME. Its
    icon is the picture in its images/ that its __init__.py names, as its LOGO_PATH, else images/<APP_ID>.webp."""
    found = []
    dev = root / "dev"
    for folder in sorted(p for p in dev.iterdir() if p.is_dir()) if dev.is_dir() else ():
        for init in sorted(folder.glob("*/__init__.py")):
            text = init.read_text(encoding="utf-8")
            consts = dict(_CONSTANT.findall(text))
            if "APP_NAME" not in consts or consts.get("APP_ID") == me:
                continue
            app_id = consts.get("APP_ID", folder.name)
            pictures = sorted((folder / "images").glob("*.webp"))
            named = [p for p in pictures if f'"{p.name}"' in text]
            named += [p for p in pictures if p.stem == app_id]
            found.append(DevApp(folder, app_id, consts["APP_NAME"], named[0] if named else None))
            break
    return sorted(found, key=lambda app: app.name)


def start(app: DevApp, args: tuple[str, ...] = ()) -> subprocess.Popen:
    """Starts *app* with its run script in a process group of its own; its output goes to its log."""
    app.log.parent.mkdir(parents=True, exist_ok=True)
    command = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(app.script), *args]
    # Windows PowerShell with its own modules: a PSModulePath from PowerShell 7 would load that one's modules.
    env = {key: value for key, value in os.environ.items() if key.upper() != "PSMODULEPATH"}
    with open(app.log, "wb") as out:
        # No console window, in a group of its own. Not DETACHED_PROCESS: PowerShell without a console exits at once
        # with code 0 and never runs the script.
        return subprocess.Popen(command, cwd=app.folder, stdin=subprocess.DEVNULL, stdout=out,
                                stderr=subprocess.STDOUT, env=env, creationflags=NO_WINDOW | NEW_GROUP)


def checkout_stamp(root: Path = CHECKOUT) -> str:
    """The checkout's last commit and its time ("c109b51 · 15-12-2026 03:46"), where an app shows its version;
    "" outside a git checkout."""
    try:
        out = subprocess.run(["git", "log", "-1", "--format=%h %cd", "--date=format:%d-%m-%Y %H:%M"], cwd=root,
                             capture_output=True, text=True, creationflags=NO_WINDOW,
                             env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"}).stdout.split(maxsplit=1)
    except OSError:
        return ""
    return f"{out[0]} · {out[1].strip()}" if len(out) == 2 else ""
