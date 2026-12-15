# SPDX-License-Identifier: GPL-3.0-or-later
"""The parts of the window that Nexus Release Tool takes from the bc250-windows suite's core, here in the wiki's
colors: the header with the name and the checkout's commit, the pills (a value in large type, what it is under it,
its state as a thick left edge), the round "i" with its text, the output, and the checker that runs a look at GitHub
off the GUI thread."""

from __future__ import annotations

from collections.abc import Callable

from PyQt6.QtCore import QObject, QPoint, QRectF, Qt, QThread, pyqtSignal
from PyQt6.QtGui import QColor, QFont, QFontDatabase, QPainter, QPen
from PyQt6.QtWidgets import (QAbstractButton, QFrame, QHBoxLayout, QLabel, QPlainTextEdit, QPushButton, QSizePolicy,
                             QVBoxLayout, QWidget)

from .theme import AQUA, BAR, BLUE, BORDER, DIM, GREY, MUTED, RAISED, TEXT


def surface_style(color: str) -> str:
    """A pill's face: the wiki's raised blue, its edge, and *color* as a thick left edge."""
    return (f"QFrame {{ background:{RAISED}; border:1px solid {BORDER}; border-left:4px solid {color}; "
            f"border-radius:8px; color:{TEXT}; }}")


class MetricBox(QFrame):
    """One box of a header row: a big value with a caption, centered. *color* is its left edge."""

    MIN_WIDTH = 120

    def __init__(self, caption: str, color: str = GREY, parent: QWidget | None = None):
        super().__init__(parent)
        self.peers: list[MetricBox] = []        # same_width(): the boxes this one keeps its width with
        self.set_colour(color)
        self.setMinimumWidth(self.MIN_WIDTH)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 7, 11, 7)
        layout.setSpacing(0)
        self.value = QLabel("—")
        self.value.setStyleSheet("font-size:22px; font-weight:800;")
        self.caption = QLabel(caption)
        self.caption.setStyleSheet("font-size:12px; font-weight:600;")
        for label in (self.value, self.caption):
            label.setAlignment(Qt.AlignmentFlag.AlignHCenter)
            layout.addWidget(label)

    def set_value(self, text: str, tooltip: str = "") -> None:
        self.value.setText(text)
        self.setToolTip(tooltip)
        if self.peers:
            _even(self.peers)

    def set_colour(self, color: str) -> None:
        self.colour = color
        self.setStyleSheet(surface_style(color) + "QLabel { background:transparent; border:none; }"
                           f"QLabel:disabled {{ color:{MUTED}; }}")


class Pill(MetricBox):
    """A header pill that is a button: the aqua edge under the pointer, the blue one with the focus. A click, Enter or
    Space emits clicked."""

    clicked = pyqtSignal()

    def __init__(self, value: str, caption: str, tooltip: str = "", color: str = GREY):
        super().__init__(caption, color)
        self.setObjectName("pill")
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setSizePolicy(QSizePolicy.Policy.Fixed, QSizePolicy.Policy.Fixed)
        self.set_value(value, tooltip)

    def set_colour(self, color: str) -> None:
        super().set_colour(color)
        self.setStyleSheet(self.styleSheet() + f"#pill:hover {{ border-color:{AQUA}; }}"
                           f"#pill:focus {{ border-color:{BLUE}; }}")

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if event.button() == Qt.MouseButton.LeftButton and self.rect().contains(event.position().toPoint()):
            self.clicked.emit()
        super().mouseReleaseEvent(event)

    def keyPressEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if event.key() in (Qt.Key.Key_Return, Qt.Key.Key_Enter, Qt.Key.Key_Space):
            self.clicked.emit()
            return
        super().keyPressEvent(event)

    def click(self) -> None:
        self.clicked.emit()


class ActionPill(Pill):
    """An action as a pill: its name in large type, what it works on under it. click() does nothing while it is off,
    as a button's."""

    def text(self) -> str:
        return self.value.text()

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if self.isEnabled():
            super().mouseReleaseEvent(event)

    def click(self) -> None:
        if self.isEnabled():
            self.clicked.emit()


def same_width(boxes: list[MetricBox]) -> None:
    """A row of boxes or pills all as wide as the widest, and again whenever a value changes."""
    for box in boxes:
        box.peers = boxes
    _even(boxes)


def _even(boxes: list[MetricBox]) -> None:
    width = max([MetricBox.MIN_WIDTH, *(box.sizeHint().width() for box in boxes)])
    for box in boxes:
        box.setMinimumWidth(width)


class Terminal(QPlainTextEdit):
    """Read-only monospace output."""

    def __init__(self, parent: QWidget | None = None):
        super().__init__(parent)
        self.setReadOnly(True)
        self.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        self.setFont(QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont))

    def set_text(self, text: str) -> None:
        """Replace the text; stays scrolled to the end if it was there."""
        bar = self.verticalScrollBar()
        at_end = bar.value() >= bar.maximum() - 2
        self.setPlainText(text)
        if at_end:
            bar.setValue(bar.maximum())


class InfoButton(QAbstractButton):
    """A round "i" in the wiki's blue that shows a text on a click, until a click anywhere."""

    SIZE, MAX_WIDTH = 24, 460

    def __init__(self, text: str, tooltip: str):
        super().__init__()
        self.text_ = text
        self.popup: QWidget | None = None
        self.setToolTip(tooltip)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFixedSize(self.SIZE, self.SIZE)
        self.clicked.connect(self.show_text)

    def set_text(self, text: str) -> None:
        self.text_ = text

    def paintEvent(self, event) -> None:  # noqa: N802 (Qt override)
        painter = QPainter(self)
        painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.TextAntialiasing)
        hover = self.underMouse() or self.hasFocus()
        painter.setPen(QPen(QColor(AQUA), 2) if hover else Qt.PenStyle.NoPen)
        painter.setBrush(QColor(AQUA if self.underMouse() else BLUE))
        painter.drawEllipse(QRectF(self.rect()).adjusted(1, 1, -1, -1))
        font = QFont("Georgia")
        font.setStyleHint(QFont.StyleHint.Serif)
        font.setItalic(True)
        font.setBold(True)
        font.setPixelSize(self.SIZE - 8)
        painter.setFont(font)
        painter.setPen(QColor(BAR))
        painter.drawText(self.rect(), int(Qt.AlignmentFlag.AlignCenter), "i")
        painter.end()

    def show_text(self) -> None:
        if self.popup is not None:
            self.popup.deleteLater()
        self.popup = QWidget(self.window(), Qt.WindowType.Popup | Qt.WindowType.FramelessWindowHint)
        self.popup.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        box = QVBoxLayout(self.popup)
        box.setContentsMargins(0, 0, 0, 0)
        label = QLabel(self.text_)
        label.setWordWrap(True)
        label.setStyleSheet(f"QLabel {{ background:{BAR}; color:{TEXT}; border:1px solid {BLUE}; "
                            "border-radius:6px; padding:8px 10px; font-size:13px; }")
        label.setFixedWidth(self.MAX_WIDTH)
        box.addWidget(label)
        self.popup.adjustSize()
        where = self.mapToGlobal(QPoint(self.width() - self.MAX_WIDTH, self.height() + 6))
        self.popup.move(where)
        self.popup.show()


class AppHeader(QHBoxLayout):
    """The window's first lines: the name with the checkout's commit beside it, actions at the right end of that
    row, and a second row of pills under it."""

    def __init__(self, name: str, stamp: str = ""):
        super().__init__()
        right = QVBoxLayout()
        right.setSpacing(6)
        self.title = QLabel(name + (f"  <span style='color:{DIM}; font-size:14px;'>{stamp}</span>" if stamp else ""))
        self.title.setStyleSheet(f"color:{TEXT}; font-size:24px; font-weight:800;")
        self.title_row = QHBoxLayout()
        self.title_row.addWidget(self.title)
        self.title_row.addStretch(1)
        self.second_row = QHBoxLayout()
        self.second_row.setSpacing(8)
        right.addLayout(self.title_row)
        right.addLayout(self.second_row)
        self.addLayout(right, 1)

    def add_action(self, widget: QWidget) -> None:
        self.title_row.addWidget(widget)

    def add_second(self, widget: QWidget) -> None:
        self.second_row.addWidget(widget)


def accent_button(text: str, tooltip: str = "") -> QPushButton:
    button = QPushButton(text)
    button.setToolTip(tooltip)
    return button


class _Worker(QThread):
    result = pyqtSignal(object)
    orphans: list["_Worker"] = []           # still blocked in a network call when the window closed

    def __init__(self, job: Callable[[], object]):
        super().__init__()
        self.job = job

    def run(self) -> None:
        try:
            found = self.job()
        except Exception as exc:            # noqa: BLE001 (a thread must not end on an error: PyQt6 would abort)
            found = exc
        self.result.emit(found)


class UpdateChecker(QObject):
    """Runs a look off the GUI thread and emits finished(result) on it. One at a time: start() returns False while
    one runs. An error the look raises comes back as its result."""

    finished = pyqtSignal(object)

    def __init__(self, parent: QObject | None = None):
        super().__init__(parent)
        self._thread: _Worker | None = None

    @property
    def running(self) -> bool:
        return self._thread is not None

    def start(self, job: Callable[[], object]) -> bool:
        if self._thread is not None:
            return False
        self._thread = _Worker(job)
        self._thread.result.connect(self._done)
        self._thread.start()
        return True

    def _done(self, result: object) -> None:
        thread, self._thread = self._thread, None
        if thread is not None:
            thread.wait()
            thread.deleteLater()
        self.finished.emit(result)

    def stop(self, timeout_ms: int = 2000) -> None:
        """Wait for a running look (on close), at most *timeout_ms*; its result is dropped."""
        if self._thread is not None:
            thread, self._thread = self._thread, None
            thread.result.disconnect(self._done)
            if not thread.wait(timeout_ms):
                _Worker.orphans.append(thread)
