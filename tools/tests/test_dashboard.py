# SPDX-License-Identifier: GPL-3.0-or-later
"""Windows Driver Dashboard, tools/dashboard: its tiles name files that are there and cover the build's menu, the wiki
describes every tile, its colors are the wiki's, and the window runs a tile's steps and says how they ended."""
import os
import re
import subprocess
import sys
import time
from dataclasses import replace
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from dashboard import tiles  # noqa: E402

TITLES = [tile.title for tile in tiles.TILES]


def test_the_start_file_makes_the_venv_and_opens_the_dashboard():
    cmd = (ROOT / "dashboard.cmd").read_text(encoding="utf-8")
    assert r'py -m venv "%~dp0.venv-windows"' in cmd
    assert r'-m pip install -q -r "%~dp0requirements-dev.txt"' in cmd
    assert '"%PYTHON%" -m dashboard' in cmd
    assert "PyQt6" in (ROOT / "requirements-dev.txt").read_text(encoding="utf-8")


def test_the_tiles_cover_the_builds_menu():
    """What the menu of build.ps1 runs, a tile runs too."""
    commands = [tiles.shown(tile) for tile in tiles.TILES]
    for part in ("build.ps1 -Root", " -Check", " -PatchesOnly", r"tools\text_check.py", r"tools\check_deps.py --all",
                 r"tools\wiki.ps1", r"tools\release.ps1 push", r"tools\release.ps1 release", str(tiles.BUNDLE)):
        assert any(part in command for command in commands), part


def test_a_tile_has_a_title_once_and_the_projects_icon():
    assert len(TITLES) == 16 and len(set(TITLES)) == len(TITLES)
    assert {tiles.icon_path(tile) for tile in tiles.TILES} == {ROOT / "docs" / "images" / "gpu-driver.webp"}
    assert tiles.ICON.is_file()


def test_the_wiki_shows_the_projects_icon_in_its_header_its_tab_and_its_home_page():
    """The header's icon is a WebP, the tab's a PNG that every browser reads. Each file the wiki names is there."""
    config = (ROOT / "mkdocs.yml").read_text(encoding="utf-8")
    assert "  logo: images/gpu-driver-256.webp" in config and "  favicon: images/gpu-driver-48.png" in config
    assert "(images/gpu-driver.webp){ .home-hero__second }" in (ROOT / "docs" / "index.md").read_text(encoding="utf-8")
    for name in ("gpu-driver.webp", "gpu-driver-256.webp", "gpu-driver-48.png"):
        assert (ROOT / "docs" / "images" / name).is_file(), name


def test_every_tab_has_its_hint():
    assert set(tiles.HINTS) == set(tiles.GROUPS)


def test_the_wiki_names_every_tile():
    page = (ROOT / "docs" / "development.md").read_text(encoding="utf-8")
    for tile in tiles.TILES:
        assert f"| {tile.group} | {tile.title} |" in page, tile.title


def test_the_list_finds_every_file():
    ran = subprocess.run([sys.executable, "-m", "dashboard", "--list"], cwd=ROOT / "tools", capture_output=True,
                         text=True, timeout=120)
    assert ran.returncode == 0, ran.stdout + ran.stderr
    assert "16 tiles, 0 problems" in ran.stdout


def test_a_missing_file_is_a_problem(monkeypatch):
    monkeypatch.setattr(tiles, "TILES", (*tiles.TILES, replace(tiles.TILES[0], files=("no-such-file.ps1",))))
    assert tiles.problems() == ["Build needs: MISSING no-such-file.ps1"]


# --- the window -------------------------------------------------------------------------------------------------
# The window's tests need PyQt6, which the venv has from requirements-dev.txt. The tests above run without it.
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")


def qt():
    return pytest.importorskip("PyQt6.QtWidgets", reason="PyQt6 is not in this venv")


def test_the_colors_are_the_wikis():
    qt()
    from dashboard import theme
    css = (ROOT / "docs" / "stylesheets" / "wiki.css").read_text(encoding="utf-8")
    wiki = dict(re.findall(r"--wiki-([a-z]+):\s*(#[0-9a-f]{6});", css))
    for name in ("page", "bar", "raised", "line", "selection", "border", "blue", "aqua", "text"):
        assert getattr(theme, name.upper()) == wiki[name], name
    assert f"#ffffff{theme.DIM_ALPHA:02x}" in css


@pytest.fixture
def app():
    widgets = qt()
    from dashboard.theme import apply
    found = widgets.QApplication.instance() or widgets.QApplication([])
    apply(found)
    return found


def wait_for(app, done, seconds=30):
    end = time.monotonic() + seconds
    while not done() and time.monotonic() < end:
        app.processEvents()
        time.sleep(0.01)
    assert done()


def test_the_window_has_a_tab_for_each_group_and_every_tile(app):
    from dashboard.main_window import MainWindow
    window = MainWindow()
    assert [window.tabs.tabText(i) for i in range(window.tabs.count())] == list(tiles.GROUPS)
    assert [tile.text() for tile in window.all_tiles()] == TITLES
    assert all(not tile.pixmap.isNull() for tile in window.all_tiles())
    window.change_tab(1)
    assert window.hint.text() == tiles.HINTS["Checks"]
    assert not window.stop.isEnabled()


def test_a_pane_tile_runs_its_steps_in_turn_and_says_how_they_ended(app):
    from dashboard.main_window import MainWindow
    first = tiles.step(sys.executable, "-c", "print('first step'); print('héllo')")
    second = tiles.step(sys.executable, "-c", "import sys; print('second step'); sys.exit(3)")
    tile = tiles.Tile("Checks", "Two steps", "a test", "pane", steps=(first, second))
    window = MainWindow(tiles=[tile])
    window.click(tile)
    assert window.stop.isEnabled()
    window.click(tile)                                  # one at a time
    wait_for(app, lambda: window.job is None)
    text = window.output.toPlainText()
    assert "Two steps is still running" in text
    assert text.index("first step") < text.index("second step")
    assert "héllo" in text
    assert "Two steps: stopped, exit code 3" in text
    assert not window.stop.isEnabled()


def test_stop_ends_the_running_step_and_the_rest(app):
    from dashboard.main_window import MainWindow
    slow = tiles.step(sys.executable, "-c", "import time; print('started', flush=True); time.sleep(60)")
    tile = tiles.Tile("Checks", "Slow", "a test", "pane", steps=(slow, slow))
    ended = []

    def ender(pid):
        ended.append(pid)
        window.process.kill()
    window = MainWindow(tiles=[tile], ender=ender)
    window.click(tile)
    wait_for(app, lambda: "started" in window.output.toPlainText())
    window.stop.click()
    wait_for(app, lambda: window.job is None)
    assert ended and window.output.toPlainText().count("started") == 1
    assert "Slow: stopped by you" in window.output.toPlainText()


def test_a_missing_command_says_it_did_not_start(app):
    from dashboard.main_window import MainWindow
    tile = tiles.Tile("Checks", "Nothing", "a test", "pane", steps=(tiles.step("no-such-program-here"),))
    window = MainWindow(tiles=[tile])
    window.click(tile)
    wait_for(app, lambda: window.job is None)
    assert "Nothing: stopped: the command did not start" in window.output.toPlainText()


def test_open_and_console_tiles_hand_over_and_a_missing_folder_is_named(app, tmp_path):
    from dashboard.main_window import MainWindow, console_command
    opened, consoles = [], []
    there = tiles.Tile("Wiki and files", "There", "a test", "open", target=tmp_path)
    gone = tiles.Tile("Wiki and files", "Gone", "a test", "open", target=tmp_path / "no",
                      missing="there is none yet")
    window = MainWindow(tiles=[there, gone, tiles.TILES[10]], console=consoles.append, opener=opened.append)
    for tile in (there, gone, tiles.TILES[10]):
        window.click(tile)
    assert opened == [tmp_path] and consoles == [tiles.TILES[10]]
    assert f"Gone: there is none yet: {tmp_path / 'no'}" in window.output.toPlainText()
    command = console_command(tiles.TILES[10])
    assert command[:3] == ["pwsh", "-NoProfile", "-EncodedCommand"]
    import base64
    script = base64.b64decode(command[3]).decode("utf-16-le")
    assert r"tools\release.ps1' push" in script and "Read-Host" in script


def test_the_arrow_keys_move_between_tiles(app):
    from dashboard.main_window import MainWindow
    window = MainWindow()
    window.resize(1920, 1080)
    window.show()
    app.processEvents()
    first, second = window.current_tiles()[:2]
    assert window.nearest(first, "right") is second
    assert window.nearest(second, "left") is first
    window.close()
