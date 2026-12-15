# SPDX-License-Identifier: GPL-3.0-or-later
"""The app's package on the path, as run.ps1 starts it from dev/dash, and Qt without a screen."""

from __future__ import annotations

import os
import sys
from pathlib import Path

import pytest

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
APP = Path(__file__).resolve().parents[1]
if str(APP) not in sys.path:
    sys.path.insert(0, str(APP))


@pytest.fixture(scope="session")
def qapp():
    """The application with the wiki's colors, as __main__.create_app() sets them."""
    from PyQt6.QtWidgets import QApplication

    from gpu_driver_dashboard.theme import apply
    app = QApplication.instance() or QApplication([])
    apply(app)
    return app


@pytest.fixture(autouse=True)
def logs_in_a_temp_folder(tmp_path, monkeypatch):
    """No test writes in the user's own folders."""
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "Local"))
