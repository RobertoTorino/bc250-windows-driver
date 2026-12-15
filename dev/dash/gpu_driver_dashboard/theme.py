# SPDX-License-Identifier: GPL-3.0-or-later
"""GPU Driver Dashboard's colors: the wiki's (docs/stylesheets/wiki.css), by the names they have there. The window
is the wiki's page, the output its darkest bar, and what has the focus or is under the pointer takes its blue and
aqua.
tests/test_theme.py fails when a color here is not the wiki's."""

from __future__ import annotations

from PyQt6.QtGui import QColor, QPalette
from PyQt6.QtWidgets import QApplication

PAGE = "#002451"            # --wiki-page: the window
BAR = "#001126"             # --wiki-bar: the output, a tooltip, the "i" text
RAISED = "#001c40"          # --wiki-raised: a button's face, a scroll bar's handle
LINE = "#00346e"            # --wiki-line: the wiki's line color
SELECTION = "#003f8e"       # --wiki-selection: selected text
BORDER = "#404f7d"          # --wiki-border: borders
BLUE = "#bbdaff"            # --wiki-blue: the focus frame, the "i"
AQUA = "#99ffff"            # --wiki-aqua: what is under the pointer
TEXT = "#ffffff"            # --wiki-text
DIM_ALPHA = 0xB8            # the wiki's dimmed text: its text at b8 (--md-default-fg-color--light)


def dim() -> QColor:
    """The wiki's dimmed text: a hint, the stamp, the line under a tile's name, the keys."""
    found = QColor(TEXT)
    found.setAlpha(DIM_ALPHA)
    return found


DIM = f"rgba(255,255,255,{DIM_ALPHA})"      # the same, in a style sheet


def palette() -> QPalette:
    p = QPalette()
    role = QPalette.ColorRole
    for r, color in ((role.Window, PAGE), (role.WindowText, TEXT), (role.Base, BAR), (role.AlternateBase, RAISED),
                     (role.Text, TEXT), (role.Button, RAISED), (role.ButtonText, TEXT), (role.ToolTipBase, BAR),
                     (role.ToolTipText, TEXT), (role.Highlight, SELECTION), (role.HighlightedText, TEXT),
                     (role.Link, BLUE), (role.Mid, BORDER), (role.Dark, BORDER), (role.Shadow, BAR)):
        p.setColor(r, QColor(color))
    p.setColor(role.PlaceholderText, dim())
    return p


STYLESHEET = f"""
QToolTip {{ background:{BAR}; color:{TEXT}; border:1px solid {BORDER}; border-radius:6px; padding:4px 8px; }}
QPlainTextEdit {{ background:{BAR}; color:{TEXT}; border:1px solid {BORDER}; border-radius:8px; padding:6px; }}
QScrollBar:vertical {{ background:{BAR}; width:12px; }}
QScrollBar::handle:vertical {{ background:{RAISED}; border:1px solid {BORDER}; border-radius:5px; min-height:24px; }}
QScrollBar:horizontal {{ background:{BAR}; height:12px; }}
QScrollBar::handle:horizontal {{ background:{RAISED}; border:1px solid {BORDER}; border-radius:5px; min-width:24px; }}
QScrollBar::add-line, QScrollBar::sub-line {{ width:0; height:0; }}
QScrollBar::add-page, QScrollBar::sub-page {{ background:none; }}
QMessageBox {{ background:{PAGE}; }}
QMessageBox QPushButton {{ background:{RAISED}; color:{TEXT}; border:1px solid {BORDER}; border-radius:6px;
    padding:6px 18px; min-width:70px; }}
QMessageBox QPushButton:hover {{ border-color:{AQUA}; }}
QMessageBox QPushButton:focus {{ border-color:{BLUE}; }}
"""


def apply(app: QApplication) -> None:
    app.setStyle("Fusion")
    app.setPalette(palette())
    app.setStyleSheet(STYLESHEET)
