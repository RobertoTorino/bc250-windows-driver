# SPDX-License-Identifier: GPL-3.0-or-later
"""The window's parts in the Big Picture design of the bc250-windows suite's Nexus Dashboard: the big symbols at
the top right, the big tiles, the "i" with its text, the Stop pill and the tabs. The sizes are that dashboard's,
which has them from the suite's portal. The colors are the wiki's (theme.py)."""

from __future__ import annotations

from dataclasses import dataclass

from PyQt6.QtCore import QPoint, QPointF, QRect, QRectF, QSize, Qt
from PyQt6.QtGui import QColor, QFont, QFontMetrics, QIcon, QPainter, QPen, QPixmap
from PyQt6.QtSvg import QSvgRenderer
from PyQt6.QtWidgets import QAbstractButton, QLabel, QVBoxLayout, QWidget

from .theme import AQUA, BAR, BLUE, BORDER, DIM, LINE, RAISED, TEXT, dim


@dataclass(frozen=True)
class Size:
    """A size in px at full size, never below *least* at a smaller scale."""

    full: int
    least: int = 0

    def at(self, scale: float) -> int:
        return max(self.least, round(self.full * scale))


FULL_HEIGHT = 1000              # a window this high or higher is drawn at full size, a lower one smaller
SMALLEST = 0.68                 # 1280 x 720 is about this
MARGIN = 48                     # left and right
MARGIN_TOP, MARGIN_BOTTOM = 28, 20  # over the header and under the last row
ROW_GAP = 16                    # between the header, the line, the tabs, the tiles and the output
HEADER_GAP = 12                 # between the parts of the title row
TITLE_FONT = Size(44)           # the dashboard's name
HINT_FONT = Size(18, 13)        # the line under the title: what the open tab is for
SYMBOL_PX = 78                  # minimize and close: a square this large, its glyph GLYPH_PX
GLYPH_PX = 56
SYMBOL_RADIUS = 16              # the frame with the focus or under the pointer
INFO_PX = 28                    # the round "i"
TAB_FONT = Size(24, 15)         # a tab's name
TAB_PAD = (10, 26)              # around a tab's name: top and bottom, left and right
TAB_RADIUS = 10                 # the corners of the open tab's frame
TAB_EDGE = Size(2, 1)           # the frame of the open tab
TAB_GAP = 6                     # between the tabs, not scaled
TILE_W, TILE_H = 244, 294       # a tile
ICON_PX = 184                   # the icon on a tile
GAP = 20                        # between the tiles
TILE_RADIUS = 22                # the frame with the focus or under the pointer
ICON_TOP = 18                   # the icon's distance from the tile's top
NAME_FONT = Size(22, 15)        # the name on its tile
NAME_GAP, NAME_H = 12, 56       # the name under the icon: its distance from it and its room (two lines)
STATE_FONT = Size(15, 12)       # the line under the name
STATE_H = 24                    # that line's height
KEYS_FONT = Size(24, 16)        # the line at the bottom: what the keys do
PILL_FONT, PILL_CAPTION = Size(22, 15), Size(13, 11)    # the Stop pill: its word and the line under it
OUTPUT_H = 270                  # what the tiles said, under them: room for a build's last lines


def scale_for(height: int) -> float:
    """The view's scale for a window *height* px high: full size from FULL_HEIGHT up."""
    return round(max(SMALLEST, min(1.0, height / FULL_HEIGHT)), 2)


def svg_pixmap(path, side: int = 368) -> QPixmap:
    """An SVG drawn once, large, so a tile scales it down smoothly."""
    pixmap = QPixmap(side, side)
    pixmap.fill(Qt.GlobalColor.transparent)
    painter = QPainter(pixmap)
    QSvgRenderer(str(path)).render(painter)
    painter.end()
    return pixmap


def icon_pixmap(path, side: int = 368) -> QPixmap:
    """A tile's icon, large, so a tile scales it down smoothly: an SVG is drawn, any other picture is read."""
    if str(path).lower().endswith(".svg"):
        return svg_pixmap(path, side)
    return QPixmap(str(path)).scaled(side, side, Qt.AspectRatioMode.KeepAspectRatio,
                                     Qt.TransformationMode.SmoothTransformation)


def _glyph(lines: list[tuple[float, float, float, float]]) -> QIcon:
    """A minimize or close glyph: bold lines on a 64 x 64 grid, drawn at 256 px in the wiki's text color."""
    pixmap = QPixmap(256, 256)
    pixmap.fill(Qt.GlobalColor.transparent)
    painter = QPainter(pixmap)
    painter.setRenderHint(QPainter.RenderHint.Antialiasing)
    painter.scale(4, 4)
    pen = QPen(QColor(TEXT), 9)
    pen.setCapStyle(Qt.PenCapStyle.RoundCap)
    painter.setPen(pen)
    for x1, y1, x2, y2 in lines:
        painter.drawLine(QPointF(x1, y1), QPointF(x2, y2))
    painter.end()
    return QIcon(pixmap)


def minimize_glyph() -> QIcon:
    return _glyph([(16, 32, 48, 32)])


def close_glyph() -> QIcon:
    return _glyph([(16, 16, 48, 48), (48, 16, 16, 48)])


def _frame(painter: QPainter, rect: QRectF, radius: float, focused: bool, width: int) -> None:
    """The frame of what has the focus (the wiki's blue) or is under the pointer (a faint aqua)."""
    fill = QColor(AQUA)
    fill.setAlpha(40 if focused else 24)
    painter.setBrush(fill)
    painter.setPen(QPen(QColor(BLUE), width) if focused else Qt.PenStyle.NoPen)
    painter.drawRoundedRect(rect, radius, radius)


class HoverButton(QAbstractButton):
    """A button drawn by its paintEvent, again when the pointer comes or goes."""

    def __init__(self):
        super().__init__()
        self.scale = 1.0
        self.setCursor(Qt.CursorShape.PointingHandCursor)

    def set_scale(self, scale: float) -> None:
        self.scale = scale
        self.setFixedSize(self.sizeHint())
        self.update()

    def enterEvent(self, event) -> None:  # noqa: N802 (Qt override)
        super().enterEvent(event)
        self.update()

    def leaveEvent(self, event) -> None:  # noqa: N802 (Qt override)
        super().leaveEvent(event)
        self.update()


class SymbolButton(HoverButton):
    """A big symbol at the top right: the glyph alone, what it does in its tooltip."""

    def __init__(self, glyph: QIcon, tooltip: str):
        super().__init__()
        self.glyph = glyph
        self.setToolTip(tooltip)
        self.set_scale(1.0)

    def sizeHint(self) -> QSize:  # noqa: N802 (Qt override)
        return QSize(round(SYMBOL_PX * self.scale), round(SYMBOL_PX * self.scale))

    def paintEvent(self, event) -> None:  # noqa: N802 (Qt override)
        s = self.scale
        painter = QPainter(self)
        painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.SmoothPixmapTransform)
        if self.hasFocus() or self.underMouse():
            _frame(painter, QRectF(self.rect()).adjusted(2, 2, -2, -2), SYMBOL_RADIUS * s, self.hasFocus(), 3)
        side = round(GLYPH_PX * s)
        self.glyph.paint(painter, QRect((self.width() - side) // 2, (self.height() - side) // 2, side, side))
        painter.end()


class BigTile(HoverButton):
    """One tile: a large icon, the name under it and a short line under that. *data* is what a click works on."""

    def __init__(self, name: str, icon: QPixmap, data, status: str = ""):
        super().__init__()
        self.pixmap, self.data, self.status = icon, data, status
        self.setText(name)                      # drawn by paintEvent, read by text()
        self._shown: tuple[int, float] | None = None
        self._scaled = QPixmap()
        self.setMouseTracking(True)
        self.set_scale(1.0)

    def _picture(self, side: int) -> QPixmap:
        """The icon at the tile's size in the screen's own pixels, scaled once from the large original."""
        ratio = self.devicePixelRatioF()
        if (side, ratio) != self._shown:
            self._scaled = self.pixmap.scaled(round(side * ratio), round(side * ratio),
                                              Qt.AspectRatioMode.KeepAspectRatio,
                                              Qt.TransformationMode.SmoothTransformation)
            self._scaled.setDevicePixelRatio(ratio)
            self._shown = (side, ratio)
        return self._scaled

    def sizeHint(self) -> QSize:  # noqa: N802 (Qt override)
        return QSize(round(TILE_W * self.scale), round(TILE_H * self.scale))

    def paintEvent(self, event) -> None:  # noqa: N802 (Qt override)
        s, width = self.scale, self.width()
        painter = QPainter(self)
        painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.SmoothPixmapTransform
                               | QPainter.RenderHint.TextAntialiasing)
        if (self.hasFocus() or self.underMouse()) and self.isEnabled():
            _frame(painter, QRectF(self.rect()).adjusted(3, 3, -3, -3), TILE_RADIUS * s, self.hasFocus(), 4)
        if not self.isEnabled():
            painter.setOpacity(0.45)
        side = round(ICON_PX * s)
        icon = QRect((width - side) // 2, round(ICON_TOP * s), side, side)
        if not self.pixmap.isNull():
            painter.drawPixmap(icon.topLeft(), self._picture(side))
        font = QFont(self.font())
        font.setPixelSize(NAME_FONT.at(s))
        font.setBold(True)
        painter.setFont(font)
        painter.setPen(QColor(TEXT))
        room = QRect(10, icon.bottom() + round(NAME_GAP * s), width - 20, round(NAME_H * s))
        flags = int(Qt.AlignmentFlag.AlignHCenter | Qt.AlignmentFlag.AlignTop | Qt.TextFlag.TextWordWrap)
        name = painter.boundingRect(room, flags, self.text()).intersected(room)
        painter.drawText(room, flags, self.text())
        if self.status:
            small = QFont(font)
            small.setPixelSize(STATE_FONT.at(s))
            painter.setFont(small)
            painter.setPen(dim())
            elided = QFontMetrics(small).elidedText(self.status, Qt.TextElideMode.ElideRight, width - 20)
            painter.drawText(QRect(10, name.bottom() + 1, width - 20, round(STATE_H * s)),
                             int(Qt.AlignmentFlag.AlignHCenter | Qt.AlignmentFlag.AlignVCenter), elided)
        painter.end()


class Pill(HoverButton):
    """An action as a pill, as the suite's ActionPill: the action in large type, what it works on under it, a thick
    left edge. Off, it is dimmed."""

    def __init__(self, text: str, caption: str, tooltip: str):
        super().__init__()
        self.setText(text)
        self.caption = caption
        self.setToolTip(tooltip)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.set_scale(1.0)

    def _fonts(self) -> tuple[QFont, QFont]:
        big, small = QFont(self.font()), QFont(self.font())
        big.setPixelSize(PILL_FONT.at(self.scale))
        big.setBold(True)
        small.setPixelSize(PILL_CAPTION.at(self.scale))
        return big, small

    def sizeHint(self) -> QSize:  # noqa: N802 (Qt override)
        big, small = self._fonts()
        text_w = max(QFontMetrics(big).horizontalAdvance(self.text()),
                     QFontMetrics(small).horizontalAdvance(self.caption))
        return QSize(text_w + round(44 * self.scale),
                     QFontMetrics(big).height() + QFontMetrics(small).height() + round(16 * self.scale))

    def paintEvent(self, event) -> None:  # noqa: N802 (Qt override)
        on = self.isEnabled()
        painter = QPainter(self)
        painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.TextAntialiasing)
        if not on:
            painter.setOpacity(0.4)
        hover = on and (self.underMouse() or self.hasFocus())
        painter.setPen(QPen(QColor(AQUA if self.underMouse() and on else BLUE if self.hasFocus() else BORDER), 1))
        painter.setBrush(QColor(LINE if hover else RAISED))
        rect = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        painter.drawRoundedRect(rect, 8, 8)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.setBrush(QColor(BLUE))
        painter.drawRoundedRect(QRectF(0.5, 0.5, 4, rect.height()), 2, 2)
        big, small = self._fonts()
        top = round(8 * self.scale)
        painter.setFont(big)
        painter.setPen(QColor(BLUE))
        line = QFontMetrics(big).height()
        painter.drawText(QRect(4, top, self.width() - 4, line), int(Qt.AlignmentFlag.AlignHCenter), self.text())
        painter.setFont(small)
        painter.setPen(dim())
        painter.drawText(QRect(4, top + line, self.width() - 4, QFontMetrics(small).height()),
                         int(Qt.AlignmentFlag.AlignHCenter), self.caption)
        painter.end()


class InfoButton(HoverButton):
    """A round "i" in the wiki's blue that shows a text on a click. The text stays until a click anywhere, so it can
    be read at leisure."""

    MAX_WIDTH = 420

    def __init__(self, text: str, tooltip: str):
        super().__init__()
        self.text_ = text
        self.popup: QWidget | None = None
        self.setToolTip(tooltip)
        self.clicked.connect(self.show_text)
        self.set_scale(1.0)

    def sizeHint(self) -> QSize:  # noqa: N802 (Qt override)
        return QSize(INFO_PX, INFO_PX)

    def paintEvent(self, event) -> None:  # noqa: N802 (Qt override)
        painter = QPainter(self)
        painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.TextAntialiasing)
        painter.setPen(QPen(QColor(AQUA), 2) if self.underMouse() or self.hasFocus() else Qt.PenStyle.NoPen)
        painter.setBrush(QColor(AQUA if self.underMouse() else BLUE))
        painter.drawEllipse(QRectF(self.rect()).adjusted(1, 1, -1, -1))
        font = QFont("Georgia")
        font.setStyleHint(QFont.StyleHint.Serif)
        font.setItalic(True)
        font.setBold(True)
        font.setPixelSize(INFO_PX - 10)
        painter.setFont(font)
        painter.setPen(QColor(BAR))
        painter.drawText(self.rect(), int(Qt.AlignmentFlag.AlignCenter), "i")
        painter.end()

    def show_text(self) -> None:
        """The text below the button. A Qt popup closes by itself on a click outside it or Escape."""
        if self.popup is not None:
            self.popup.deleteLater()
        self.popup = QWidget(self.window(), Qt.WindowType.Popup | Qt.WindowType.FramelessWindowHint)
        self.popup.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        box = QVBoxLayout(self.popup)
        box.setContentsMargins(0, 0, 0, 0)
        label = QLabel(self.text_)
        label.setWordWrap(True)
        label.setStyleSheet(f"QLabel {{ background:{BAR}; color:{TEXT}; border:1px solid {BLUE}; "
                            "border-radius:6px; padding:8px 10px; font-size:14px; }")
        label.setFixedWidth(self.MAX_WIDTH)
        box.addWidget(label)
        self.popup.adjustSize()
        self.popup.move(self.mapToGlobal(QPoint(0, self.height() + 6)))
        self.popup.show()


def tab_style(scale: float) -> str:
    """The tabs as the portal's category strip: the open tab framed with its corners rounded, a tab lit under the
    pointer."""
    radius, edge = round(TAB_RADIUS * scale), TAB_EDGE.at(scale)
    return (f"QTabBar::tab {{ font-size:{TAB_FONT.at(scale)}px; font-weight:700;"
            f" padding:{round(TAB_PAD[0] * scale)}px {round(TAB_PAD[1] * scale)}px; margin-right:{TAB_GAP}px;"
            f" background:transparent; border:none; border-radius:{radius}px; color:{DIM}; }}"
            "QTabBar::tab:hover { background:rgba(153,255,255,24); }"
            f"QTabBar::tab:selected {{ color:{TEXT}; border:{edge}px solid {TEXT}; }}"
            f"QTabBar::tab:selected:hover {{ border-color:{AQUA}; }}")


RULE_STYLE = f"background:{TEXT}; border:none;"     # the line between the header and the tabs
