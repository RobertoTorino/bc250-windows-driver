# SPDX-License-Identifier: GPL-3.0-or-later
"""The release tab: a release of the driver as numbered pills in their order, as Nexus Release Tool shows its steps.
1 Git pull, 2 Commit, 3 Push, 4 CI passes, 5 Run CI again, 6 Start release, 7 Test, 8 Publish, 9 Not OK and 10 Open
release. CI passes and Test are boxes: nothing to press. After Commit the tool goes on by itself: Push follows, and
Start release follows when CI passes. It stops at the test. The edge of a pill says where its step stands, only the
step to do now has its pill lit, and the line about a step is its pill's tooltip. The logic is flow.py's; the window
(main_window.py) holds the command line the commands run in and the GitHub runs the header reads. The Contents tab
says what the release is: its version and tag, the pin, and the CHANGELOG entries since the last release."""

from __future__ import annotations

from collections.abc import Callable
from typing import TYPE_CHECKING

from PyQt6.QtCore import QTimer, QUrl
from PyQt6.QtGui import QDesktopServices
from PyQt6.QtWidgets import (QGridLayout, QHBoxLayout, QLabel, QMessageBox, QSizePolicy, QVBoxLayout, QWidget)

from . import flow
from . import plan as rp
from .theme import DIM, GREEN, GREY, ORANGE, RED, TEAL
from .widgets import ActionPill, InfoButton, MetricBox, Terminal, UpdateChecker, same_width

if TYPE_CHECKING:
    from .main_window import ReleaseWindow

# The edge of a step's pills, by where the step stands
EDGES = {"done": GREEN, "now": ORANGE, "failed": RED, "later": GREY, "running": TEAL}
# The line of the step to do while a command runs: what runs, and that its output is on the Commands tab
RUNNING = {
    "pull": "git pull runs. Its output is on the Commands tab.",
    "commit": "Committing: the repository's rules are checked first. The output is on the Commands tab.",
    "ci": "Run CI again asks GitHub to start the failed jobs again. The output is on the Commands tab.",
    "push": ("Pushing. The checks CI runs run here first, which takes a few minutes. Then git push runs. The output "
             "is on the Commands tab."),
    "start": ("draft.ps1 builds, writes the notes and makes the release a draft on GitHub. The output is on the "
              "Commands tab."),
    "publish": "gh release edit publishes the draft. The output is on the Commands tab.",
}
RUNNING_ELSE = "A command runs. Its output is on the Commands tab. The steps go on when it ends."
PILLS_A_ROW = 5
WAITS = ("ci_box", "test_box")      # the steps with nothing to press: a box, lit while it is the step
REJECTED_KEY = "release/rejected"     # "<tag>|<commit>" of each draft the test turned down, the newest 20
# The pills in their order: the attribute, the step whose line its tooltip gives, its name, its caption and what it
# does. CI passes and Test are boxes, not pills (WAITS).
PILLS = (
    ("pull_button", "pull", "Git pull", "Get up to date", "Bring in what GitHub has that this checkout lacks"),
    ("commit_button", "commit", "Commit", "Your changes",
     f"Check the repository's rules, then stage every change and new file and commit them. The commit's message is "
     f"\"{rp.DEFAULT_MESSAGE}\""),
    ("push_button", "push", "Push", "Your commits",
     "Push your commits to GitHub. What GitHub has that this checkout lacks comes in under them first. Then the checks "
     "CI runs run here"),
    ("ci_box", "ci", "CI passes", "Nothing to press",
     "Nothing to press. This step waits until GitHub's CI passed on the commit you pushed"),
    ("rerun_ci_button", "ci", "Run CI again", "CI on GitHub",
     "Start CI's failed jobs on this commit again. This is for a failure of GitHub's own. When the code is wrong, fix "
     "it and commit"),
    ("start_button", "start", "Start release", "After CI passes",
     "Build, write the notes and make the release a draft on GitHub (draft.ps1 draft). It starts by itself when CI "
     "passes while this window is open"),
    ("test_box", "test", "Test", "Nothing to press",
     "Nothing to press here. Test the draft's build on the BC-250 with install.ps1. Then Publish, or Not OK"),
    ("publish_button", "publish", "Publish", "The test passed",
     "The test passed. Publish the draft. GitHub makes its tag, and it becomes the Latest release"),
    ("reject_button", "publish", "Not OK", "The test failed",
     "The test failed. The draft stays a draft. Fix it, then Commit: the next Start release replaces the draft"),
    ("open_button", "", "Open release", "The last release", "Open the draft, or the last release, on GitHub"),
)


class StepBox(MetricBox):
    """A step with nothing to press, among the steps' pills: a pill's look, without its click."""

    def __init__(self, text: str, caption: str, tooltip: str = ""):
        super().__init__(caption)
        self.set_value(text, tooltip)

    def text(self) -> str:
        return self.value.text()


class StepLog(Terminal):
    """A step's log, relayed to the Commands tab as it is written: *relay* is the window's, which shows the text in
    Commands and opens that tab."""

    def __init__(self, page: QWidget, name: str, relay: Callable[[QWidget, str, str], None]):
        super().__init__()
        self.page, self.name, self.relay = page, name, relay

    def set_text(self, text: str) -> None:
        super().set_text(text)
        self.relay(self.page, self.name, text)


class ReleasePage(QWidget):
    """The release's steps, each with its pill."""

    def __init__(self, window: "ReleaseWindow"):
        super().__init__()
        self.release_window = window
        self.push_failed: tuple[str, str] = ("", "")       # HEAD and why, when its last Push ended badly
        self.release = rp.load_release(window.root)
        self.facts = flow.Facts()
        for place, (attribute, _step, name, caption, tip) in enumerate(PILLS, 1):
            kind = StepBox if attribute in WAITS else ActionPill
            setattr(self, attribute, kind(f"{place}. {name}", caption, tip))
        self.pull_button.clicked.connect(self.pull)
        self.commit_button.clicked.connect(self.commit)
        self.push_button.clicked.connect(self.release_window.push)
        self.rerun_ci_button.clicked.connect(self.rerun_ci)
        self.start_button.clicked.connect(self.start)
        self.publish_button.clicked.connect(self.publish)
        self.reject_button.clicked.connect(self.reject)
        self.open_button.clicked.connect(self.open_release)
        self.rejected_here: list[str] = []      # Not OK without settings: for this session
        self.chain = False                      # Commit was pressed: Push follows it by itself
        self.head = ""                          # HEAD when the steps were read last
        self.ci_waited = ""                     # the HEAD that CI passes was the step to do on: Start follows by itself
        self.github: rp.GitHubRelease | None = None     # the release of the version's tag on GitHub, a draft too
        self.release_checker = UpdateChecker(self)
        self.release_checker.finished.connect(self.release_checked)
        self.output = StepLog(self, "Driver release", window.step_wrote)
        self.pills: list[MetricBox] = [getattr(self, attribute) for attribute, *_rest in PILLS]
        self.states: dict[str, str] = {}
        self.lines: dict[str, str] = {}
        self.edges: dict[MetricBox, str] = {}
        same_width(self.pills)
        steps = QGridLayout()
        for place, pill in enumerate(self.pills):
            pill.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
            steps.addWidget(pill, place // PILLS_A_ROW, place % PILLS_A_ROW)
        for column in range(PILLS_A_ROW):
            steps.setColumnStretch(column, 1)
        self.why_not = QLabel()                 # why Start cannot go yet, or that there is nothing to release
        self.why_not.setWordWrap(True)
        self.why_not.setStyleSheet(f"color:{ORANGE}; font-weight:600;")
        # The steps' explanation, behind the round "i" the window puts at the right end of its header
        self.info = InfoButton(
            "The release's steps in their order, as numbered pills. The current step's pill is lit.<br>"
            "<b>1.</b> Git pull gets this checkout up to date.<br>"
            "<b>2.</b> Commit checks the rules and commits your changes. From here the tool goes on by itself, up to "
            "the test. When the version's tag exists, it writes the next build first.<br>"
            "<b>3.</b> Push runs the checks CI runs here, then sends your commits to GitHub.<br>"
            "<b>4.</b> CI passes has nothing to press. It waits until GitHub's CI passed.<br>"
            "<b>5.</b> Run CI again is for a CI failure of GitHub's own.<br>"
            "<b>6.</b> Start release builds and makes the release a draft on GitHub. It starts by itself when CI "
            "passes.<br>"
            "<b>7.</b> Test has nothing to press. Test the draft's build on the BC-250 with install.ps1.<br>"
            "<b>8.</b> Publish publishes the draft after a good test. GitHub makes its tag.<br>"
            "<b>9.</b> Not OK leaves it a draft. The fix goes through Commit again.<br>"
            "<b>10.</b> Open release opens the draft, or the last release, on GitHub.<br>"
            "The edge of a pill says where its step stands. Orange is the step to do now. Green is done. Red failed. "
            "Teal runs. Hover over a pill to read what it does. The box under the pills shows GitHub's runs on the "
            "newest push.",
            "What the release tab does")
        lay = QVBoxLayout(self)
        lay.addWidget(self.why_not)
        lay.addLayout(steps)
        lay.addWidget(window.ticker, 1)
        lay.addStretch(0)
        # What the release is: a tab of its own
        self.contents = QWidget()
        self.contents_text = Terminal()
        contents = QVBoxLayout(self.contents)
        row = QHBoxLayout()
        hint = QLabel("What the next release is: its version from build.ps1, and what changed since the last one.")
        hint.setStyleSheet(f"color:{DIM};")
        row.addWidget(hint, 1)
        row.addWidget(InfoButton(
            "The driver's version is upstream's four numbers with our label and the build number, such as "
            "0.7.216.117-bc250.1. build.ps1 names both: <b>$UpstreamVersion</b> and <b>$Build</b>. The tag is v and "
            "the version. A new release of the same pin needs a higher $Build. Commit writes it, with its CHANGELOG "
            "entry, when the tag exists already. The entries listed are the CHANGELOG's since the last release tag. "
            "draft.ps1 puts the SHA-256 of the unsigned bc250kmd.sys in the notes.",
            "What this tab does"))
        contents.addLayout(row)
        contents.addWidget(self.contents_text, 1)

    # --- what the release is ----------------------------------------------------------------------------------------

    def fill(self) -> None:
        """The release as the checkout is now, on the Contents tab."""
        release = self.release = rp.load_release(self.release_window.root)
        text = rp.describe(release)
        if release.entries:
            text += ["", "The CHANGELOG since the last release:", "", *("\n".join(f"  {line}" if line else ""
                                                                                  for line in entry.splitlines())
                                                                        + "\n" for entry in release.entries)]
        self.contents_text.set_text("\n".join(text).rstrip() + "\n")

    # --- the steps ------------------------------------------------------------------------------------------------

    def read_facts(self) -> flow.Facts:
        """What the steps stand on, from git and the runs the header fetched (it costs no request)."""
        window = self.release_window
        root, base = window.root, window.base()
        runs = window.build.runs
        head = self.head = (rp.git(root, "rev-parse", "HEAD") or "").strip()
        unstaged, staged, ahead = rp.git_state(root, base)
        github = self.github
        draft = github is not None and github.draft and bool(head) and github.target in (head, head[:7])
        return flow.Facts(
            behind=rp.behind(root, base) or int(flow.pushed_elsewhere(root, runs) is not None),
            dirty=unstaged or staged, ahead=ahead,
            ci=flow.ci_state(runs, head) if window.build.source is not None else "unknown",
            something=self.release.something and bool(self.release.version),
            taken=self.release.taken or (github is not None and not github.draft),
            draft=draft, rejected=draft and f"{self.release.tag}|{github.target}" in self.rejected(),
            push_failed=self.push_failed[1] if ahead and self.push_failed[0] == head else "")

    def pushing(self) -> bool:
        return self.release_window.commands.running == rp.push_command()

    def command_output(self, _data: str) -> None:
        """A piece of the running command's output: while Push runs, its step and the ticker say how far the checks
        here are."""
        if not self.pushing():
            return
        progress = flow.local_checks(self.release_window.commands.output_of_run)
        if progress.started:
            self.release_window.ticker.show_local(progress.line(), failed=bool(progress.stopped))
            self.show_state()

    def command_ended(self) -> None:
        """A command ended: when it was Push, how (push_failure), kept for this HEAD until it is pushed or changes;
        the ticker goes back to GitHub's runs."""
        commands = self.release_window.commands
        if commands.last_command == rp.commit_command():
            if self.chain and commands.last_code == 0:          # Push follows the commit, asked at Commit
                QTimer.singleShot(0, self.auto_push)
            else:
                self.chain = False
            return
        if commands.last_command == rp.draft_command() or commands.last_command.startswith("gh release edit "):
            self.check_release()                # the draft made, or published: GitHub's release again
            return
        if commands.last_command != rp.push_command():
            return
        self.chain = False
        head = (rp.git(self.release_window.root, "rev-parse", "HEAD") or "").strip()
        why = flow.push_failure(commands.output_of_run, commands.last_code)
        self.push_failed = (head, why) if why else ("", "")
        self.release_window.ticker.show_local("")

    def auto_push(self) -> None:
        window = self.release_window
        if not window.commands.is_running() and flow.current_step(self.read_facts()) == "push":
            window.run_git(rp.push_command())
        else:
            self.chain = False

    # --- the release on GitHub ----------------------------------------------------------------------------------

    def check_release(self) -> None:
        """Reads the release of the version's tag on GitHub off the GUI thread: whether a draft waits."""
        source, tag = self.release_window.release_source, self.release.tag
        if source is None or not tag or self.release_checker.running:
            return

        def read() -> object:
            try:
                return source(tag)
            except (OSError, ValueError) as exc:
                return exc
        self.release_checker.start(read)

    def release_checked(self, result: object) -> None:
        if not isinstance(result, Exception):       # offline: what was known stays
            self.github = result
        self.show_state()

    def rejected(self) -> list[str]:
        """The drafts the test turned down, as "<tag>|<commit>", kept in the settings; without them, this session's."""
        settings = self.release_window.settings
        if settings is None:
            return list(self.rejected_here)
        return str(settings.value(REJECTED_KEY, "") or "").split()

    def show_state(self) -> None:
        """Each step's state and line, shown by its pills (their edge and their tooltip), and only the pill of the
        step to do now lit (none while a command runs)."""
        window = self.release_window
        running = window.commands.is_running()
        idle = not running and bool(window.commands.bash)
        facts = self.facts = self.read_facts()
        states = flow.step_states(facts)
        now = flow.current_step(facts)
        if running and now:
            states[now] = "running"
        self.states = states
        titles = {}
        for key, title, what in flow.STEPS:
            titles[key] = title
            self.lines[key] = self.detail(key, states[key], facts) or what
        for pill, (_attribute, step, _name, _caption, tip) in zip(self.pills, PILLS):
            state = states[step] if step else "later"
            if pill is self.rerun_ci_button and state == "now":
                state = "later"                 # the wait is the CI passes box's; this pill's turn is a failure
            if self.edges.get(pill) != EDGES[state]:
                self.edges[pill] = EDGES[state]
                pill.set_colour(EDGES[state])
            pill.setToolTip("\n\n".join([f"{titles[step]}: {self.lines[step]}", tip] if step else [tip]))
        release = self.release
        self.why_not.setText("" if now or not release.version else
                             f"Nothing to release: no commit since {release.last_tag}.")
        if not release.version:
            self.why_not.setText("build.ps1 names no $UpstreamVersion or no $Build.")
        self.why_not.setVisible(bool(self.why_not.text()))
        self.pull_button.setEnabled(idle and now == "pull")
        self.commit_button.setEnabled(idle and now == "commit")
        files = len(flow.dirty_paths(window.root)) if now == "commit" else 0
        self.commit_button.caption.setText(f"{files} file{'s' if files != 1 else ''} changed" if files else
                                           "Your changes")
        self.push_button.setEnabled(idle and now == "push")
        self.ci_box.setEnabled(now == "ci")
        self.ci_box.caption.setText({"building": "CI is running", "failed": "CI failed"}.get(facts.ci, "Waiting for CI")
                                    if now == "ci" else "CI passed" if facts.ci == "passed" else "Nothing to press")
        self.rerun_ci_button.setEnabled(idle and now == "ci" and facts.ci == "failed" and bool(self.rerunnable()))
        self.start_button.caption.setText(release.tag or "After CI passes")
        self.start_button.setEnabled(idle and now == "start")
        self.test_box.setEnabled(now == "test")
        self.test_box.caption.setText(("Test failed" if facts.rejected else f"Draft {release.tag}") if now == "test"
                                      else "Nothing to press")
        self.publish_button.setEnabled(idle and now == "test" and not facts.rejected)
        self.reject_button.setEnabled(now == "test" and not facts.rejected)
        target = self.open_target()
        self.open_button.setEnabled(bool(target))
        self.open_button.caption.setText(f"Draft {release.tag}" if facts.draft else
                                         release.last_tag or "No release yet")
        self.open_button.setToolTip(f"Open {target} on GitHub." if target else "There is no release on GitHub yet.")
        self.commit_button.caption.setText(self.commit_button.caption.text() if not release.taken or now != "commit"
                                           else f"Next build {release.next_version}")
        # CI passed on the commit this window waited for: Start release follows by itself, as in Nexus Release Tool
        if now == "ci":
            self.ci_waited = self.head
        elif now != "start" or self.ci_waited != self.head:
            self.ci_waited = ""
        elif idle and not flow.ready(window.root, window.base()) and flow.autostart(facts, self.ci_waited, self.head):
            self.ci_waited = ""
            QTimer.singleShot(0, self.auto_start)

    def open_target(self) -> str:
        if self.github is not None and self.github.url:
            return self.github.url
        return rp.release_page(self.release.last_tag) if self.release.last_tag else ""

    def auto_start(self) -> None:
        """Start release without its question, when it is still the step to do."""
        if not self.release_window.commands.is_running() and flow.current_step(self.read_facts()) == "start":
            self.output.set_text(f"CI passed: the draft of {self.release.tag} is made by itself.")
            self.release_window.run_git(rp.draft_command())

    def detail(self, key: str, state: str, facts: flow.Facts) -> str:
        """The step's line while it is the one to do or failed: what there is to do, in words; "" for its usual
        line."""
        if state == "running":
            if key == "push":
                progress = flow.local_checks(self.release_window.commands.output_of_run)
                if progress.started:
                    return progress.line() + " Then git push. The output is on the Commands tab."
            return RUNNING.get(key, RUNNING_ELSE)
        if key == "push" and state == "failed" and facts.push_failed:
            return facts.push_failed
        if state not in ("now", "failed"):
            return ""
        if key == "pull":
            return f"{facts.behind} commit{'s' if facts.behind != 1 else ''} on GitHub that this checkout lacks."
        if key == "commit":
            files = len(flow.dirty_paths(self.release_window.root))
            return f"{files} file{'s' if files != 1 else ''} changed. Press Commit."
        if key == "push":
            return f"{facts.ahead} commit{'s' if facts.ahead != 1 else ''} to push."
        if key == "ci":
            if facts.ci == "failed" and not self.rerunnable():
                return ("Run CI again asked GitHub to start the failed jobs again. Wait until GitHub shows them "
                        "running. When a test failed, running it again does not help. Fix it, then Commit and Push.")
            if facts.ci == "failed":
                return ("CI failed on this commit. When GitHub had trouble of its own, press Run CI again. When a "
                        "test failed, fix it, then Commit and Push.")
            return ("CI is running on this commit. Wait until it passes." if facts.ci == "building" else
                    "GitHub has no CI run on this commit yet. Wait a moment.")
        if key == "start":
            return f"Start release makes the draft of {self.release.tag}. It starts by itself when CI passes."
        if key == "test" and facts.rejected:
            return (f"Not OK: {self.release.tag} stays a draft. Fix what the test showed, then Commit. The next Start "
                    "release replaces the draft.")
        if key == "test":
            return (f"The draft of {self.release.tag} waits. Test its build on the BC-250 with install.ps1. "
                    "Then Publish, or Not OK.")
        if key == "publish":
            return "After the test: Publish, or Not OK."
        return ""

    # --- the pills ------------------------------------------------------------------------------------------------

    def rerunnable(self) -> list[rp.BuildRun]:
        """The failed CI runs of HEAD that Run CI again has not asked for yet."""
        window = self.release_window
        head = (rp.git(window.root, "rev-parse", "HEAD") or "").strip()
        return flow.not_asked(flow.failed_ci(window.build.runs, head), window.rerun_asked)

    def rerun_ci(self) -> None:
        failed = self.rerunnable()
        if failed:
            self.release_window.rerun_asked.update((r.url, r.attempt) for r in failed)
            self.release_window.run_git(flow.rerun_ci_command(failed))

    def pull(self) -> None:
        self.release_window.run_git(rp.pull_command())

    def commit(self) -> None:
        """Commit, and from there on by itself up to the test: Push, CI, Start release. One question for all of it.
        When the version's tag exists, the next build is written first, with its CHANGELOG entry."""
        window = self.release_window
        window.reload()
        release = self.release
        files = len(flow.dirty_paths(window.root))
        bump = (f"\n\n{release.tag} exists already, so the next build, {release.next_version}, is written first: "
                f"$Build = {release.build + 1} in build.ps1, with its CHANGELOG entry.") if release.taken else ""
        if not window.confirm_git("Commit", f"Commit {files} file{'s' if files != 1 else ''} as "
                                  f"\"{rp.DEFAULT_MESSAGE}\".{bump}\n\nThen the tool goes on by itself: it pushes, "
                                  "waits for CI and makes the draft release. It stops at the test.",
                                  rp.commit_command()):
            return
        window.commands.clear_logs()            # a new run: the logs of the runs before go
        if release.taken:
            try:
                written = rp.next_build(window.root, release)
            except (OSError, ValueError) as exc:
                self.output.set_text(f"The next build could not be written: {exc}")
                return
            self.output.set_text(f"{release.next_version}: written in " + ", ".join(
                p.relative_to(window.root).as_posix() for p in written) + ".")
        self.chain = True
        window.run_git(rp.commit_command())

    def start(self) -> None:
        """Start release, pressed: the draft, after its question."""
        window = self.release_window
        window.reload()
        reasons = flow.ready(window.root, window.base())
        if reasons:
            QMessageBox.warning(self, "Start release", "\n".join(reasons))
            return
        if window.confirm_git("Start release", f"Make {self.release.tag} a draft on GitHub. draft.ps1 builds, writes "
                              "the notes and makes the draft. It waits for the test.", rp.draft_command()):
            window.run_git(rp.draft_command())

    def publish(self) -> None:
        tag = self.release.tag
        if self.release_window.confirm_git("Publish", f"The test of {tag} passed. Publish the draft. GitHub makes "
                                           "its tag, and it becomes the Latest release.", rp.publish_command(tag)):
            self.release_window.run_git(rp.publish_command(tag))

    def reject(self) -> None:
        """Not OK: the draft stays a draft, and the Test step says so in red until the fix is committed."""
        if self.github is None:
            return
        mark = f"{self.release.tag}|{self.github.target}"
        settings = self.release_window.settings
        if settings is not None:
            kept = str(settings.value(REJECTED_KEY, "") or "").split()
            settings.setValue(REJECTED_KEY, " ".join([*kept, mark][-20:]))
        else:
            self.rejected_here.append(mark)
        self.output.set_text(f"{self.release.tag} stays a draft. Fix what the test showed, then Commit. The next "
                             "Start release replaces the draft.")
        self.release_window.tabs.setCurrentWidget(self)
        self.show_state()

    def open_release(self) -> None:
        if self.open_target():
            QDesktopServices.openUrl(QUrl(self.open_target()))
