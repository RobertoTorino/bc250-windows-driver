# SPDX-License-Identifier: GPL-3.0-or-later
"""The dashboard: the development apps of the checkout as tiles, what a click does, the view and the keys."""

from __future__ import annotations

from PyQt6.QtCore import QEvent, Qt
from PyQt6.QtGui import QKeyEvent

from gpu_driver_dashboard import APP_NAME, main_window
from gpu_driver_dashboard.main_window import MainWindow

from test_checkout import make_app


def test_the_checkout_has_the_release_tool(qapp):
    window = MainWindow()
    assert window.windowTitle() == APP_NAME
    assert [tile.text() for tile in window.tiles] == ["GPU Driver Release Tool"] and window.empty.isHidden()
    window.close()


def test_a_checkout_without_apps_says_so(qapp, tmp_path):
    window = MainWindow(tmp_path)
    assert window.tiles == [] and not window.empty.isHidden()
    assert window.empty.text() == main_window.NO_APPS
    window.close()


def test_the_apps_are_tiles_and_one_without_run_ps1_is_off(qapp, tmp_path):
    make_app(tmp_path, "one", "one-app", "One")
    make_app(tmp_path, "two", "two-app", "Two", run=False)
    window = MainWindow(tmp_path)
    assert [tile.text() for tile in window.tiles] == ["One", "Two"] and window.empty.isHidden()
    assert [tile.isEnabled() for tile in window.tiles] == [True, False]
    assert window.tiles[1].toolTip() == "Two has no run.ps1."
    window.close()


def test_a_click_on_an_app_starts_it_and_says_so(qapp, tmp_path):
    make_app(tmp_path, "one", "one-app", "One")
    make_app(tmp_path, "two", "two-app", "Two", run=False)
    started = []
    window = MainWindow(tmp_path, starter=lambda app: started.append(app.key))
    window.tiles[0].click()
    window.tiles[1].click()                                 # off: a click does nothing
    assert started == ["one"]
    text = window.output.toPlainText()
    assert f"One started from {tmp_path / 'dev' / 'one'} (log: " in text

    def refuse(app):
        raise OSError("no powershell")
    window.starter = refuse
    window.tiles[0].click()
    assert "One: could not start (no powershell)" in window.output.toPlainText()
    window.close()


def test_the_view_is_the_big_picture(qapp, tmp_path):
    make_app(tmp_path, "one", "one-app", "One")
    (tmp_path / "mkdocs.yml").write_text("site_name: X\n", encoding="utf-8")
    window = MainWindow(tmp_path)
    window.resize(1920, 1080)
    window.show()
    qapp.processEvents()
    assert window.scale == 1.0 and window.tiles[0].width() == 244
    assert [window.tabs.tabText(i) for i in range(window.tabs.count())] == ["Development", "Wiki"]
    assert window.hint.text() == main_window.TAB_HINTS[0]
    assert window.tabs.cornerWidget().isHidden()           # Wiki on the network: on its own tab
    assert window.tiles[0].hasFocus()
    window.tabs.setCurrentIndex(main_window.WIKI_TAB)
    assert window.hint.text() == main_window.TAB_HINTS[1] and not window.tabs.cornerWidget().isHidden()
    assert window.wiki[0].hasFocus()
    window.resize(1280, 720)                                # a smaller screen: a smaller view
    qapp.processEvents()
    assert window.scale < 1.0 and window.wiki[0].width() == round(244 * window.scale)
    window.close()


def test_the_keys_move_the_focus_and_change_the_tab(qapp, tmp_path):
    for name in ("one", "two"):
        make_app(tmp_path, name, f"{name}-app", name.title())
    started = []
    window = MainWindow(tmp_path, starter=lambda app: started.append(app.key))
    window.resize(1920, 1080)
    window.show()
    qapp.processEvents()

    def press(key) -> None:
        widget = qapp.focusWidget()
        for kind in (QEvent.Type.KeyPress, QEvent.Type.KeyRelease):
            qapp.sendEvent(widget, QKeyEvent(kind, key, Qt.KeyboardModifier.NoModifier))

    press(Qt.Key.Key_Right)
    assert window.tiles[1].hasFocus()
    press(Qt.Key.Key_Return)
    assert started == ["two"]
    press(Qt.Key.Key_E)
    assert window.tabs.currentIndex() == main_window.WIKI_TAB
    press(Qt.Key.Key_PageUp)
    assert window.tabs.currentIndex() == 0
    window.tiles[0].setFocus()
    press(Qt.Key.Key_Up)                                    # up to the header's symbols
    assert qapp.focusWidget() in (window.minimize_button, window.close_button, window.info)
    press(Qt.Key.Key_Escape)
    assert not window.isVisible()


def test_minimize_and_close_are_the_big_symbols(qapp):
    window = MainWindow()
    window.resize(1920, 1080)
    window.show()
    qapp.processEvents()
    assert window.minimize_button.width() == window.close_button.width() == 78
    window.close_button.click()
    assert not window.isVisible()


def test_a_second_launch_opens_no_window(qapp, monkeypatch):
    """A double-click on the Desktop icon starts the app twice: the second launch hands over to the first."""
    import gpu_driver_dashboard.__main__ as entry
    asked = []
    monkeypatch.setattr(entry, "create_app", lambda qt_args: qapp)
    monkeypatch.setattr(entry.replace, "close_running", lambda app_id: True)
    monkeypatch.setattr(entry.instance, "already_running", lambda app_id: asked.append(app_id) or True)
    monkeypatch.setattr("sys.argv", ["gpu_driver_dashboard"])
    assert entry.main() == 0 and asked == [entry.APP_ID]
