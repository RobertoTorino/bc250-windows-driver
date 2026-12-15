# SPDX-License-Identifier: GPL-3.0-or-later
"""GPU Driver Dashboard: the one door to the development apps of bc250-windows-driver. It starts the apps in dev/,
each in a window of its own, and serves the project's wiki from the checkout. A development app: it runs from the
checkout it lives in and is never released. It has the Big Picture design of the bc250-windows suite's Nexus
Dashboard, in the wiki's colors (theme.py), and keeps Nexus's icons."""

import os
from pathlib import Path

APP_NAME = "GPU Driver Dashboard"
APP_ID = "gpu-driver-dashboard"
PROJECT = "bc250-windows-driver"

ROOT = Path(__file__).resolve().parent.parent       # dev/dash/
CHECKOUT = ROOT.parents[1]                          # the repository, dev/dash/ in it
LOGO_PATH = ROOT / "images" / "nexus-dashboard.webp"


def data_dir() -> Path:
    r"""%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-dashboard: the logs of the apps it starts, and the icon that
    install.ps1 writes. The dashboard keeps no settings."""
    base = os.environ.get("LOCALAPPDATA")
    return (Path(base) if base else Path.home() / ".local" / "share") / PROJECT / APP_ID


__all__ = ["APP_ID", "APP_NAME", "CHECKOUT", "LOGO_PATH", "PROJECT", "ROOT", "data_dir"]
