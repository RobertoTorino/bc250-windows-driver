# SPDX-License-Identifier: GPL-3.0-or-later
"""The app's package on the path, as run.ps1 starts it from dev/nrt, and Qt without a screen."""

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

    from gpu_driver_release_tool.theme import apply
    app = QApplication.instance() or QApplication([])
    apply(app)
    return app


@pytest.fixture(autouse=True)
def logs_in_a_temp_folder(tmp_path, monkeypatch):
    """No test writes in the user's own folders."""
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "Local"))


BUILD = """$Tag = 'v0.7.216.117-tester.39v5'
$Commit = '06ed42694ed640df2e4ab6edec6438e5b79edc15'
$UpstreamVersion = '0.7.216.117-tester.39v5'
$Build = 1
"""
ENTRY = "Changelog: 14-12-2026 10:00:00\n\nAdded. The first thing.\n"


def git(root: Path, *args: str) -> str:
    import subprocess
    return subprocess.run(["git", *args], cwd=root, check=True, capture_output=True, text=True).stdout


@pytest.fixture
def checkout(tmp_path):
    """A checkout of the driver in small, with its own origin: build.ps1, a CHANGELOG and one commit, pushed."""
    origin = tmp_path / "origin.git"
    root = tmp_path / "checkout"
    root.mkdir()
    git(tmp_path, "init", "-q", "--bare", "-b", "main", str(origin))
    git(root, "init", "-q", "-b", "main")
    for key, value in (("user.name", "Test"), ("user.email", "test@example.invalid"), ("commit.gpgsign", "false"),
                       ("tag.gpgsign", "false"), ("core.autocrlf", "false")):
        git(root, "config", key, value)
    (root / "build.ps1").write_bytes(BUILD.encode())
    (root / "CHANGELOG").write_bytes(ENTRY.encode())
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "first")
    git(root, "remote", "add", "origin", str(origin))
    git(root, "push", "-q", "origin", "main")
    return root
