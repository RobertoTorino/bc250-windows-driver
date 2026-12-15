# SPDX-License-Identifier: GPL-3.0-or-later
"""Entry point: python -m gpu_driver_dashboard (run.ps1 starts it with the project's venv)."""

from __future__ import annotations

import argparse
import sys

from PyQt6.QtGui import QIcon
from PyQt6.QtWidgets import QApplication

from . import APP_ID, APP_NAME, CHECKOUT, LOGO_PATH, instance, replace
from .checkout import checkout_stamp
from .theme import apply


def create_app(qt_args: list[str]) -> QApplication:
    app = QApplication([sys.argv[0], *qt_args])
    app.setApplicationName(APP_NAME)
    app.setWindowIcon(QIcon(str(LOGO_PATH)))
    apply(app)
    return app


def main() -> int:
    stamp = checkout_stamp(CHECKOUT)        # never released: the commit says which code runs
    parser = argparse.ArgumentParser(prog="gpu_driver_dashboard", description=f"{APP_NAME} {stamp}".strip())
    parser.add_argument("--version", action="version", version=f"%(prog)s {stamp}")
    _args, qt_args = parser.parse_known_args()

    app = create_app(qt_args)
    # One instance, and the newest: a launch closes the open dashboard and takes its place. Two launches at the same
    # moment, as a double-click on the Desktop icon, still give one window: the second shows the first's.
    if not replace.close_running(APP_ID) or instance.already_running(APP_ID):
        return 0
    from .main_window import MainWindow
    window = MainWindow()
    window.showFullScreen()
    server = instance.serve(APP_ID, window)
    replace.serve(server, window)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
