# SPDX-License-Identifier: GPL-3.0-or-later
"""python -m dashboard (from the folder tools): the window, full screen. --list: the tiles without a window."""

from __future__ import annotations

import sys


def main(argv: list[str]) -> int:
    if "--list" in argv:
        from .tiles import list_tiles
        return list_tiles()
    from PyQt6.QtGui import QIcon
    from PyQt6.QtWidgets import QApplication

    from . import APP_NAME, ICON
    from .main_window import MainWindow
    from .theme import apply
    app = QApplication([sys.argv[0], *argv])
    app.setApplicationName(APP_NAME)
    app.setWindowIcon(QIcon(str(ICON)))
    apply(app)
    window = MainWindow()
    window.showFullScreen()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
