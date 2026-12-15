# SPDX-License-Identifier: GPL-3.0-or-later
"""Entry point: python -m gpu_driver_release_tool (run.ps1 starts it with the project's venv).

The settings are %LOCALAPPDATA%\\bc250-windows-driver\\gpu-driver-release-tool\\settings.ini: the command line's
history."""

from __future__ import annotations

import argparse
import sys

from PyQt6.QtGui import QIcon
from PyQt6.QtWidgets import QApplication, QMessageBox

from . import APP_ID, APP_NAME, CHECKOUT, LOGO_PATH, instance
from .plan import checkout_stamp
from .theme import apply

_showing = False        # one box at a time: a timer that keeps failing would stack them


def show_error(kind, value, tb) -> None:
    """An error no code caught: on stderr and in a box, and the tool goes on. It may be in the middle of a release."""
    global _showing
    sys.__excepthook__(kind, value, tb)
    if _showing:
        return
    _showing = True
    try:
        QMessageBox.critical(None, APP_NAME, f"Something went wrong in {APP_NAME}:\n\n{kind.__name__}: {value}")
    finally:
        _showing = False


def create_app(qt_args: list[str]) -> QApplication:
    app = QApplication([sys.argv[0], *qt_args])
    app.setApplicationName(APP_NAME)
    app.setWindowIcon(QIcon(str(LOGO_PATH)))
    apply(app)
    return app


def main() -> int:
    stamp = checkout_stamp(CHECKOUT)        # never released: the commit says which code runs
    parser = argparse.ArgumentParser(prog="gpu_driver_release_tool", description=f"{APP_NAME} {stamp}".strip())
    parser.add_argument("--version", action="version", version=f"%(prog)s {stamp}")
    _args, qt_args = parser.parse_known_args()

    app = create_app(qt_args)
    # PyQt6 ends the whole app when a slot raises and Python's own hook is in place: the box shows it instead.
    sys.excepthook = show_error
    # One window per user. A second launch shows the first one's, which may be running a step.
    if instance.already_running(APP_ID):
        return 0
    from .main_window import ReleaseWindow, open_settings
    window = ReleaseWindow(settings=open_settings())
    window.show()
    server = instance.serve(APP_ID, window)  # noqa: F841 (kept alive while the app runs)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
