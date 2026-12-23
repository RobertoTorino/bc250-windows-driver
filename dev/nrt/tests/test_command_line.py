# SPDX-License-Identifier: GPL-3.0-or-later
"""The command line's helpers: plain output, the commands a step offers and the python3 it puts first."""

from __future__ import annotations

import sys

from gpu_driver_release_tool import command_line


def test_output_is_plain_text():
    assert command_line.plain("\x1b[32mok\x1b[0m\r\n50%\r100%") == "ok\n50%\n100%"


def test_offered_commands_lose_comments_and_blank_lines():
    text = "# what to do\ngit push   # send it\n\ngh release view 'v1 # not a comment'\n"
    assert command_line.command_lines(text) == ["git push", "gh release view 'v1 # not a comment'"]


def test_no_command_needs_a_terminal():
    assert command_line.needs_terminal("pwsh -NoProfile -File dev/nrt/draft.ps1 draft") == ""


def test_python3_runs_the_tools_own_python(tmp_path):
    folder = command_line.python_shim(tmp_path / "bin", sys.executable)
    shim = (folder / "python3").read_bytes().decode()
    assert shim.startswith("#!/bin/sh\nexec ") and "\r" not in shim


def test_clear_logs_deletes_the_tools_own_logs_only(qapp, tmp_path):
    logs = tmp_path / "commands"
    logs.mkdir()
    for name in ("commands-2026-12-14.log", "commands-2026-12-15.log", "notes.txt"):
        (logs / name).write_text("x", encoding="utf-8")
    line = command_line.CommandLine(tmp_path, bash="", log_dir=logs)
    line.clear_logs()
    assert [p.name for p in logs.iterdir()] == ["notes.txt"]
    line.shutdown()
    without = command_line.CommandLine(tmp_path, bash="", log_dir=tmp_path / "none")
    without.clear_logs()                        # no folder yet: nothing to delete
    without.shutdown()


def test_the_line_runs_nothing_without_bash(qapp, tmp_path):
    line = command_line.CommandLine(tmp_path, bash="")
    assert not line.run_now("git status")
    line.note("Driver release", "written")
    assert "── Driver release\nwritten" in line.output.toPlainText()
    line.shutdown()
