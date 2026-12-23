# SPDX-License-Identifier: GPL-3.0-or-later
"""The command line under the steps: type a command, it runs with bash in the checkout and its output streams below.

Each command is its own `bash -lc`, started in the folder the last `cd` left; only that folder carries over, not
variables. Nothing can be typed into a running command (its input is closed), so a command that asks something gets
no answer and stops: git is told not to prompt, opens no editor (commit with -m) and pages nothing. Stop (or
Ctrl+C) interrupts the command and everything it started. The commands a step shows are offered under Commands, one
per line, to put on the line, not to run straight away. The steps' pills run theirs here too (run_now), and what a
step wrote (its log) shows here under a line that names it (note()). With a *log_dir*, every command, its output and
how it ended are also written to commands-<date>.log there, so what a release step said can be read afterwards.
Ported from Nexus Release Tool."""

from __future__ import annotations

import os
import re
import shlex
import shutil
import datetime
import subprocess
import sys
import tempfile
from pathlib import Path

from PyQt6.QtCore import QProcess, QProcessEnvironment, QSettings, Qt
from PyQt6.QtGui import QTextCursor
from PyQt6.QtWidgets import QHBoxLayout, QLabel, QLineEdit, QMenu, QPushButton, QToolButton, QVBoxLayout, QWidget

from .widgets import Terminal

HISTORY_KEY = "command_line/history"
HISTORY_MAX = 200
OUTPUT_MAX_LINES = 5000
# What git would otherwise wait for: a password prompt, an editor, a pager. Their input is closed here.
NO_PROMPTS = {
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_EDITOR": "f() { echo 'No editor here: commit with -m \"message\".' >&2; exit 1; }; f",
    "GIT_PAGER": "cat",
    "PAGER": "cat",
    "TERM": "dumb",
}
_ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|\x1b[@-Z\\-_]")
# Scripts that must run in a terminal, as they ask something this line cannot answer: none, draft.ps1 asks nothing.
ASKS: tuple[str, ...] = ()
STOP_GRACE_MS = 3000                    # how long a stopped command gets to end when the window closes


def plain(text: str) -> str:
    """Output as plain text: color and cursor codes removed, a carriage return (a progress line) as a new line."""
    return _ANSI.sub("", text).replace("\r\n", "\n").replace("\r", "\n")


def without_comment(line: str) -> str:
    """*line* up to its shell comment: a # that starts a word, outside quotes."""
    quote = ""
    for i, char in enumerate(line):
        if quote:
            quote = "" if char == quote else quote
        elif char in "'\"":
            quote = char
        elif char == "#" and (i == 0 or line[i - 1].isspace()):
            return line[:i].rstrip()
    return line.rstrip()


def command_lines(text: str) -> list[str]:
    """The commands in a block a step shows: its lines without comments or blank lines."""
    lines = [without_comment(line).strip() for line in text.splitlines()]
    return [line for line in lines if line]


def find_bash(run=subprocess.run) -> str | None:
    """bash for the command line: Git Bash, found through git's own install (<Git>\\mingw64\\libexec\\git-core
    is git's exec path). The bash on PATH is often WSL's launcher (WindowsApps\\bash.exe), which runs a command
    in a Linux system of its own and not in this checkout."""
    try:
        exec_path = run(["git", "--exec-path"], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None
    if not exec_path:
        return None
    bash = Path(exec_path).parents[2] / "bin" / "bash.exe"
    return str(bash) if bash.is_file() else None


class WindowsJob:
    """A Windows job object around a process: what the process starts joins it, also a background job whose parent
    left (Git Bash starts one through a process that ends, so taskkill /T does not find it). end() ends them all;
    close() lets them go on."""

    PROCESS_SET_QUOTA, PROCESS_TERMINATE = 0x0100, 0x0001

    def __init__(self, pid: int):
        import ctypes
        from ctypes import wintypes
        self.kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        self.kernel32.CreateJobObjectW.restype = wintypes.HANDLE
        self.kernel32.OpenProcess.restype = wintypes.HANDLE
        self.kernel32.AssignProcessToJobObject.argtypes = (wintypes.HANDLE, wintypes.HANDLE)
        self.kernel32.TerminateJobObject.argtypes = (wintypes.HANDLE, wintypes.UINT)
        self.kernel32.CloseHandle.argtypes = (wintypes.HANDLE,)
        self.handle = self.kernel32.CreateJobObjectW(None, None)
        if not self.handle:
            raise OSError(ctypes.get_last_error(), "CreateJobObject failed")
        process = self.kernel32.OpenProcess(self.PROCESS_SET_QUOTA | self.PROCESS_TERMINATE, False, pid)
        try:
            if not process or not self.kernel32.AssignProcessToJobObject(self.handle, process):
                self.close()
                raise OSError(ctypes.get_last_error(), "AssignProcessToJobObject failed")
        finally:
            if process:
                self.kernel32.CloseHandle(process)

    def end(self) -> None:
        if self.handle:
            self.kernel32.TerminateJobObject(self.handle, 1)

    def close(self) -> None:
        if self.handle:
            self.kernel32.CloseHandle(self.handle)
            self.handle = None


def python_shim(folder: Path, python: str = sys.executable) -> Path:
    """A python3 in *folder* that runs *python*, the tool's own: the python3 on PATH is often the Microsoft Store's
    alias, which runs nothing. *folder* goes first on the command line's PATH. Returns the folder."""
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "python3").write_text(f"#!/bin/sh\nexec {shlex.quote(Path(python).as_posix())} \"$@\"\n",
                                    encoding="utf-8", newline="\n")
    return folder


def needs_terminal(command: str) -> str:
    """The name of the script *command* starts with when it is one that must run in a terminal (ASKS); "" otherwise."""
    first = command.strip().split(maxsplit=1)[0] if command.strip() else ""
    name = first.replace("\\", "/").rsplit("/", 1)[-1]
    return name if name in ASKS else ""


class CommandLine(QWidget):
    """The output, and below it the line to type in with Commands, Run/Stop and Clear."""

    def __init__(self, root: Path, settings: QSettings | None = None, bash: str | None = None, finished=None,
                 log_dir: Path | None = None, terminal=None):
        """*settings* keeps the history between sessions (None: this session only); *finished* is called after each
        command, so the window can read the checkout again; *log_dir* keeps each command's output in a file of the
        day (None: none); *terminal* runs a command line in a terminal window (launch_in_terminal), for the commands
        that must ask (needs_terminal(); None: they run here like any other)."""
        super().__init__()
        self.root = root
        self.terminal = terminal
        self.cwd = root
        self.settings = settings
        self.bash = bash if bash is not None else find_bash()
        self.finished_callback = finished
        self.output_callback = None             # called with each piece of the running command's output
        self.output_of_run = ""                 # the running command's output so far, or the last one's
        self.last_command = ""                  # the command that ran last, with its exit code in last_code
        self.history: list[str] = []
        if settings is not None:
            stored = settings.value(HISTORY_KEY, [])
            self.history = [stored] if isinstance(stored, str) else list(stored or [])
        self.history_pos = len(self.history)
        self.draft = ""
        self.offered: list[str] = []
        self.cwd_file = Path(tempfile.gettempdir()) / f"gpu-driver-release-tool-cwd-{os.getpid()}"
        self.running = ""
        self.job: WindowsJob | None = None      # the running command's job (WindowsJob)
        self.pid = 0
        self.stopping = False
        self.last_code: int | None = None       # how the last command ended: its exit code, None when stopped
        self.log_dir = log_dir

        self.output = Terminal()
        self.output.setMaximumBlockCount(OUTPUT_MAX_LINES)
        self.prompt = QLabel()
        self.prompt.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self.line = QLineEdit()
        self.line.setFont(self.output.font())
        self.line.setPlaceholderText("Type a command to run with bash in the checkout (Enter). "
                                     "↑ ↓ for earlier ones")
        self.line.returnPressed.connect(self.submit)
        self.line.installEventFilter(self)
        self.commands_button = QToolButton()
        self.commands_button.setText("Commands")
        self.commands_button.setPopupMode(QToolButton.ToolButtonPopupMode.InstantPopup)
        self.commands_button.setMenu(QMenu(self.commands_button))
        self.commands_button.menu().aboutToShow.connect(self._fill_menu)
        self.run_button = QPushButton("Run")
        self.run_button.clicked.connect(self.run_or_stop)
        self.clear_button = QPushButton("Clear")
        self.clear_button.setToolTip("Empty the output")
        self.clear_button.clicked.connect(self.output.clear)

        row = QHBoxLayout()
        row.addWidget(self.prompt)
        row.addWidget(self.line, 1)
        row.addWidget(self.commands_button)
        row.addWidget(self.run_button)
        row.addWidget(self.clear_button)
        lay = QVBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.addWidget(self.output, 1)
        lay.addLayout(row)

        self.process = QProcess(self)
        self.process.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        self.process.readyReadStandardOutput.connect(self._read)
        self.process.finished.connect(self._done)
        self.process.errorOccurred.connect(self._error)
        self.offer("")
        self._show_state()
        if not self.bash:
            self.line.setEnabled(False)
            self.run_button.setEnabled(False)
            self.output.setPlainText("No bash found: the command line needs it.")

    # --- what the steps offer ----------------------------------------------------------------------------------

    def offer(self, text: str) -> None:
        """The commands a step just showed: the Commands menu lists them, one per line."""
        self.offered = command_lines(text)
        self.commands_button.setEnabled(bool(self.offered))
        self.commands_button.setToolTip(
            "The commands the last step showed. Pick one to put it on the line" if self.offered else
            "A step that shows commands to run next puts them in this menu")

    def _fill_menu(self) -> None:
        menu = self.commands_button.menu()
        menu.clear()
        for command in self.offered:
            menu.addAction(command, lambda c=command: self.put(c))

    def put(self, command: str) -> None:
        self.line.setText(command)
        self.line.setFocus()

    def note(self, title: str, text: str) -> None:
        """What a step wrote (its log), under a line that names the step, in the output and the day's log: the
        steps' logs and the commands' output read as one."""
        if not text.strip():
            return
        block = f"── {title}\n{text.rstrip()}\n"
        done = self.output.toPlainText()
        self._append(("" if not done or done.endswith("\n") else "\n") + block)
        self._log(f"\n=== {datetime.datetime.now():%Y-%m-%d %H:%M:%S} {title}\n{text.rstrip()}\n")

    # --- running -----------------------------------------------------------------------------------------------

    def is_running(self) -> bool:
        return self.process.state() != QProcess.ProcessState.NotRunning

    def run_or_stop(self) -> None:
        if self.is_running():
            self.stop()
        else:
            self.submit()

    def submit(self) -> None:
        command = self.line.text().strip()
        if not command or self.is_running() or not self.bash:
            return
        self._remember(command)
        self.line.clear()
        if command == "clear":
            self.output.clear()
            return
        if self._in_terminal(command):
            return
        self.run(command)

    def run_now(self, command: str) -> bool:
        """Run *command* as if typed (the git buttons); False while another runs or without bash."""
        if self.is_running() or not self.bash:
            return False
        self._remember(command)
        if self._in_terminal(command):
            return True
        self.run(command)
        return True

    def _in_terminal(self, command: str) -> bool:
        """A command that must ask (needs_terminal) goes to a terminal window instead, and the output says why;
        True when it did. Without a terminal to hand it to, it runs here."""
        script = needs_terminal(command)
        if not script or self.terminal is None:
            return False
        why = (f"{self._prompt_text()} {command}\n→ Runs in a terminal: {script} asks something, which the Commands "
               "line cannot answer.\n")
        folder = "'" + str(self.cwd).replace("'", "''") + "'"
        first, _, rest = command.strip().partition(" ")
        line = f"Set-Location -LiteralPath {folder}; & '{first}' {rest}".rstrip()   # a PowerShell line
        try:                                    # from this line's folder: the terminal opens in the home folder
            self.terminal(line)
        except RuntimeError as exc:
            why += f"{exc}\n"
        self._append(why)
        self._log(f"\n=== {datetime.datetime.now():%Y-%m-%d %H:%M:%S} in {self.cwd}\n{why}")
        return True

    def log_file(self) -> Path | None:
        """Today's log of the commands, commands-<YYYY-MM-DD>.log; None without a log_dir."""
        if self.log_dir is None:
            return None
        return self.log_dir / f"commands-{datetime.date.today():%Y-%m-%d}.log"

    def clear_logs(self) -> None:
        """Deletes the logs of the runs before: Commit starts a new run (release_page.commit()). Only this tool's own
        files, commands-<date>.log; one that is open elsewhere stays."""
        if self.log_dir is None:
            return
        for path in self.log_dir.glob("commands-*.log"):
            try:
                path.unlink()
            except OSError:
                pass

    def _log(self, text: str) -> None:
        path = self.log_file()
        if path is None:
            return
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("a", encoding="utf-8", newline="\n") as log:
                log.write(text)
        except OSError:
            pass                                # the command runs on; only its copy in the log is missing

    def run(self, command: str) -> None:
        self._log(f"\n=== {datetime.datetime.now():%Y-%m-%d %H:%M:%S} in {self.cwd}\n$ {command}\n")
        self._append(f"{self._prompt_text()} {command}\n")
        self.running = command
        self.output_of_run = ""
        # The folder the command left, for the next one, as Git Bash's pwd -W gives it (C:/...): Windows takes
        # that as a working folder, where $PWD is /c/...
        script = 'cd -- "$1" || exit; eval "$2"; rc=$?; printf %s "$(pwd -W)" > "$3"; exit $rc'
        args = ["-lc", script, "bash", str(self.cwd), command, str(self.cwd_file)]
        self.process.setProcessEnvironment(self._environment())
        self.process.setWorkingDirectory(str(self.cwd))
        self.stopping = False
        self.process.start(self.bash, args)
        self.pid = self.process.processId()
        if self.pid:                            # its job: Stop reaches everything it started
            try:
                self.job = WindowsJob(self.pid)
            except OSError:
                self.job = None                 # Stop then ends the tree taskkill finds
        self.process.closeWriteChannel()
        self._show_state()

    def stop(self) -> None:
        """End the command and everything it started, also what runs in the background."""
        if not self.is_running():
            return
        self.stopping = True
        self._end()

    def _end(self) -> None:
        """Ends the command's job, else the tree taskkill finds."""
        if self.job is not None:
            self.job.end()
        elif self.pid:
            subprocess.run(["taskkill", "/T", "/F", "/PID", str(self.pid)], capture_output=True, check=False)

    def _interrupt(self) -> None:
        """Ctrl+C in the line: stop a running command, else drop what was typed, as a shell does."""
        if self.is_running():
            self.stop()
        else:
            self.line.clear()

    def _environment(self) -> QProcessEnvironment:
        env = QProcessEnvironment.systemEnvironment()
        env.remove("PSModulePath")          # PowerShell makes its own; PowerShell 7's would break Windows PowerShell
        for key, value in NO_PROMPTS.items():
            env.insert(key, value)
        # python3 is the tool's own Python, not the Store's alias
        shim = python_shim(self.cwd_file.with_name(self.cwd_file.name + "-bin"))
        env.insert("PATH", str(shim) + os.pathsep + env.value("PATH", ""))
        env.insert("PYTHON", sys.executable)
        return env

    def _read(self) -> None:
        data = plain(bytes(self.process.readAllStandardOutput()).decode("utf-8", errors="replace"))
        self._append(data)
        self._log(data)
        self.output_of_run += data
        if data and self.output_callback:
            self.output_callback(data)

    def _done(self, code: int, status: QProcess.ExitStatus) -> None:
        self._read()
        # Stop ends the command's job, which leaves exit code 1, not 130: stopped all the same
        stopped = self.stopping
        if self.stopping:
            self._end()                             # what it left running in the background
            self.stopping = False
        if self.job is not None:                    # what it left running when it ended by itself goes on
            self.job.close()
            self.job = None
        try:
            folder = Path(self.cwd_file.read_text(encoding="utf-8"))
            if folder.is_dir():
                self.cwd = folder
        except OSError:
            pass
        self.last_code = None if status == QProcess.ExitStatus.CrashExit or stopped else code
        self._log(f"\n=== {'stopped' if self.last_code is None or code == 130 else f'exit code {code}'}"
                  f" at {datetime.datetime.now():%H:%M:%S}\n")
        if status == QProcess.ExitStatus.CrashExit or code == 130 or stopped:
            self._end_line("stopped")
        elif code != 0:
            self._end_line(f"exit code {code}")
        self.last_command, self.running = self.running, ""
        self._show_state()
        if self.finished_callback:
            self.finished_callback()

    def _error(self, error: QProcess.ProcessError) -> None:
        if error == QProcess.ProcessError.FailedToStart:
            self._end_line(f"could not start bash ({self.process.errorString()})")
            self.running = ""
            self._show_state()

    # --- output, prompt, history -------------------------------------------------------------------------------

    def _append(self, text: str) -> None:
        bar = self.output.verticalScrollBar()
        at_end = bar.value() >= bar.maximum() - 2
        cursor = self.output.textCursor()
        cursor.movePosition(QTextCursor.MoveOperation.End)
        cursor.insertText(text)
        if at_end:
            bar.setValue(bar.maximum())

    def _end_line(self, note: str) -> None:
        text = self.output.toPlainText()
        self._append(("" if not text or text.endswith("\n") else "\n") + f"[{note}]\n")

    def _prompt_text(self) -> str:
        try:
            where = self.cwd.relative_to(self.root).as_posix()
            where = "" if where == "." else where
        except ValueError:
            where = str(self.cwd)
        return f"{self.root.name}{'/' + where if where else ''} $"

    def _show_state(self) -> None:
        self.prompt.setText(self._prompt_text())
        self.prompt.setToolTip(f"Commands run in {self.cwd}")
        running = self.is_running()
        self.run_button.setText("Stop" if running else "Run")
        self.run_button.setToolTip(f"Interrupt {self.running} (Ctrl+C)" if running else "Run the command (Enter)")

    def _remember(self, command: str) -> None:
        if command in self.history:
            self.history.remove(command)
        self.history = (self.history + [command])[-HISTORY_MAX:]
        self.history_pos = len(self.history)
        self.draft = ""
        if self.settings is not None:
            self.settings.setValue(HISTORY_KEY, self.history)

    def eventFilter(self, obj, event) -> bool:
        if obj is self.line and event.type() == event.Type.KeyPress:
            if event.key() in (Qt.Key.Key_Up, Qt.Key.Key_Down):
                self._browse(-1 if event.key() == Qt.Key.Key_Up else 1)
                return True
            if event.key() == Qt.Key.Key_C and event.modifiers() == Qt.KeyboardModifier.ControlModifier \
                    and not self.line.hasSelectedText():        # with a selection, Ctrl+C copies it
                self._interrupt()
                return True
        return super().eventFilter(obj, event)

    def _browse(self, step: int) -> None:
        if not self.history:
            return
        if self.history_pos == len(self.history):
            self.draft = self.line.text()
        self.history_pos = max(0, min(len(self.history), self.history_pos + step))
        self.line.setText(self.draft if self.history_pos == len(self.history) else self.history[self.history_pos])

    def shutdown(self) -> None:
        """The window closes: stop a running command and remove the folder note."""
        if self.is_running():
            self.stop()
            if not self.process.waitForFinished(STOP_GRACE_MS):
                self.process.kill()
                self.process.waitForFinished(1000)
        try:
            self.cwd_file.unlink()
        except OSError:
            pass
        shutil.rmtree(self.cwd_file.with_name(self.cwd_file.name + "-bin"), ignore_errors=True)   # python_shim's
