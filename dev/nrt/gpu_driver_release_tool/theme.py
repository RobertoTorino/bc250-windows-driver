# SPDX-License-Identifier: GPL-3.0-or-later
"""The tool's colors: the wiki's (docs/stylesheets/wiki.css), by the names they have there, as GPU Driver Dashboard
has them. The window is the wiki's page, the fields and the output its darkest bar, and what has the focus or is under
the pointer takes its blue and aqua. The states keep Nexus Release Tool's colors: green done, orange the step to do,
red failed, teal running, gray later. tests/test_theme.py fails when a wiki color here is not the wiki's."""

from __future__ import annotations

from PyQt6.QtGui import QColor, QPalette
from PyQt6.QtWidgets import QApplication

PAGE = "#002451"            # --wiki-page: the window
BAR = "#001126"             # --wiki-bar: the fields, the tables, the output, a tooltip
RAISED = "#001c40"          # --wiki-raised: a pill's and a button's face
LINE = "#00346e"            # --wiki-line: a button under the pointer
SELECTION = "#003f8e"       # --wiki-selection: selected text
BORDER = "#404f7d"          # --wiki-border: borders, a neutral pill's edge
BLUE = "#bbdaff"            # --wiki-blue: the focus, the "i", the open tab
AQUA = "#99ffff"            # --wiki-aqua: what is under the pointer
TEXT = "#ffffff"            # --wiki-text
DIM_ALPHA = 0xB8            # the wiki's dimmed text: its text at b8 (--md-default-fg-color--light)
DIM = f"rgba(255,255,255,{DIM_ALPHA})"
MUTED = "#8090a8"           # a pill that cannot be pressed: its text, as a disabled button's

# The states, Nexus Release Tool's
GREEN = "#2e7d32"           # done, passed
ORANGE = "#ef6c00"          # the step to do now
RED = "#c62828"             # failed
TEAL = "#17b6a7"            # running
GREY = BORDER               # later, not known
RUNNING_BLUE = "#1565c0"    # GitHub builds


def palette() -> QPalette:
    p = QPalette()
    role = QPalette.ColorRole
    for r, color in ((role.Window, PAGE), (role.WindowText, TEXT), (role.Base, BAR), (role.AlternateBase, RAISED),
                     (role.Text, TEXT), (role.Button, RAISED), (role.ButtonText, TEXT), (role.ToolTipBase, BAR),
                     (role.ToolTipText, TEXT), (role.Highlight, SELECTION), (role.HighlightedText, TEXT),
                     (role.Link, BLUE), (role.Mid, BORDER), (role.Dark, BORDER), (role.Shadow, BAR),
                     (role.PlaceholderText, MUTED)):
        p.setColor(r, QColor(color))
    return p


STYLESHEET = f"""
QToolTip {{ background:{BAR}; color:{TEXT}; border:1px solid {BORDER}; border-radius:6px; padding:4px 8px; }}
QPlainTextEdit, QLineEdit, QTableWidget, QComboBox {{ background:{BAR}; color:{TEXT}; border:1px solid {BORDER};
    border-radius:6px; padding:4px; }}
QLineEdit:focus, QComboBox:focus {{ border-color:{BLUE}; }}
QTableWidget {{ gridline-color:{BORDER}; selection-background-color:{SELECTION}; }}
QHeaderView::section {{ background:{RAISED}; color:{TEXT}; border:none; border-right:1px solid {BORDER};
    padding:4px 8px; font-weight:700; }}
QPushButton, QToolButton {{ background:{RAISED}; color:{TEXT}; border:1px solid {BORDER}; border-radius:6px;
    padding:6px 14px; }}
QPushButton:hover, QToolButton:hover {{ background:{LINE}; border-color:{AQUA}; }}
QPushButton:focus, QToolButton:focus {{ border-color:{BLUE}; }}
QPushButton:disabled, QToolButton:disabled {{ color:{MUTED}; }}
QMenu {{ background:{BAR}; color:{TEXT}; border:1px solid {BORDER}; }}
QMenu::item:selected {{ background:{SELECTION}; }}
QTabWidget::pane {{ border:1px solid {BORDER}; border-radius:6px; top:-1px; }}
QTabBar::tab {{ background:transparent; color:{DIM}; padding:8px 18px; font-weight:700; border:1px solid transparent;
    border-top-left-radius:6px; border-top-right-radius:6px; }}
QTabBar::tab:selected {{ color:{TEXT}; border-color:{BORDER}; border-bottom-color:{PAGE}; background:{PAGE}; }}
QTabBar::tab:hover {{ color:{AQUA}; }}
QScrollBar:vertical {{ background:{BAR}; width:12px; }}
QScrollBar::handle:vertical {{ background:{RAISED}; border:1px solid {BORDER}; border-radius:5px; min-height:24px; }}
QScrollBar:horizontal {{ background:{BAR}; height:12px; }}
QScrollBar::handle:horizontal {{ background:{RAISED}; border:1px solid {BORDER}; border-radius:5px; min-width:24px; }}
QScrollBar::add-line, QScrollBar::sub-line {{ width:0; height:0; }}
QScrollBar::add-page, QScrollBar::sub-page {{ background:none; }}
QMessageBox {{ background:{PAGE}; }}
"""


def apply(app: QApplication) -> None:
    app.setStyle("Fusion")
    app.setPalette(palette())
    app.setStyleSheet(STYLESHEET)
