# SPDX-License-Identifier: GPL-3.0-or-later
"""GPU Driver Release Tool: a release of bc250-windows-driver as numbered steps, from your own changes to the release
on GitHub, ported from the bc250-windows suite's Nexus Release Tool. It works on the checkout it lives in, so it has
no releases of its own: no version, its header names the checkout's commit. It keeps Nexus Release Tool's icons.

A release of the driver is source only: a tag and its notes. As in Nexus Release Tool, it goes up as a draft first
(draft.ps1 draft, which builds and writes the notes with the SHA-256 of the unsigned bc250kmd.sys). It waits for the
test on the BC-250, and Publish makes it the release. The tool runs each step only after you say so."""

import os
from pathlib import Path

APP_NAME = "GPU Driver Release Tool"
APP_ID = "gpu-driver-release-tool"
PROJECT = "bc250-windows-driver"

ROOT = Path(__file__).resolve().parent.parent       # dev/nrt/
CHECKOUT = ROOT.parents[1]                          # the checkout it releases: the repository, dev/nrt/ in it
LOGO_PATH = ROOT / "images" / "nexus-release-tool.webp"


def data_dir() -> Path:
    r"""%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-release-tool: the log of the commands, a file a day."""
    base = os.environ.get("LOCALAPPDATA")
    return (Path(base) if base else Path.home() / ".local" / "share") / PROJECT / APP_ID


__all__ = ["APP_ID", "APP_NAME", "CHECKOUT", "LOGO_PATH", "PROJECT", "ROOT", "data_dir"]
