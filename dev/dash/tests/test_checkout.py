# SPDX-License-Identifier: GPL-3.0-or-later
"""The development apps in dev/: how they are found, and how one starts with its run.ps1 and a log."""

from __future__ import annotations

import importlib
import sys
from pathlib import Path

import pytest

from gpu_driver_dashboard import CHECKOUT, checkout


def make_app(root: Path, folder: str, app_id: str, name: str, run: bool = True, icon: bool = False) -> Path:
    package = root / "dev" / folder / folder.replace("-", "_")
    package.mkdir(parents=True)
    (package / "__init__.py").write_text(f'APP_NAME = "{name}"\nAPP_ID = "{app_id}"\n', encoding="utf-8")
    if run:
        (root / "dev" / folder / "run.ps1").write_text("Write-Output hello\n", encoding="utf-8")
    if icon:
        (root / "dev" / folder / "images").mkdir()
        (root / "dev" / folder / "images" / f"{app_id}.webp").write_bytes(b"")
    return root / "dev" / folder


def test_the_checkout_holds_the_release_tool():
    assert (CHECKOUT / "dev" / "dash" / "gpu_driver_dashboard").is_dir()
    assert [app.name for app in checkout.dev_apps(CHECKOUT)] == ["GPU Driver Release Tool"]


def test_the_apps_are_found_by_name_without_the_dashboard(tmp_path):
    make_app(tmp_path, "zeta", "zeta-app", "Zeta", icon=True)
    make_app(tmp_path, "alpha", "alpha-app", "Alpha", run=False)
    make_app(tmp_path, "dash", "gpu-driver-dashboard", "GPU Driver Dashboard")
    (tmp_path / "dev" / "notes").mkdir()                    # a folder without an app
    apps = checkout.dev_apps(tmp_path)
    assert [app.name for app in apps] == ["Alpha", "Zeta"]
    alpha, zeta = apps
    assert zeta.icon == tmp_path / "dev" / "zeta" / "images" / "zeta-app.webp" and alpha.icon is None
    assert zeta.runs_here and not alpha.runs_here
    assert zeta.key == "zeta" and zeta.log.name == "zeta.log"


def test_the_icon_is_the_one_its_init_names(tmp_path):
    """A ported app keeps its Nexus icon under its own name."""
    folder = make_app(tmp_path, "nrt", "gpu-driver-release-tool", "Release")
    init = folder / "nrt" / "__init__.py"
    init.write_text(init.read_text(encoding="utf-8") + 'LOGO_PATH = ROOT / "images" / "nexus-release-tool.webp"\n',
                    encoding="utf-8")
    (folder / "images").mkdir()
    for name in ("nexus-release-tool.webp", "other.webp"):
        (folder / "images" / name).write_bytes(b"")
    assert checkout.dev_apps(tmp_path)[0].icon == folder / "images" / "nexus-release-tool.webp"


def test_a_checkout_without_dev(tmp_path):
    assert checkout.dev_apps(tmp_path) == []


@pytest.mark.skipif(sys.platform != "win32", reason="Windows PowerShell runs the app's run.ps1")
def test_start_runs_the_apps_script_in_its_folder_with_a_log(tmp_path, monkeypatch):
    """The script really runs: PowerShell started without a console (DETACHED_PROCESS) quits at once with code 0."""
    folder = tmp_path / "x"
    folder.mkdir()
    (folder / "run.ps1").write_text("Write-Output \"hello $($args[0])\"\nexit 3\n", encoding="utf-8")
    monkeypatch.setattr(checkout, "LOG_DIR", tmp_path / "logs")
    process = checkout.start(checkout.DevApp(folder, "x-app", "X", None), ("--fix",))
    process.wait(30)
    assert process.returncode == 3
    assert (tmp_path / "logs" / "x.log").read_text(encoding="utf-8").strip() == "hello --fix"


def test_the_logs_are_in_the_projects_folder(tmp_path, monkeypatch):
    r"""%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-dashboard\apps."""
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "Local"))
    try:
        found = importlib.reload(checkout)
        assert found.LOG_DIR == tmp_path / "Local" / "bc250-windows-driver" / "gpu-driver-dashboard" / "apps"
    finally:
        monkeypatch.undo()
        importlib.reload(checkout)


def test_the_stamp_is_the_checkouts_commit():
    stamp = checkout.checkout_stamp(CHECKOUT)
    assert stamp == "" or " · " in stamp
    assert checkout.checkout_stamp(Path("/no/such/folder")) == ""
