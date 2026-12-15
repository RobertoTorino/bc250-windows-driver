# SPDX-License-Identifier: GPL-3.0-or-later
"""The Wiki tab: the wiki served from the checkout with mkdocs serve, here or on the network, and what a click does."""

from __future__ import annotations

import sys
from pathlib import Path

from gpu_driver_dashboard import CHECKOUT, LOGO_PATH, local, main_window
from gpu_driver_dashboard.main_window import MainWindow


class FakeProcess:
    def __init__(self, code=None):
        self.code = code

    def poll(self):
        return self.code


def test_the_wiki_is_served_under_its_site_path():
    docs = local.docs_target(CHECKOUT)
    assert docs.name == "Wiki (local)" and docs.icon == LOGO_PATH
    assert docs.args == ("serve", "-f", "mkdocs.yml", "--dev-addr", "127.0.0.1:8765")
    assert docs.url == "http://127.0.0.1:8765/bc250-windows-driver/"
    assert docs.folder == CHECKOUT and docs.log_name == "mkdocs-local.log" and docs.note == ""
    assert local.launch_command(docs, python="/venv/python") == ["/venv/python", "-m", "mkdocs", *docs.args]


def test_on_the_network_it_has_a_port_of_its_own_and_says_where():
    docs = local.docs_target(CHECKOUT, network=True, addresses=["192.168.1.5"])
    assert docs.args[-1] == "0.0.0.0:8785"
    assert docs.url == "http://127.0.0.1:8785/bc250-windows-driver/"       # the browser here still opens 127.0.0.1
    assert docs.note == "On the other devices: http://192.168.1.5:8785/bc250-windows-driver/"
    assert "no network address" in local.docs_target(CHECKOUT, network=True, addresses=[]).note


def test_a_checkout_without_a_wiki(tmp_path):
    assert local.docs_target(tmp_path) is None and local.targets(tmp_path) == []
    (tmp_path / "mkdocs.yml").write_text("site_name: X\n", encoding="utf-8")
    assert local.docs_target(tmp_path).url == "http://127.0.0.1:8765/"


def test_the_addresses_leave_out_loopback():
    assert all(not a.startswith("127.") for a in local.network_addresses())


def test_a_click_starts_the_server_and_opens_the_page_once_it_answers(qapp, monkeypatch):
    started, opened = [], []
    process = FakeProcess()
    window = MainWindow(start_local=lambda command, cwd, log: started.append((command, cwd, log)) or process,
                        opener=opened.append)
    up = []
    monkeypatch.setattr(main_window, "answers", lambda url: bool(up))
    window.tabs.setCurrentIndex(main_window.WIKI_TAB)
    window.wiki[0].click()
    command, cwd, log = started[0]
    assert command == [sys.executable, "-m", "mkdocs", "serve", "-f", "mkdocs.yml", "--dev-addr", "127.0.0.1:8765"]
    assert cwd == CHECKOUT and log == main_window.LOCAL_LOG_DIR / "mkdocs-local.log"
    assert "opens once it is up" in window.output.toPlainText() and window.timer.isActive()
    window.poll()
    assert opened == []                                    # not up yet
    up.append(True)
    window.poll()
    assert opened == ["http://127.0.0.1:8765/bc250-windows-driver/"]
    process.code = 0
    window.poll()
    assert "Wiki (local) closed." in window.output.toPlainText() and not window.timer.isActive()
    window.close()


def test_a_server_that_is_up_is_only_opened(qapp, monkeypatch):
    started, opened = [], []
    window = MainWindow(start_local=lambda *a: started.append(a), opener=opened.append)
    monkeypatch.setattr(main_window, "answers", lambda url: True)
    window.wiki[0].click()
    assert started == [] and opened == ["http://127.0.0.1:8765/bc250-windows-driver/"]
    assert "is already running" in window.output.toPlainText()
    window.close()


def test_a_server_that_stops_shows_the_end_of_its_log(qapp, monkeypatch, tmp_path):
    log = tmp_path / "mkdocs-local.log"
    log.write_text("one\nError: the port is taken\n", encoding="utf-8")
    window = MainWindow(start_local=lambda *a: FakeProcess(1))
    monkeypatch.setattr(main_window, "answers", lambda url: False)
    monkeypatch.setattr(main_window, "LOCAL_LOG_DIR", tmp_path)
    window.wiki[0].click()
    window.poll()
    text = window.output.toPlainText()
    assert "stopped with exit code 1" in text and "Error: the port is taken" in text
    window.close()


def test_wiki_on_the_network_changes_the_icon(qapp):
    window = MainWindow()
    window.network_box.setChecked(True)
    assert window.wiki[0].data.args[-1] == "0.0.0.0:8785" and window.wiki[0].text().endswith("(network)")
    window.close()


def test_the_wiki_tab_is_empty_without_a_wiki(qapp, tmp_path: Path):
    window = MainWindow(tmp_path)
    assert window.wiki == [] and window.tiles == []
    window.close()
