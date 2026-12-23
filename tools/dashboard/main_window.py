# SPDX-License-Identifier: GPL-3.0-or-later
"""The dashboard's window, in the Big Picture design: the title and the line under it from the left edge, Stop,
minimize and close at the top right, a white line, a tab for each group of tiles, the tiles, and what the tiles said
below them. A pane tile's steps run here one after the other, and only one pane tile at a time. A console tile opens
a PowerShell window of its own, which stays open at its end. An open tile opens its file or folder."""

from __future__ import annotations

import base64
import os
import subprocess
from collections.abc import Callable, Sequence
from pathlib import Path

from PyQt6.QtCore import QEvent, QProcess, QProcessEnvironment, Qt
from PyQt6.QtGui import QFontDatabase
from PyQt6.QtWidgets import (QAbstractButton, QFrame, QGridLayout, QHBoxLayout, QLabel, QMainWindow, QMessageBox,
                             QPlainTextEdit, QScrollArea, QTabWidget, QVBoxLayout, QWidget)

from . import APP_NAME, REPO
from .bigview import (GAP, HEADER_GAP, HINT_FONT, KEYS_FONT, MARGIN, MARGIN_BOTTOM, MARGIN_TOP, OUTPUT_H, ROW_GAP,
                      RULE_STYLE, TILE_W, TITLE_FONT, BigTile, InfoButton, Pill, SymbolButton, close_glyph,
                      icon_pixmap, minimize_glyph, scale_for, tab_style)
from .theme import DIM, TEXT
from .tiles import GROUPS, HINTS, PYTHON, TILES, Tile, icon_path, shown

ABOUT = ("<p>One place for the tools of bc250-windows-driver.</p>"
         "<p>A tile under Build, Checks or Dependencies runs here, and its output shows below. One runs at a time. "
         "<b>Stop</b> ends it.</p>"
         "<p>Commit and push, Release and Wiki open in a window of their own. The other tiles open a file or a "
         "folder.</p>"
         "<p>Hold the pointer over a tile to see its command. The wiki's Development page describes every tile.</p>")
LEGEND = "Enter  Open    Q / E  Tab    Esc  Close"
ARROWS = {Qt.Key.Key_Up: "up", Qt.Key.Key_Down: "down", Qt.Key.Key_Left: "left", Qt.Key.Key_Right: "right"}
TAB_KEYS = {Qt.Key.Key_PageUp: -1, Qt.Key.Key_Q: -1, Qt.Key.Key_PageDown: 1, Qt.Key.Key_E: 1}
OUTPUT_LINES = 5000                     # the output keeps its last lines: a long build would slow the window down
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
NEW_CONSOLE = getattr(subprocess, "CREATE_NEW_CONSOLE", 0)


def decode(data: bytes) -> str:
    """A command's output: UTF-8, as Python writes it here. PowerShell writes in the system's code page, which is
    read when the bytes are no UTF-8."""
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return data.decode("oem" if os.name == "nt" else "latin-1", errors="replace")


def quoted(text: str) -> str:
    return "'" + text.replace("'", "''") + "'"


def console_command(tile: Tile) -> list[str]:
    """A console tile's PowerShell window: its script, then a line that keeps the window open, so the last lines can
    be read."""
    script = (f"Set-Location -LiteralPath {quoted(str(REPO))}; try {{ & {quoted(str(REPO / tile.script))} "
              f"{tile.action} }} catch {{ \"$_\" }}; ''; [void](Read-Host 'Press Enter to close this window')")
    encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
    return ["pwsh", "-NoProfile", "-EncodedCommand", encoded]


def open_console(tile: Tile) -> None:
    subprocess.Popen(console_command(tile), cwd=REPO, creationflags=NEW_CONSOLE)


def open_target(path: Path) -> None:
    """A folder in the Explorer. A file without an extension, as CHANGELOG, in Notepad."""
    if path.is_dir():
        os.startfile(path)              # noqa: S606 (a folder of the project)
    else:
        subprocess.Popen(["notepad", str(path)])


def end_tree(pid: int) -> None:
    """Ends a process with every process it started: a build starts the compiler."""
    subprocess.run(["taskkill", "/T", "/F", "/PID", str(pid)], capture_output=True, creationflags=NO_WINDOW)


class MainWindow(QMainWindow):
    def __init__(self, tiles: Sequence[Tile] = TILES, console: Callable[[Tile], None] = open_console,
                 opener: Callable[[Path], None] = open_target, ender: Callable[[int], None] = end_tree):
        """*console*, *opener* and *ender* open a console tile, open a file or folder and end a running step; the
        tests pass their own."""
        super().__init__()
        self.console, self.opener, self.ender = console, opener, ender
        self.setWindowTitle(APP_NAME)
        self.resize(1280, 800)
        self.scale = 1.0
        self.columns = 0
        self.process: QProcess | None = None
        self.job: Tile | None = None
        self.queue: list[tuple[str, tuple[str, ...]]] = []
        self.rest = b""                 # the start of a line whose end has not come yet
        self.stopped = False

        central = QWidget()
        outer = self.outer = QVBoxLayout(central)
        top = self.top = QHBoxLayout()
        heading = QVBoxLayout()
        heading.setSpacing(2)
        title_row = self.title_row = QHBoxLayout()
        self.title = QLabel(APP_NAME)
        title_row.addWidget(self.title)
        self.stamp = QLabel(checkout_stamp())       # the checkout's commit, never a version
        title_row.addWidget(self.stamp, 0, Qt.AlignmentFlag.AlignVCenter)
        self.info = InfoButton(ABOUT, "What this app does")
        title_row.addWidget(self.info, 0, Qt.AlignmentFlag.AlignVCenter)
        title_row.addStretch(1)
        heading.addLayout(title_row)
        self.hint = QLabel()
        heading.addWidget(self.hint)
        top.addLayout(heading, 1)
        self.stop = Pill("Stop", "the running tile", "Stop the tile that runs now")
        self.stop.clicked.connect(self.stop_job)
        self.stop.setEnabled(False)
        top.addWidget(self.stop, 0, Qt.AlignmentFlag.AlignVCenter)
        self.minimize_button = SymbolButton(minimize_glyph(), "Minimize the dashboard.")
        self.minimize_button.clicked.connect(self.showMinimized)
        self.close_button = SymbolButton(close_glyph(), "Close the dashboard.")
        self.close_button.clicked.connect(self.close)
        for button in (self.minimize_button, self.close_button):
            top.addWidget(button, 0, Qt.AlignmentFlag.AlignTop)
        outer.addLayout(top)
        self.rule = QFrame()
        self.rule.setFixedHeight(1)
        outer.addWidget(self.rule)

        self.tabs = QTabWidget()
        self.tabs.setDocumentMode(True)
        self.tabs.tabBar().setDrawBase(False)
        self.tabs.tabBar().setExpanding(False)
        self.tabs.tabBar().setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.groups = [group for group in GROUPS if any(tile.group == group for tile in tiles)]
        self.grids: list[QGridLayout] = []
        self.pages: dict[str, list[BigTile]] = {}
        for group in self.groups:
            content = QWidget()
            column = QVBoxLayout(content)
            column.setContentsMargins(4, 8, 4, 8)
            grid = QGridLayout()
            grid.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
            column.addLayout(grid)
            column.addStretch(1)
            page = QScrollArea()
            page.setWidgetResizable(True)
            page.setFrameShape(QFrame.Shape.NoFrame)
            page.setFocusPolicy(Qt.FocusPolicy.NoFocus)
            page.setStyleSheet("QScrollArea, QScrollArea > QWidget > QWidget { background:transparent; }")
            page.setWidget(content)
            page.installEventFilter(self)       # laid out again when the page itself gets its new width
            self.grids.append(grid)
            self.tabs.addTab(page, group)
            self.pages[group] = [self._tile(tile) for tile in tiles if tile.group == group]
        outer.addWidget(self.tabs, 1)

        self.output = QPlainTextEdit()
        self.output.setReadOnly(True)
        self.output.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        self.output.setFont(QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont))
        self.output.setMaximumBlockCount(OUTPUT_LINES)
        self.output.setFocusPolicy(Qt.FocusPolicy.ClickFocus)
        outer.addWidget(self.output)
        self.keys = QLabel(LEGEND)              # what the keys do
        self.keys.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        outer.addWidget(self.keys)
        self.setCentralWidget(central)
        for control in (self.info, self.stop, self.minimize_button, self.close_button):
            control.installEventFilter(self)    # the arrow keys move on from it, Enter presses it
        self.tabs.currentChanged.connect(self._tab_changed)
        self.set_scale(1.0)
        self._tab_changed(0)

    def _tile(self, tile: Tile) -> BigTile:
        found = BigTile(tile.title, icon_pixmap(icon_path(tile)), tile, tile.text)
        found.setToolTip(f"{tile.text}\n{shown(tile)}")
        found.clicked.connect(lambda _=False, t=tile: self.click(t))
        found.installEventFilter(self)
        return found

    # --- the view -----------------------------------------------------------------------------------------
    def current_tiles(self) -> list[BigTile]:
        return self.pages[self.groups[self.tabs.currentIndex()]]

    def all_tiles(self) -> list[BigTile]:
        return [tile for group in self.groups for tile in self.pages[group]]

    def _tab_changed(self, index: int) -> None:
        self.hint.setText(HINTS[self.groups[index]])
        self.reflow(force=True)
        tiles = self.current_tiles()
        if tiles:
            tiles[0].setFocus(Qt.FocusReason.TabFocusReason)

    def change_tab(self, step: int) -> None:
        self.tabs.setCurrentIndex((self.tabs.currentIndex() + step) % self.tabs.count())

    def nearest(self, origin: QWidget, direction: str) -> QWidget | None:
        """The control nearest to *origin* in *direction*, by their centers: a step straight on counts, a step
        aside counts double."""
        start = origin.mapTo(self, origin.rect().center())
        best, score = None, None
        for widget in (self.info, self.stop, self.minimize_button, self.close_button, *self.current_tiles()):
            if widget is origin or not widget.isVisible() or not widget.isEnabled():
                continue
            center = widget.mapTo(self, widget.rect().center())
            dx, dy = center.x() - start.x(), center.y() - start.y()
            ahead, aside = {"up": (-dy, dx), "down": (dy, dx), "left": (-dx, dy), "right": (dx, dy)}[direction]
            if ahead <= 0:
                continue
            found = ahead + 2 * abs(aside)
            if score is None or found < score:
                best, score = widget, found
        return best

    def set_scale(self, s: float) -> None:
        """Everything at *s* of the full size: a lower window shows the same view smaller."""
        self.scale = s
        self.outer.setContentsMargins(round(MARGIN * s), round(MARGIN_TOP * s), round(MARGIN * s),
                                      round(MARGIN_BOTTOM * s))
        self.outer.setSpacing(round(ROW_GAP * s))
        self.top.setSpacing(round(HEADER_GAP * s))
        self.title_row.setSpacing(round(HEADER_GAP * s))
        self.title.setStyleSheet(f"color:{TEXT}; font-size:{TITLE_FONT.at(s)}px; font-weight:800;")
        self.stamp.setStyleSheet(f"color:{DIM}; font-size:{HINT_FONT.at(s)}px; font-weight:700;")
        self.hint.setStyleSheet(f"color:{TEXT}; font-weight:700; font-size:{HINT_FONT.at(s)}px;")
        self.rule.setStyleSheet(RULE_STYLE)
        self.tabs.tabBar().setStyleSheet(tab_style(s))
        self.tabs.setStyleSheet("QTabWidget::pane { border:none; }")
        self.keys.setStyleSheet(f"color:{DIM}; font-size:{KEYS_FONT.at(s)}px; font-weight:700;")
        self.output.setFixedHeight(round(OUTPUT_H * s))
        for button in (self.stop, self.minimize_button, self.close_button):
            button.set_scale(s)
        for grid in self.grids:
            grid.setSpacing(round(GAP * s))
        for tile in self.all_tiles():
            tile.set_scale(s)
        self.reflow(force=True)

    def reflow(self, force: bool = False) -> None:
        """The open tab's tiles in as many columns as its width holds."""
        page = self.tabs.currentWidget()
        if page is None:
            return
        tile, gap = round(TILE_W * self.scale), round(GAP * self.scale)
        width = page.width() - page.verticalScrollBar().sizeHint().width() - 8
        columns = max(1, (width + gap) // (tile + gap))
        grid = self.grids[self.tabs.currentIndex()]
        if columns == self.columns and grid.count() and not force:
            return
        self.columns = columns
        for one in self.grids:
            while one.count():
                one.takeAt(0)
        for i, found in enumerate(self.current_tiles()):
            grid.addWidget(found, i // columns, i % columns)

    def eventFilter(self, watched, event) -> bool:  # noqa: N802 (Qt override)
        if event.type() == QEvent.Type.Resize and watched is self.tabs.currentWidget():
            self.reflow()
        elif event.type() == QEvent.Type.KeyPress and isinstance(watched, QWidget) and watched.window() is self:
            key = event.key()
            if key in ARROWS:
                target = self.nearest(watched, ARROWS[key])
                if target is not None:
                    target.setFocus(Qt.FocusReason.TabFocusReason)
                    if target in self.current_tiles():
                        self.tabs.currentWidget().ensureWidgetVisible(target, 0, 24)
                return True
            if key in TAB_KEYS:
                self.change_tab(TAB_KEYS[key])
                return True
            if key in (Qt.Key.Key_Return, Qt.Key.Key_Enter) and isinstance(watched, QAbstractButton):
                watched.click()
                return True
        return super().eventFilter(watched, event)

    def keyPressEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if event.key() == Qt.Key.Key_Escape:
            self.close()
            return
        super().keyPressEvent(event)

    def resizeEvent(self, event) -> None:  # noqa: N802 (Qt override)
        super().resizeEvent(event)
        scale = scale_for(event.size().height())
        if scale != self.scale:
            self.set_scale(scale)
        else:
            self.reflow(force=True)

    def say(self, text: str) -> None:
        self.output.appendPlainText(text)

    # --- a click ----------------------------------------------------------------------------------------------
    def click(self, tile: Tile) -> None:
        if tile.kind == "open":
            if tile.target is not None and tile.target.exists():
                self.opener(tile.target)
                self.say(f"{tile.title}: opened {tile.target}")
            else:
                self.say(f"{tile.title}: {tile.missing}: {tile.target}")
            return
        if tile.kind == "console":
            try:
                self.console(tile)
            except OSError as exc:
                self.say(f"{tile.title}: cannot start pwsh ({exc})")
                return
            self.say(f"{tile.title}: opened in a window of its own")
            return
        if self.job is not None:
            self.say(f"{self.job.title} is still running. Stop it first, or wait for its end.")
            return
        self.job, self.queue, self.stopped = tile, list(tile.steps), False
        self.stop.setEnabled(True)
        self.say(f"== {tile.title}")
        self.next_step()

    def next_step(self) -> None:
        program, arguments = self.queue.pop(0)
        self.say(f"> {Path(program).name} {' '.join(arguments)}")
        process = self.process = QProcess(self)
        process.setWorkingDirectory(str(REPO))
        env = QProcessEnvironment.systemEnvironment()
        if program == PYTHON:                   # Python writes UTF-8, and each line at once, when told to
            env.insert("PYTHONUTF8", "1")
            env.insert("PYTHONUNBUFFERED", "1")
        process.setProcessEnvironment(env)
        process.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        process.readyReadStandardOutput.connect(self.read)
        process.finished.connect(self.finished)
        process.errorOccurred.connect(self.failed)
        self.rest = b""
        process.start(program, list(arguments))
        process.closeWriteChannel()             # a command that asks a question gets no answer here

    def read(self) -> None:
        if self.process is None:
            return
        data = self.rest + bytes(self.process.readAllStandardOutput())
        *lines, self.rest = data.split(b"\n")
        for line in lines:
            self.say(decode(line.rstrip(b"\r")))

    def failed(self, error: QProcess.ProcessError) -> None:
        if error == QProcess.ProcessError.FailedToStart and self.process is not None:
            self.say(f"  cannot start {self.process.program()}: {self.process.errorString()}")
            self.process = None
            self.end("stopped: the command did not start")

    def finished(self, code: int, _status) -> None:
        if self.process is None:
            return
        self.read()
        if self.rest:
            self.say(decode(self.rest.rstrip(b"\r")))
            self.rest = b""
        self.process.deleteLater()
        self.process = None
        if self.stopped:
            self.end("stopped by you")
        elif code != 0:
            self.end(f"stopped, exit code {code}")
        elif self.queue:
            self.next_step()
        else:
            self.end("done")

    def end(self, outcome: str) -> None:
        title = self.job.title if self.job else ""
        self.job, self.queue = None, []
        self.stop.setEnabled(False)
        self.say(f"  {title}: {outcome}\n")

    def stop_job(self) -> None:
        if self.process is not None:
            self.stopped = True
            self.queue = []
            self.ender(int(self.process.processId()))

    def closeEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if self.job is not None:
            answer = QMessageBox.question(self, APP_NAME, f"{self.job.title} is still running. Close anyway?",
                                          defaultButton=QMessageBox.StandardButton.No)
            if answer != QMessageBox.StandardButton.Yes:
                event.ignore()
                return
            if self.process is not None:
                self.stopped = True
                self.ender(int(self.process.processId()))
                self.process.waitForFinished(5000)
        super().closeEvent(event)


def checkout_stamp() -> str:
    """The checkout's last commit and its time ("c109b51 · 15-12-2026 03:46"), where an app shows its version;
    "" outside a git checkout. The time is the commit's own, in its own time zone."""
    try:
        out = subprocess.run(["git", "log", "-1", "--format=%h %cd", "--date=format:%d-%m-%Y %H:%M"], cwd=REPO,
                             capture_output=True, text=True, creationflags=NO_WINDOW,
                             env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"}).stdout.split(maxsplit=1)
    except OSError:
        return ""
    return f"{out[0]} · {out[1].strip()}" if len(out) == 2 else ""
