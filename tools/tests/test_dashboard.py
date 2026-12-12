# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""The dashboard, tools/dashboard.ps1: its tiles name files that are there, it covers the build's menu, and the wiki
describes every tile. The window itself needs Windows, so no test opens it."""
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
TEXT = (ROOT / "tools" / "dashboard.ps1").read_text(encoding="utf-8")
TITLES = re.findall(r"Title = '((?:[^']|'')+)'", TEXT)


def test_the_start_file_opens_the_dashboard():
    cmd = (ROOT / "dashboard.cmd").read_text(encoding="utf-8")
    assert r'@pwsh -NoProfile -File "%~dp0tools\dashboard.ps1"' in cmd


def test_the_tiles_cover_the_builds_menu():
    """What the menu of build.ps1 runs, a tile runs too."""
    for part in ("'-Check'", "'-PatchesOnly'", r"tools\text_check.py", r"'tools\check_deps.py', '--all'",
                 r"tools\wiki.ps1", "Action = 'push'", "Action = 'release'", "$Bundle"):
        assert part in TEXT, part


def test_a_tile_has_a_title_once():
    assert len(TITLES) == 16 and len(set(TITLES)) == len(TITLES)


def test_the_wiki_names_every_tile():
    page = (ROOT / "docs" / "development.md").read_text(encoding="utf-8")
    for title in TITLES:
        assert f"| {title.replace("''", "'")} |" in page, title


def test_the_list_finds_every_file_and_a_well_formed_window():
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell 7 is not on this computer")
    ran = subprocess.run([pwsh, "-NoProfile", "-File", str(ROOT / "tools" / "dashboard.ps1"), "-List"],
                         capture_output=True, text=True, timeout=120)
    assert ran.returncode == 0, ran.stdout + ran.stderr
    assert "16 tiles, 0 problems" in ran.stdout
