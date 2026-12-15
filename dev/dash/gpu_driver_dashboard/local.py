# SPDX-License-Identifier: GPL-3.0-or-later
"""The Wiki tab: the project's wiki served from the checkout with `mkdocs serve`, in the venv the dashboard runs
in. It rebuilds on every save. With the network on, it is served on every address of this computer, on a port of
its own, so the other devices on the network can open it too."""

from __future__ import annotations

import re
import socket
import sys
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

from . import LOGO_PATH

DOCS_HOST = "127.0.0.1"
DOCS_PORT = 8765                        # not mkdocs' default 8000, which tools/wiki.ps1 takes
NETWORK_HOST = "0.0.0.0"                # every address of this computer, for the other devices
NETWORK_PORT = 8785                     # a port of its own, so the wiki can be served both ways at once


@dataclass
class Launch:
    """The wiki, served as `python -m mkdocs serve ...` in the checkout."""
    name: str
    folder: Path
    icon: Path | None
    args: tuple[str, ...]
    url: str                            # the page to open once the server answers
    log_name: str
    note: str = ""                      # said once it started: on the network, its addresses
    module: str = "mkdocs"

    @property
    def label(self) -> str:
        return self.name


def network_addresses() -> list[str]:
    """This computer's IPv4 addresses that other devices can reach (no loopback), the one with the default route
    first. Read from the system; nothing is sent."""
    found = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(("192.0.2.1", 9))         # TEST-NET-1: a UDP connect picks the route, sends nothing
            found.append(probe.getsockname()[0])
    except OSError:
        pass
    try:
        found += [info[4][0] for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)]
    except OSError:
        pass
    return [a for i, a in enumerate(found) if not a.startswith("127.") and a != "0.0.0.0" and a not in found[:i]]


def docs_target(root: Path, network: bool = False, addresses: list[str] | None = None) -> Launch | None:
    """The wiki (mkdocs.yml at the root), under the path of its site_url as on GitHub Pages. With *network* it is
    served on every address of this computer; the browser here still opens it at 127.0.0.1. None without a wiki."""
    config = root / "mkdocs.yml"
    if not config.is_file():
        return None
    text = config.read_text(encoding="utf-8")
    site = re.search(r"^site_url:\s*(\S+)", text, re.M)
    path = urlparse(site[1]).path.strip("/") if site else ""
    path = f"/{path}/" if path else "/"
    port = NETWORK_PORT if network else DOCS_PORT
    where = "network" if network else "local"
    note = ""
    if network:
        reach = [f"http://{a}:{port}{path}" for a in (network_addresses() if addresses is None else addresses)]
        note = ("On the other devices: " + ", ".join(reach)) if reach else \
            "This computer has no network address the other devices can reach."
    return Launch(f"Wiki ({where})", root, LOGO_PATH,
                  ("serve", "-f", "mkdocs.yml", "--dev-addr", f"{NETWORK_HOST if network else DOCS_HOST}:{port}"),
                  f"http://{DOCS_HOST}:{port}{path}", f"mkdocs-{where}.log", note)


def targets(root: Path, network: bool = False) -> list[Launch]:
    """The icons under Wiki: the project's wiki, when the checkout has one."""
    docs = docs_target(root, network)
    return [docs] if docs else []


def launch_command(target: Launch, python: str = sys.executable) -> list[str]:
    """The command that starts *target*: the dashboard's own Python, the project's venv."""
    return [python, "-m", target.module, *target.args]
