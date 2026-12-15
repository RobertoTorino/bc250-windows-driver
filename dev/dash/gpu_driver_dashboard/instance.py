# SPDX-License-Identifier: GPL-3.0-or-later
"""One running dashboard per user, reachable over a local socket, as the bc250-windows suite's core has it.

    if instance.already_running(APP_ID):
        return 0
    window = MainWindow()
    window.show()
    server = instance.serve(APP_ID, window)     # keep the reference while the app runs

A second launch does not open a second window: it asks the running one to show its window and exits. Two launches at
the same moment both find no running instance yet, so the first one also takes a lock file at once. A launch that
finds it taken waits for that instance's socket instead of opening a second window. The lock goes with its process:
Qt sees a dead holder's lock as stale."""

from __future__ import annotations

import os
import time

from PyQt6.QtCore import QDir, QLockFile, QObject, pyqtSignal
from PyQt6.QtNetwork import QLocalServer, QLocalSocket
from PyQt6.QtWidgets import QWidget

CONNECT_MS = 500
STARTUP_WAIT_S = 10                     # how long a launch waits for an instance that is still starting
SHOW = "show"
_locks: dict[str, QLockFile] = {}       # held for the life of the process


def server_name(app_id: str) -> str:
    return f"{app_id}-{os.environ.get('USERNAME', 'user')}"


def lock_path(name: str) -> str:
    return os.path.join(QDir.tempPath(), f"{name}.lock")


def forward(message: str, name: str) -> bool:
    """Deliver *message* to a running instance; False when none is listening."""
    socket = QLocalSocket()
    socket.connectToServer(name)
    if not socket.waitForConnected(CONNECT_MS):
        return False
    if socket.write((message + "\n").encode("utf-8")) == -1 or not socket.waitForBytesWritten(CONNECT_MS):
        socket.abort()
        return False
    socket.disconnectFromServer()
    if socket.state() != QLocalSocket.LocalSocketState.UnconnectedState:
        socket.waitForDisconnected(CONNECT_MS)
    return True


class InstanceServer(QObject):
    received = pyqtSignal(str)

    def __init__(self, parent: QObject | None, name: str):
        super().__init__(parent)
        self.name = name
        self._server = QLocalServer(self)
        self._sockets: set[QLocalSocket] = set()
        self._server.newConnection.connect(self._accept)

    def listen(self) -> bool:
        QLocalServer.removeServer(self.name)        # a socket left behind by a crashed instance
        return self._server.listen(self.name)

    def close(self) -> None:
        self._server.close()
        for socket in list(self._sockets):
            socket.disconnectFromServer()
            socket.deleteLater()
        self._sockets.clear()

    def _accept(self) -> None:
        while self._server.hasPendingConnections():
            socket = self._server.nextPendingConnection()
            self._sockets.add(socket)
            socket.readyRead.connect(lambda s=socket: self._read(s))
            socket.disconnected.connect(lambda s=socket: self._remove(s))
            if socket.bytesAvailable():
                self._read(socket)

    def _remove(self, socket: QLocalSocket) -> None:
        self._sockets.discard(socket)
        socket.deleteLater()

    def _read(self, socket: QLocalSocket) -> None:
        while socket.canReadLine():
            line = bytes(socket.readLine()).decode("utf-8", errors="replace").strip()
            if line:
                self.received.emit(line)


def raise_window(window: QWidget) -> None:
    if window.isMinimized():
        window.showNormal()
    window.show()
    window.raise_()
    window.activateWindow()


def already_running(app_id: str) -> bool:
    """True when the dashboard already runs, or is starting, for this user. It has been asked to show its window."""
    name = server_name(app_id)
    if forward(SHOW, name):
        return True
    lock = QLockFile(lock_path(name))
    lock.setStaleLockTime(0)            # never stale by age: only when its process is gone
    if lock.tryLock(0):
        _locks[name] = lock
        return False                    # the first launch: this one runs
    end = time.monotonic() + STARTUP_WAIT_S
    while time.monotonic() < end:       # another launch is still building its window: hand over once it listens
        if forward(SHOW, name):
            return True
        time.sleep(0.1)
    return True                         # it holds the lock but does not answer: still no second window


def serve(app_id: str, window: QWidget) -> InstanceServer:
    """Listen for later launches; each one brings *window* to the front."""
    server = InstanceServer(window, server_name(app_id))
    server.received.connect(lambda message: raise_window(window) if message == SHOW else None)
    server.listen()
    return server
