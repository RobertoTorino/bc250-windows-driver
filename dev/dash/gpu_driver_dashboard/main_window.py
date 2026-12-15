# SPDX-License-Identifier: GPL-3.0-or-later
"""The dashboard's window, in the Big Picture design (bigview.py): two tabs, Development (the development apps in
dev/) and Wiki (the project's wiki served from the checkout), and what happened below. A click on an app's tile starts
it with its run.ps1, in a process group of its own, and says where its log is. A tile is grayed out where the app has
no run.ps1."""

from __future__ import annotations

import socket
import subprocess
from pathlib import Path

from PyQt6.QtCore import QEvent, Qt, QTimer, QUrl
from PyQt6.QtGui import QDesktopServices, QFontDatabase
from PyQt6.QtWidgets import (QAbstractButton, QCheckBox, QFrame, QGridLayout, QHBoxLayout, QLabel, QMainWindow,
                             QPlainTextEdit, QScrollArea, QTabWidget, QVBoxLayout, QWidget)

from . import APP_NAME, CHECKOUT, local
from .bigview import (GAP, HEADER_GAP, HINT_FONT, KEYS_FONT, MARGIN, MARGIN_BOTTOM, MARGIN_TOP, OUTPUT_H, ROW_GAP,
                      RULE_STYLE, TILE_W, TITLE_FONT, BigTile, InfoButton, SymbolButton, close_glyph, minimize_glyph,
                      picture, scale_for, tab_style)
from .checkout import LOG_HOME, DevApp, checkout_stamp, dev_apps, start
from .theme import DIM, TEXT

LOCAL_LOG_DIR = LOG_HOME / "local"          # the wiki's server output
ABOUT = ("<p>One place for the development apps of bc250-windows-driver.</p>"
         "<p>The Development tab holds the apps in the folder dev of this checkout. Each opens a window of its own, "
         "which keeps running when the dashboard closes. Its output goes to a log, which the line below names.</p>"
         "<p>A tile turns gray where the app has no run.ps1.</p>"
         "<p>The Wiki tab serves the project's wiki from this checkout.</p>")
WIKI_ABOUT = (
    "Click the icon to serve the project's wiki from this checkout with <code>mkdocs serve</code>. It opens in the "
    "browser, and it rebuilds on every save. With <b>Wiki on the network</b> checked, the other devices can open it "
    f"too, on a port of its own. The addresses show below. The server writes its output to <code>{LOCAL_LOG_DIR}"
    "</code>.")
TAB_LABELS = ("Development", "Wiki")
WIKI_TAB = 1
LEGEND = "Enter  Open    Q / E  Tab    Esc  Close"
ARROWS = {Qt.Key.Key_Up: "up", Qt.Key.Key_Down: "down", Qt.Key.Key_Left: "left", Qt.Key.Key_Right: "right"}
TAB_KEYS = {Qt.Key.Key_PageUp: -1, Qt.Key.Key_Q: -1, Qt.Key.Key_PageDown: 1, Qt.Key.Key_E: 1}
TAB_HINTS = ("Click a tile. The app opens in a window of its own.",
             "Click the icon to serve the wiki from this checkout.")
NO_APPS = "There are no development apps in dev/ yet. Each app you add there gets a tile here."


def answers(url: str) -> bool:
    """True when something listens at the host and port of *url*: a local server that is up."""
    address = QUrl(url)
    try:
        with socket.create_connection((address.host(), address.port(80)), timeout=0.2):
            return True
    except OSError:
        return False


def open_url(url: str) -> None:
    QDesktopServices.openUrl(QUrl(url))


def log_tail(log: Path, lines: int = 20) -> str:
    try:
        return "\n".join(log.read_text(encoding="utf-8", errors="replace").splitlines()[-lines:])
    except OSError:
        return ""


def start_local(command: list[str], cwd: Path, log: Path) -> subprocess.Popen:
    """Starts the wiki's server in a process group of its own, so it keeps running when this window closes; its
    output goes to *log*."""
    log.parent.mkdir(parents=True, exist_ok=True)
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
    with open(log, "wb") as out:
        return subprocess.Popen(command, cwd=cwd, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                                creationflags=flags)


class MainWindow(QMainWindow):
    def __init__(self, root: Path = CHECKOUT, starter=start, start_local=start_local, opener=open_url):
        """*root*: the checkout; *starter* starts a development app (checkout.start); *start_local* starts the wiki's
        server; *opener* opens a page in the browser. The tests pass their own."""
        super().__init__()
        self.root = root
        self.starter, self.start_local, self.opener = starter, start_local, opener
        self.setWindowTitle(APP_NAME)
        self.resize(1280, 800)
        self.apps = dev_apps(root)
        self.scale = 1.0
        self.columns = 0                        # the tiles' columns, from the open tab's width

        # The title and the line under it from the left edge, minimize and close at the top right, a line, the
        # tabs, the tiles; what happened under them
        central = QWidget()
        outer = self.outer = QVBoxLayout(central)
        top = self.top = QHBoxLayout()
        heading = QVBoxLayout()
        heading.setSpacing(2)
        title_row = self.title_row = QHBoxLayout()
        self.title = QLabel(APP_NAME)
        title_row.addWidget(self.title)
        self.stamp = QLabel(checkout_stamp(root))       # the checkout's commit, never a version
        title_row.addWidget(self.stamp, 0, Qt.AlignmentFlag.AlignVCenter)
        self.info = InfoButton(ABOUT, "What this app does")
        title_row.addWidget(self.info, 0, Qt.AlignmentFlag.AlignVCenter)
        title_row.addStretch(1)
        heading.addLayout(title_row)
        self.hint = QLabel()
        heading.addWidget(self.hint)
        top.addLayout(heading, 1)
        self.minimize_button = SymbolButton(minimize_glyph(), "Minimize the dashboard.")
        self.minimize_button.clicked.connect(self.showMinimized)
        self.close_button = SymbolButton(close_glyph(), "Close the dashboard. The apps it started keep running.")
        self.close_button.clicked.connect(self.close)
        for button in (self.minimize_button, self.close_button):
            top.addWidget(button, 0, Qt.AlignmentFlag.AlignTop)
        outer.addLayout(top)
        self.rule = QFrame()
        self.rule.setFixedHeight(1)
        outer.addWidget(self.rule)

        # The tabs; in their corner, on Wiki, its "i" and Wiki on the network
        self.tabs = QTabWidget()
        self.tabs.setDocumentMode(True)
        self.tabs.tabBar().setDrawBase(False)
        self.tabs.tabBar().setExpanding(False)
        self.tabs.tabBar().setFocusPolicy(Qt.FocusPolicy.NoFocus)
        corner = QWidget()
        corner_row = QHBoxLayout(corner)
        corner_row.setContentsMargins(0, 0, 0, 0)
        self.wiki_info = InfoButton(WIKI_ABOUT, "Wiki")
        corner_row.addWidget(self.wiki_info, 0, Qt.AlignmentFlag.AlignVCenter)
        self.network_box = QCheckBox("Wiki on the network")
        self.network_box.setToolTip("Serve the wiki on every address of this computer, on a port of its own. The "
                                    "other devices on the network can open it too. Its addresses show below once it "
                                    "has started")
        self.network_box.toggled.connect(lambda _on: self.fill_wiki())
        corner_row.addWidget(self.network_box, 0, Qt.AlignmentFlag.AlignVCenter)
        self.tabs.setCornerWidget(corner, Qt.Corner.TopRightCorner)
        self.grids: list[QGridLayout] = []
        self.empty = QLabel(NO_APPS)            # the Development tab while dev/ holds no app
        self.empty.setWordWrap(True)
        for label in TAB_LABELS:
            content = QWidget()
            column = QVBoxLayout(content)
            column.setContentsMargins(4, 8, 4, 8)
            grid = QGridLayout()
            grid.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
            column.addLayout(grid)
            if label == TAB_LABELS[0]:
                column.addWidget(self.empty)
            column.addStretch(1)
            page = QScrollArea()
            page.setWidgetResizable(True)
            page.setFrameShape(QFrame.Shape.NoFrame)
            page.setFocusPolicy(Qt.FocusPolicy.NoFocus)
            page.setStyleSheet("QScrollArea, QScrollArea > QWidget > QWidget { background:transparent; }")
            page.setWidget(content)
            page.installEventFilter(self)       # laid out again when the page itself gets its new width
            self.grids.append(grid)
            self.tabs.addTab(page, label)
        outer.addWidget(self.tabs, 1)
        self.tabs.currentChanged.connect(self._tab_changed)
        self.tiles: list[BigTile] = []
        self.wiki: list[BigTile] = []
        self.running: list[tuple[local.Launch, subprocess.Popen, Path]] = []
        self.waiting: list[str] = []            # servers started, whose page opens once they answer
        self.timer = QTimer(self, interval=1000)
        self.timer.timeout.connect(self.poll)

        self.output = QPlainTextEdit()
        self.output.setReadOnly(True)
        self.output.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        self.output.setFont(QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont))
        self.output.setMaximumBlockCount(2000)
        self.output.setFocusPolicy(Qt.FocusPolicy.ClickFocus)
        outer.addWidget(self.output)
        self.keys = QLabel(LEGEND)                      # what the keys do
        self.keys.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        outer.addWidget(self.keys)
        self.setCentralWidget(central)
        for control in (self.info, self.minimize_button, self.close_button, self.wiki_info, self.network_box):
            control.installEventFilter(self)            # the arrow keys move on from it, Enter presses it
        self.fill()
        self._tab_changed(0)
        self.set_scale(1.0)

    # --- the view -----------------------------------------------------------------------------------------
    def _tab_changed(self, index: int) -> None:
        self.hint.setText(TAB_HINTS[index])
        self.tabs.cornerWidget().setVisible(index == WIKI_TAB)
        self.reflow(force=True)
        self.focus_first()

    def current_tiles(self) -> list[BigTile]:
        return self.wiki if self.tabs.currentIndex() == WIKI_TAB else self.tiles

    def focus_first(self) -> None:
        """The open tab's first tile that runs here."""
        found = next((tile for tile in self.current_tiles() if tile.isEnabled()), None)
        if found is not None:
            found.setFocus(Qt.FocusReason.TabFocusReason)

    def change_tab(self, step: int) -> None:
        self.tabs.setCurrentIndex((self.tabs.currentIndex() + step) % self.tabs.count())

    def nearest(self, origin: QWidget, direction: str) -> QWidget | None:
        """The control nearest to *origin* in *direction*, by their centers: a step straight on counts, a step
        aside counts double."""
        start_at = origin.mapTo(self, origin.rect().center())
        best, score = None, None
        controls = (self.info, self.minimize_button, self.close_button, self.wiki_info, self.network_box,
                    *self.current_tiles())
        for widget in controls:
            if widget is origin or not widget.isVisible() or not widget.isEnabled():
                continue
            center = widget.mapTo(self, widget.rect().center())
            dx, dy = center.x() - start_at.x(), center.y() - start_at.y()
            ahead, aside = {"up": (-dy, dx), "down": (dy, dx), "left": (-dx, dy), "right": (dx, dy)}[direction]
            if ahead <= 0:
                continue
            found = ahead + 2 * abs(aside)
            if score is None or found < score:
                best, score = widget, found
        return best

    def set_scale(self, scale: float) -> None:
        """Everything at *scale* of the full size: a lower window shows the same view smaller."""
        self.scale = s = scale
        self.outer.setContentsMargins(round(MARGIN * s), round(MARGIN_TOP * s), round(MARGIN * s),
                                      round(MARGIN_BOTTOM * s))
        self.outer.setSpacing(round(ROW_GAP * s))
        self.top.setSpacing(round(HEADER_GAP * s))
        self.title_row.setSpacing(round(HEADER_GAP * s))
        self.title.setStyleSheet(f"color:{TEXT}; font-size:{TITLE_FONT.at(s)}px; font-weight:800;")
        self.stamp.setStyleSheet(f"color:{DIM}; font-size:{HINT_FONT.at(s)}px; font-weight:700;")
        self.hint.setStyleSheet(f"color:{TEXT}; font-weight:700; font-size:{HINT_FONT.at(s)}px;")
        self.empty.setStyleSheet(f"color:{DIM}; font-weight:700; font-size:{HINT_FONT.at(s)}px;")
        self.rule.setStyleSheet(RULE_STYLE)
        self.tabs.tabBar().setStyleSheet(tab_style(s))
        self.tabs.setStyleSheet("QTabWidget::pane { border:none; }")
        self.keys.setStyleSheet(f"color:{DIM}; font-size:{KEYS_FONT.at(s)}px; font-weight:700;")
        self.network_box.setStyleSheet(f"color:{TEXT}; font-size:{HINT_FONT.at(s)}px; font-weight:700;")
        self.output.setFixedHeight(round(OUTPUT_H * s))
        for button in (self.minimize_button, self.close_button):
            button.set_scale(s)
        for grid in self.grids:
            grid.setSpacing(round(GAP * s))
        for tile in (*self.tiles, *self.wiki):
            tile.set_scale(s)
        self.reflow(force=True)

    def reflow(self, force: bool = False) -> None:
        """The open tab's tiles in as many columns as its width holds."""
        page = self.tabs.currentWidget()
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

    # --- the tiles -----------------------------------------------------------------------------------------
    def fill(self) -> None:
        old, self.tiles = self.tiles, [self._tile(app) for app in self.apps]
        self.empty.setVisible(not self.tiles)
        self._swap(old, self.tiles)
        self.fill_wiki()

    def _tile(self, app: DevApp) -> BigTile:
        off = "" if app.runs_here else f"{app.name} has no {app.script.name}."
        found = BigTile(app.name, picture(app.icon), app)
        found.setToolTip(off or f"{app.name}: {app.script.name} in {app.folder}")
        found.setEnabled(not off)
        found.clicked.connect(lambda _=False, a=app: self.run(a))
        found.installEventFilter(self)
        return found

    def fill_wiki(self) -> None:
        """The icon under Wiki: the project's wiki, served from the checkout."""
        found = []
        for target in local.targets(self.root, self.network_box.isChecked()):
            tile = BigTile(target.name, picture(target.icon), target)
            tile.setToolTip(" ".join(("python -m", target.module, *target.args)) + f" in {target.folder}"
                            f"\nopens {target.url}")
            tile.clicked.connect(lambda _=False, t=target: self.run_wiki(t))
            tile.installEventFilter(self)
            found.append(tile)
        old, self.wiki = self.wiki, found
        self._swap(old, found)

    def _swap(self, old: list[BigTile], new: list[BigTile]) -> None:
        """*new* tiles laid out in place of *old*, at the view's scale."""
        for tile in old:
            tile.deleteLater()
        for tile in new:
            tile.set_scale(self.scale)
        self.reflow(force=True)

    # --- a click ----------------------------------------------------------------------------------------------
    def run(self, app: DevApp) -> None:
        """Starts *app* in a window of its own."""
        if not app.runs_here:
            self.say(f"{app.name} has no {app.script.name}.")
            return
        try:
            self.starter(app)
        except OSError as exc:
            self.say(f"{app.name}: could not start ({exc})")
            return
        self.say(f"{app.name} started from {app.folder} (log: {app.log})")

    def run_wiki(self, target: local.Launch) -> None:
        if answers(target.url):
            # Already up, started here or before: mkdocs would only fail on the taken port.
            self.opener(target.url)
            self.say(f"{target.label} is already running, so {target.url} opened." +
                     (f"\n{target.note}" if target.note else ""))
            return
        log = LOCAL_LOG_DIR / target.log_name
        try:
            process = self.start_local(local.launch_command(target), target.folder, log)
        except OSError as exc:
            self.say(f"{target.label}: could not start ({exc})")
            return
        self.running.append((target, process, log))
        self.waiting.append(target.url)
        self.timer.start()
        self.say(f"{target.label} started from {target.folder} (log: {log}). {target.url} opens once it is up." +
                 (f"\n{target.note}" if target.note else ""))

    def poll(self) -> None:
        for entry in list(self.running):
            target, process, log = entry
            code = process.poll()
            if code is None:
                if target.url in self.waiting and answers(target.url):
                    self.waiting.remove(target.url)
                    self.opener(target.url)
                continue
            self.running.remove(entry)
            if target.url in self.waiting:
                self.waiting.remove(target.url)
            if code == 0:
                self.say(f"{target.label} closed.")
            else:
                tail = log_tail(log)
                self.say(f"{target.label} stopped with exit code {code}" +
                         (f". The end of {log}:\n{tail}" if tail else "."))
        if not self.running:
            self.timer.stop()
