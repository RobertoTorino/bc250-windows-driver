# SPDX-License-Identifier: GPL-3.0-or-later
"""The window on a small checkout, without GitHub: which pill is lit, and what Start release does."""

from __future__ import annotations

import pytest
from conftest import git
from PyQt6.QtWidgets import QMessageBox

from gpu_driver_release_tool import flow, main_window, plan


@pytest.fixture
def window(qapp, checkout):
    win = main_window.ReleaseWindow(checkout, runs_source=None, status_source=None, claude_source=None,
                                    jobs_source=None, release_source=None)
    win.commands.bash = win.commands.bash or "bash"       # the pills rest without bash
    yield win
    win.close()


def yes(monkeypatch, win):
    monkeypatch.setattr(win, "confirm_git", lambda title, what, command: True)


def lit(win) -> list[str]:
    return [pill.text() for pill in win.release_page.pills if pill.isEnabled()]


def test_the_tabs_and_the_header(window):
    assert [window.tabs.tabText(i) for i in range(window.tabs.count())] == ["Driver release", "Contents", "Commands"]
    assert window.windowTitle() == "GPU Driver Release Tool"
    assert not window.build.isVisible() and not window.claude.isVisible()


def test_a_change_lights_commit(window, checkout):
    (checkout / "new.txt").write_text("x", encoding="utf-8")
    window.reload()
    assert lit(window) == ["2. Commit"]
    assert window.release_page.commit_button.caption.text() == "1 file changed"


def test_a_commit_lights_push(window, checkout):
    git(checkout, "commit", "-q", "--allow-empty", "-m", "see changelog")
    window.reload()
    assert lit(window) == ["3. Push"]


def test_the_contents_show_the_release(window):
    text = window.release_page.contents_text.toPlainText()
    assert "v0.7.216.117-bc250.1, new" in text and "Added. The first thing." in text


def test_commit_writes_the_next_build_when_the_tag_is_taken(window, checkout, monkeypatch):
    git(checkout, "tag", "v0.7.216.117-bc250.1")
    (checkout / "new.txt").write_text("x", encoding="utf-8")
    window.reload()
    assert window.release_page.commit_button.caption.text() == "Next build 0.7.216.117-bc250.2"
    ran = []
    yes(monkeypatch, window)
    monkeypatch.setattr(window, "run_git", ran.append)
    window.release_page.commit()
    assert plan.build_value(checkout, "Build") == "2"
    assert ran == [plan.commit_command()] and window.release_page.chain


def test_only_a_confirmed_commit_deletes_the_logs(window, checkout, monkeypatch, tmp_path):
    logs = tmp_path / "commands"
    logs.mkdir()
    old = logs / "commands-2026-12-14.log"
    old.write_text("the run before", encoding="utf-8")
    window.commands.log_dir = logs
    monkeypatch.setattr(window, "run_git", lambda command: None)
    (checkout / "new.txt").write_text("x", encoding="utf-8")
    monkeypatch.setattr(window, "confirm_git", lambda title, what, command: False)
    window.release_page.commit()
    window.release_page.pull()
    assert old.exists()
    yes(monkeypatch, window)
    window.release_page.commit()
    assert not old.exists()


def test_push_follows_a_commit_by_itself(window, qapp, checkout, monkeypatch):
    ran = []
    monkeypatch.setattr(window, "run_git", ran.append)
    git(checkout, "commit", "-q", "--allow-empty", "-m", "see changelog")
    window.release_page.chain = True
    window.commands.last_command, window.commands.last_code = plan.commit_command(), 0
    window.release_page.command_ended()
    qapp.processEvents()                # the push waits in Qt's queue: it runs here, not in a later test
    assert ran == [plan.push_command()]


def test_a_draft_stops_at_the_test(window, checkout):
    head = git(checkout, "rev-parse", "HEAD").strip()
    window.release_page.github = plan.GitHubRelease(True, head, "https://github.com/o/r/releases/tag/untagged-1")
    window.release_page.show_state()
    assert window.release_page.states["test"] == "now"


def test_with_ci_known_a_draft_lights_publish_and_not_ok(window, checkout, monkeypatch):
    head = git(checkout, "rev-parse", "HEAD").strip()
    page = window.release_page
    page.github = plan.GitHubRelease(True, head, "https://github.com/o/r/releases/tag/untagged-1")
    monkeypatch.setattr(page, "read_facts", lambda: flow.Facts(ci="passed", something=True, draft=True))
    page.show_state()
    assert lit(window) == ["7. Test", "8. Publish", "9. Not OK", "10. Open release"]
    assert page.test_box.isEnabled()
    page.reject()
    monkeypatch.setattr(page, "read_facts", lambda: flow.Facts(ci="passed", something=True, draft=True,
                                                               rejected=bool(page.rejected())))
    page.show_state()
    assert page.states["test"] == "failed" and lit(window) == ["7. Test", "10. Open release"]


def test_start_makes_the_draft_after_its_question(window, monkeypatch):
    ran = []
    yes(monkeypatch, window)
    monkeypatch.setattr(window, "run_git", ran.append)
    window.release_page.start()
    assert ran == [plan.draft_command()]


def test_githubs_runs_are_read_and_start_release_follows_ci(window, qapp, checkout, monkeypatch):
    """GitHub's answer goes through the build pill as in a release: CI runs, CI passes, and Start release follows."""
    ran = []
    monkeypatch.setattr(window, "run_git", ran.append)
    monkeypatch.setattr(window.build, "source", lambda *_args: None)
    monkeypatch.setattr(window.build, "check", lambda: None)
    head = git(checkout, "rev-parse", "HEAD").strip()

    def answer(status, conclusion):
        window.build.checked(([plan.BuildRun("CI", "main", status, conclusion, "https://github.com/o/r/actions/runs/1",
                                             head, "see changelog", file="ci.yml")], "etag"))
        qapp.processEvents()

    answer("in_progress", "")
    assert window.release_page.states["ci"] == "now" and ran == []
    assert window.build.timer.isActive()                # it looks at GitHub again
    answer("completed", "success")
    assert ran == [plan.draft_command()]
    assert window.build.timer.isActive()


def test_open_release_waits_for_a_release(window):
    assert not window.release_page.open_button.isEnabled()
    assert window.release_page.open_button.caption.text() == "No release yet"
