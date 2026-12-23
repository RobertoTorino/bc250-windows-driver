# SPDX-License-Identifier: GPL-3.0-or-later
"""Windows Driver Dashboard: one window with a tile for each tool of the project, in the Big Picture design of the
bc250-windows suite's Nexus Dashboard and in the wiki's colors. dashboard.cmd starts it with the project's venv:
    python -m dashboard              (from the folder tools) opens the window, full screen
    python -m dashboard --list       opens no window: lists the tiles with their commands, and checks that every
                                     file a tile names is there. It needs no PyQt6, so it runs on every system.
The dashboard itself changes nothing. It reads no settings and keeps none."""

from pathlib import Path

APP_NAME = "Windows Driver Dashboard"
PACKAGE = Path(__file__).resolve().parent
REPO = PACKAGE.parents[1]
# The icon of every tile and of the window: the project's icon, as the wiki's home page shows it
ICON = REPO / "docs" / "images" / "gpu-driver.webp"
