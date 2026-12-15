# SPDX-License-Identifier: GPL-3.0-or-later
"""The window of the checkout it lives in: its release steps and its GitHub, as Nexus Release Tool has them.

Driver release: the release as numbered steps, from your own changes to the release on GitHub, and Contents, what it
is (release_page.py, flow.py). Commands: a command line in the checkout (command_line.py), where the steps' pills run
their commands and what each step wrote shows under a line that names it.
The header is a row of pills: Refresh, whether GitHub built the last push (it notifies when a build it saw running
passes or fails), how many of GitHub's API requests are left (green, orange under a tenth, red at none), GitHub
status (green while githubstatus.com reports GitHub up, red while it reports a problem; a click opens that page), and
Claude today (the tokens Claude Code on this machine used, from its transcripts; a click opens Claude's usage page).
The release tab's info symbol is at the right end of the title row. Under the release tab's pills, the ticker says
where the newest push's workflow runs stand: each run with its jobs and their steps."""

from __future__ import annotations

import time
from pathlib import Path

from PyQt6.QtCore import QSettings, Qt, QTimer, QUrl
from PyQt6.QtGui import QDesktopServices, QIcon
from PyQt6.QtWidgets import (QApplication, QFrame, QHBoxLayout, QLabel, QMainWindow, QMessageBox, QScrollArea,
                             QSizePolicy, QSystemTrayIcon, QTabWidget, QVBoxLayout, QWidget)

from . import APP_NAME, CHECKOUT, LOGO_PATH, data_dir
from . import flow
from . import plan as rp
from .command_line import CommandLine
from .release_page import ReleasePage
from .theme import BLUE, BORDER, GREEN, GREY, ORANGE, RED, RUNNING_BLUE
from .widgets import AppHeader, MetricBox, Pill, UpdateChecker, accent_button, same_width

COMMAND_LOG_DIR = data_dir() / "commands"           # every command line's output, a file a day (command_line.py)
SETTINGS_FILE = data_dir() / "settings.ini"         # the command line's history


def open_settings() -> QSettings:
    return QSettings(str(SETTINGS_FILE), QSettings.Format.IniFormat)


# A selected cell and the input field being typed in: the wiki's blue outline with rounded corners on a transparent
# background, not the desktop's solid highlight.
SELECTION_STYLESHEET = (
    "QTableWidget { outline:0; selection-background-color:transparent; selection-color:palette(text); "
    f"gridline-color:{BORDER}; }}"
    "QTableWidget::item { border:2px solid transparent; border-radius:6px; }"
    f"QTableWidget::item:selected {{ background:transparent; color:palette(text); border-color:{BLUE}; }}"
)


def open_url(url: str) -> None:
    QDesktopServices.openUrl(QUrl(url))



NOTIFY_MS = 10_000                      # how long a notification from the tray icon shows
_tray: QSystemTrayIcon | None = None    # made at the first notification, kept while the app runs


def tray_notify(summary: str, body: str) -> bool:
    """A notification from the app's icon in the notification area, Qt's QSystemTrayIcon. A click on it, or on the
    icon, brings the window to the front. False without a notification area."""
    global _tray
    app = QApplication.instance()
    if app is None or not QSystemTrayIcon.isSystemTrayAvailable():
        return False
    if _tray is None:
        _tray = QSystemTrayIcon(QIcon(str(LOGO_PATH)), app)
        _tray.setToolTip(APP_NAME)
        _tray.messageClicked.connect(_raise_window)
        _tray.activated.connect(lambda _reason: _raise_window())
    _tray.show()
    _tray.showMessage(summary, body, _tray.icon(), NOTIFY_MS)
    return True


def _raise_window() -> None:
    for widget in QApplication.topLevelWidgets():
        if isinstance(widget, ReleaseWindow) and widget.isVisible():
            if widget.isMinimized():
                widget.showNormal()
            widget.raise_()
            widget.activateWindow()


def desktop_notify(summary: str, body: str) -> bool:
    """A desktop notification from the tray icon (tray_notify); False when the desktop has none."""
    return tray_notify(summary, body)


BUILD_BUSY_MS = 15_000                  # how often to look while a build runs
BUILD_IDLE_MS = 300_000                 # and otherwise (unchanged answers do not count against GitHub's limit)
BUILD_SOON_MS = 10_000                  # while a pushed HEAD has no run yet: GitHub starts its CI seconds after a push
BUILD_LOOK = {"running": (RUNNING_BLUE, "Building"), "passed": (GREEN, "Passed"), "failed": (RED, "Failed"),
              "": (GREY, "No builds")}

class BuildIndicator(Pill):
    """Whether GitHub built the newest push: CI and the wiki on its commit. Looks every 15 s while a build runs,
    every 10 s while the pushed HEAD has no run yet, and every 5 minutes otherwise. A run seen running that finishes
    gives a desktop notification. A click opens the run that failed (or still runs), else the Actions page. When
    GitHub's hourly limit is used up, it says until when and waits till then. Requests carry the token of a gh login
    when there is one (plan.github_token)."""

    def __init__(self, window: "ReleaseWindow", source, notify):
        super().__init__("—", "GitHub build")
        self.release_window = window
        self.source = source            # rp.fetch_runs(etag, head): (runs | None when unchanged, etag)
        self.notify = notify
        self.etag = ""
        self.head = ""                          # the checkout's HEAD at the last look
        self.runs: list[rp.BuildRun] = []
        self.seen: dict[str, rp.BuildRun] = {}
        self.clicked.connect(self.open)
        self.checker = UpdateChecker(self)
        self.checker.finished.connect(self.checked)
        self.timer = QTimer(self, singleShot=True)
        self.timer.timeout.connect(self.check)
        self.rate = MetricBox("GitHub API left")    # GitHub's hourly limit: placed beside it by the window
        self.rate.setVisible(source is not None)
        self.signed_in = False                  # the last answer came with a token: the ticker reads the jobs
        self.show_state("", "Not looked yet.")
        self.show_rate(None)
        self.setVisible(source is not None)

    def check(self) -> None:
        if self.source is None:
            return
        etag, head = self.etag, (rp.git(self.release_window.root, "rev-parse", "HEAD") or "").strip()
        self.head = head
        self.checker.start(lambda: self._fetch(etag, head))

    def _fetch(self, etag: str, head: str) -> object:
        """Worker thread: the runs (those of HEAD complete, rp.fetch_runs), or the error to show."""
        try:
            return self.source(etag, head)
        except (OSError, ValueError) as exc:
            return exc

    def checked(self, result: object) -> None:
        if isinstance(result, rp.RateLimited):
            self.show_rate(result.rate)
            back = time.strftime("%H:%M", time.localtime(result.reset))
            hint = "" if result.signed_in else \
                "\n\nSigned in with gh (gh auth login), GitHub allows 5,000 requests an hour instead of 60."
            self.show_state("", f"{result}; looking again then.{hint}", limited=back)
            self.timer.start(max(BUILD_IDLE_MS, int((result.reset - time.time()) * 1000) + 5_000))
            return
        if isinstance(result, Exception):
            self.show_state("", f"GitHub could not be reached: {result}", unreachable=True)
            self.timer.start(BUILD_IDLE_MS)
            return
        runs, self.etag, *rate = result         # the limit as a third value (rp.fetch_runs); tests may leave it out
        if rate:
            self.show_rate(rate[0])
        finished: list[rp.BuildRun] = []
        if runs is not None:
            finished = rp.just_finished(self.seen, runs)
            self.runs, self.seen = runs, {r.url: r for r in runs}
        if finished:
            self.announce(finished)
        self.release_window.release_page.show_state()   # the release's steps, from the same runs
        self.release_window.release_page.check_release()    # and whether a draft waits
        self.release_window.release_page.check_times()  # and how long it takes
        latest = rp.latest_push(self.runs)
        ticker = self.release_window.ticker
        if self.awaiting_head():
            # Pushed, and GitHub has no run of it yet: its newest runs are the commit's before, which say nothing
            # of this one.
            waiting = f"Pushed {self.head[:7]}: waiting for GitHub to start its runs."
            self.show_state("running", waiting + "\n\nThe runs listed last are the commit's before it.")
            if not self.release_window.commands.is_running():
                ticker.show_local(waiting)
        else:
            self.show_state(rp.build_state(latest), self.details(latest))
            if ticker.local.startswith("Pushed "):
                ticker.show_local("")
        ticker.show_runs(latest, self.signed_in)
        running = any(not r.done for r in self.runs)
        self.timer.start(BUILD_SOON_MS if self.awaiting_head() else BUILD_BUSY_MS if running else BUILD_IDLE_MS)

    def awaiting_head(self) -> bool:
        """HEAD is pushed and GitHub has no run of it yet."""
        if not self.head or any(r.sha == self.head for r in self.runs):
            return False
        window = self.release_window
        return rp.git(window.root, "merge-base", "--is-ancestor", self.head, window.base()) is not None

    def details(self, latest: list[rp.BuildRun]) -> str:
        if not latest:
            return "No workflow runs on GitHub."
        head = f"{latest[0].sha[:7]} {latest[0].title}"
        return "\n".join([head, *(f"{r.label}: {'replaced by a later run' if rp.superseded(r, latest) else r.outcome}"
                                  for r in latest), "", "Click to open it on GitHub."])

    def show_state(self, state: str, tooltip: str, unreachable: bool = False, limited: str = "") -> None:
        if limited:
            color, text, self.state = ORANGE, "Limited", "limited"
            tooltip = f"GitHub's limit is reached, back at {limited}.\n\n{tooltip}"
        else:
            color, text = (GREY, "Offline") if unreachable else BUILD_LOOK[state]
            self.state = "unreachable" if unreachable else state
        self.set_colour(color)
        self.set_value(text, tooltip)

    def show_rate(self, rate: "rp.RateInfo | None") -> None:
        """How many of GitHub's requests are left this hour: none left is GitHub's limit, not a fault here."""
        if rate is None:
            value, color, now = "—", GREY, "The limit is not known yet."
        else:
            self.signed_in = rate.signed_in
            value, now = f"{rate.remaining:,}", f"{rate.text}."
            color = RED if rate.remaining == 0 else ORANGE if rate.remaining < rate.limit / 10 else GREEN
        sign_in = "" if rate is not None and rate.signed_in else \
            " Signed in with gh (gh auth login), it is 5,000 an hour instead of 60."
        self.rate.set_colour(color)
        self.rate.set_value(value, f"{now}\n\n"
            "GitHub's API answers a limited number of requests an hour; answers that did not change since the last "
            "look do not count. The limit is shared by everything on this network that asks GitHub without signing "
            f"in.{sign_in} When none are left, nothing is broken: GitHub answers again after the time shown.")

    def announce(self, finished: list[rp.BuildRun]) -> None:
        failed = [r for r in finished if not r.passed and not rp.superseded(r, self.runs)]
        summary = f"GitHub build {'failed' if failed else 'passed'}"
        body = "\n".join(f"{r.label}: {r.outcome}" for r in (failed or finished))
        self.notify(summary, body)
        QApplication.alert(self.release_window)

    def target(self) -> str:
        latest = rp.latest_push(self.runs)
        pick = next((r for r in latest if r.done and not r.passed and not rp.superseded(r, latest)), None) or \
            next((r for r in latest if not r.done), None)
        return pick.url if pick else rp.ACTIONS_URL.format(repo_url=rp.repo_url())

    def open(self) -> None:
        QDesktopServices.openUrl(QUrl(self.target()))

    def stop(self) -> None:
        self.timer.stop()
        self.checker.stop(2000)


JOBS_BUSY_MS = 10_000                   # how often the ticker reads the jobs while a run runs
TICKER_MARGINS = (11, 7, 11, 7)         # 12, 8, 12, 8 inside the border, as a pill's
TICK_MS = 1000                          # and counts its time


class WorkflowTicker(QFrame):
    """Under the release tab's pills, a box over the page's width: where GitHub's workflows on the newest push stand.
    The commit, then each run with its state, the time since it started, counted every second, and every job with the
    step it is at (plan.ticker_details). Signed in with gh, it reads the jobs of every run that runs every 10 seconds,
    and of a run that failed once (unchanged answers do not count against GitHub's limit). Without a token, the 60
    requests an hour are the build pill's, so it shows the runs only. A click opens the job that runs (or failed), else
    the run. While a run shown has failed, Run again starts its failed jobs again (gh run rerun --failed). Hidden
    until GitHub shows a run. A line wraps, never wider than the window. More lines than the box is high scroll
    inside it."""

    def __init__(self, source):
        super().__init__()
        self.source = source            # rp.fetch_jobs(url, etag): (jobs | None when unchanged, etag, rate)
        self.pushed: list[rp.BuildRun] = []     # every run of the newest push
        self.runs: list[rp.BuildRun] = []       # the runs shown
        self.jobs: dict[str, list[rp.BuildJob]] = {}    # by the run's url
        self.etags: dict[str, str] = {}
        self.final: set[str] = set()            # the runs whose jobs were read after they finished
        self.signed_in = False
        self.line = ""
        self.local = ""                         # CI's jobs here while Push runs them, in place of GitHub's runs
        self.local_failed = False
        self.on_rerun = None                    # the window's: runs a command in the Commands tab
        self.rerun_asked: set[tuple[str, int]] = set()  # the window's: the runs Run again was pressed for
        self.setObjectName("ticker")
        self.setStyleSheet(f"#ticker {{ border:1px solid {BORDER}; border-radius:6px; }}")
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.dot = QLabel("●")
        self.text = QLabel()
        self.text.setTextFormat(Qt.TextFormat.PlainText)                        # the jobs keep their indent
        self.text.setWordWrap(True)                                             # wrapped, never wider
        self.text.setAlignment(Qt.AlignmentFlag.AlignTop | Qt.AlignmentFlag.AlignLeft)
        self.text.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        # The lines scroll inside the box
        self.scroll = QScrollArea()
        self.scroll.setWidget(self.text)
        self.scroll.setWidgetResizable(True)
        self.scroll.setFrameShape(QFrame.Shape.NoFrame)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.scroll.setStyleSheet("QScrollArea, QScrollArea > QWidget > QWidget { background:transparent; }")
        lay = QHBoxLayout(self)
        lay.setContentsMargins(*TICKER_MARGINS)
        lay.addWidget(self.dot, 0, Qt.AlignmentFlag.AlignTop)
        lay.addWidget(self.scroll, 1)
        self.rerun_button = accent_button("Run again")
        self.rerun_button.setCursor(Qt.CursorShape.ArrowCursor)
        self.rerun_button.clicked.connect(self.rerun)
        self.rerun_button.setVisible(False)
        lay.addWidget(self.rerun_button, 0, Qt.AlignmentFlag.AlignTop)
        self.checker = UpdateChecker(self)
        self.checker.finished.connect(self.fetched)
        self.timer = QTimer(self, singleShot=True)
        self.timer.timeout.connect(self.fetch)
        self.clock = QTimer(self, interval=TICK_MS)
        self.clock.timeout.connect(self.render)
        self.setVisible(False)

    def show_runs(self, runs: list[rp.BuildRun], signed_in: bool) -> None:
        """The build pill looked: these are the newest push's runs, which the ticker shows."""
        self.pushed, self.signed_in = runs, signed_in
        self.runs = list(runs)
        urls = {r.url for r in self.runs}
        self.jobs = {url: jobs for url, jobs in self.jobs.items() if url in urls}
        self.etags = {url: etag for url, etag in self.etags.items() if url in urls}
        self.fetch()
        self.render()

    def wanted(self) -> list[rp.BuildRun]:
        """The runs whose jobs to read: those that run, and a failed one not read since it finished."""
        if self.source is None or not self.signed_in:
            return []
        return [r for r in self.runs if r.jobs_url and (not r.done or (not r.passed and r.url not in self.final))]

    def fetch(self) -> None:
        wanted = [(r.url, r.jobs_url, self.etags.get(r.url, ""), r.done) for r in self.wanted()]
        if wanted:
            self.checker.start(lambda: self._fetch(wanted))

    def _fetch(self, wanted: list[tuple[str, str, str, bool]]) -> dict:
        """Worker thread: each run's jobs (None when unchanged) with its ETag; a run GitHub did not answer for keeps
        what was read before."""
        found = {}
        for url, jobs_url, etag, done in wanted:
            try:
                jobs, etag, *_rate = self.source(jobs_url, etag)
            except (OSError, ValueError):
                continue
            found[url] = (jobs, etag, done)
        return found

    def fetched(self, found: dict) -> None:
        urls = {r.url for r in self.runs}
        for url, (jobs, etag, done) in found.items():
            if url not in urls:                 # a newer push meanwhile
                continue
            if jobs is not None:
                self.jobs[url] = jobs
            self.etags[url] = etag
            if done:
                self.final.add(url)
        self.render()

    def show_local(self, line: str, failed: bool = False) -> None:
        """While Push runs CI's jobs here: where they stand, in place of GitHub's runs, which know nothing of this
        push yet. "" goes
        back to GitHub's runs."""
        self.local, self.local_failed = line, failed
        self.render()

    def render(self) -> None:
        if self.local:
            self.setVisible(True)
            self.rerun_button.setVisible(False)
            self.dot.setStyleSheet(f"color:{RED if self.local_failed else RUNNING_BLUE};")
            self.line = self.local
            self.text.setText(self.local)
            self.setToolTip("draft.ps1 checks runs the checks CI runs here before git push. Nothing is on GitHub "
                            "yet. The output is on the Commands tab.")
            return
        now = time.time()
        self.setVisible(bool(self.runs))
        state = rp.build_state(self.runs)
        running = state == "running"
        if running and not self.clock.isActive():
            self.clock.start()
        elif not running:
            self.clock.stop()
        if running and self.wanted() and not self.timer.isActive():
            self.timer.start(JOBS_BUSY_MS)
        failed = flow.not_asked(flow.failed_runs(self.runs), self.rerun_asked)
        self.rerun_button.setVisible(bool(failed))
        if failed:
            self.rerun_button.setToolTip("Start the failed jobs of " + ", ".join(r.label for r in failed)
                                         + " again, on the same commit: " + flow.rerun_ci_command(failed))
        if not self.runs:
            return
        self.dot.setStyleSheet(f"color:{BUILD_LOOK[state][0]};")
        self.line = rp.ticker_line(self.runs, self.jobs, now)
        # Every run with its jobs, which was the tooltip while the ticker was one line. A run
        # that passed shows without them: its jobs are not read again once it finished, so they are as it ran.
        passed = {r.url for r in self.runs if r.passed}
        self.text.setText(rp.ticker_details(self.runs, {url: jobs for url, jobs in self.jobs.items()
                                                        if url not in passed}, now))
        sign_in = "" if self.signed_in or self.source is None else \
            "Signed in with gh (gh auth login), the ticker shows each job and the step it is at too.\n\n"
        self.setToolTip(sign_in + "Click to open it on GitHub.")

    def target(self) -> str:
        return "" if self.local else rp.ticker_target(self.runs, self.jobs)

    def rerun(self) -> None:
        failed = flow.not_asked(flow.failed_runs(self.runs), self.rerun_asked)
        if failed and self.on_rerun is not None:
            self.rerun_asked.update((r.url, r.attempt) for r in failed)
            self.on_rerun(flow.rerun_ci_command(failed))
            self.render()

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802 (Qt override)
        if event.button() == Qt.MouseButton.LeftButton and self.target():
            open_url(self.target())
        super().mouseReleaseEvent(event)

    def stop(self) -> None:
        self.timer.stop()
        self.clock.stop()
        self.checker.stop(2000)


class GitHubStatusIndicator(Pill):
    """GitHub status: green while githubstatus.com reports every part of GitHub working, red while it
    reports a problem (a build that waits in "queued" may be GitHub's), gray while it is not known. Looks every 5
    minutes; a click opens the status page."""

    def __init__(self, source):
        super().__init__("—", "GitHub status")
        self.source = source            # rp.fetch_github_status
        self.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(rp.STATUS_PAGE)))
        self.checker = UpdateChecker(self)
        self.checker.finished.connect(self.checked)
        self.timer = QTimer(self, singleShot=True)
        self.timer.timeout.connect(self.check)
        self.show_state("", "Not looked yet.")
        self.setVisible(source is not None)

    def check(self) -> None:
        if self.source is not None:
            self.checker.start(self._fetch)

    def _fetch(self) -> object:
        """Worker thread: the status, or the error to show."""
        try:
            return self.source()
        except (OSError, ValueError) as exc:
            return exc

    def checked(self, result: object) -> None:
        self.timer.start(BUILD_IDLE_MS)
        if isinstance(result, Exception):
            self.show_state("", f"githubstatus.com could not be reached: {result}")
            return
        lines = [result.description or "No status given.", *result.incidents, *result.affected]
        self.show_state("up" if result.up else "down", "\n".join(lines))

    def show_state(self, state: str, details: str) -> None:
        self.state = state
        self.set_colour({"up": GREEN, "down": RED}.get(state, GREY))
        self.set_value({"up": "Up", "down": "Problem"}.get(state, "Unknown"),
                       f"{details}\n\nClick to open {rp.STATUS_PAGE}")

    def stop(self) -> None:
        self.timer.stop()
        self.checker.stop(2000)


class ClaudeUsageIndicator(Pill):
    """Claude today: the tokens Claude Code on this machine used since midnight, read from its own transcripts
    (plan.fetch_claude_usage), blue once known; the tooltip adds the last 5 hours (Claude's usage window), the kinds
    and the models. Hidden without Claude Code here. Looks every 5 minutes; a click opens Claude's usage page, which
    shows the plan's limits (they are not on this machine)."""

    def __init__(self, source):
        super().__init__("\u2014", "Claude today")
        self.source = source            # rp.fetch_claude_usage: (today, last 5 hours) | None
        self.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(rp.CLAUDE_USAGE_PAGE)))
        self.checker = UpdateChecker(self)
        self.checker.finished.connect(self.checked)
        self.timer = QTimer(self, singleShot=True)
        self.timer.timeout.connect(self.check)
        self.set_value("\u2014", f"Not looked yet.\n\nClick to open {rp.CLAUDE_USAGE_PAGE}")
        self.setVisible(source is not None)

    def check(self) -> None:
        if self.source is not None:
            self.checker.start(self._fetch)

    def _fetch(self) -> object:
        """Worker thread: the usage, None without Claude Code, or the error to show."""
        try:
            return self.source()
        except (OSError, ValueError) as exc:
            return exc

    def checked(self, result: object) -> None:
        self.timer.start(BUILD_IDLE_MS)
        if result is None:
            self.setVisible(False)
            return
        if isinstance(result, Exception):
            self.set_colour(GREY)
            self.set_value("\u2014", f"Claude Code's transcripts could not be read: {result}")
            return
        today, recent = result
        self.set_colour(RUNNING_BLUE)
        self.set_value(rp.short_count(today.total), "\n".join([
            f"Today: {today.total:,} tokens in {today.messages:,} answers.",
            f"Last 5 hours: {recent.total:,} tokens in {recent.messages:,} answers.", "",
            f"Input {today.input:,}, output {today.output:,}, cache written {today.cache_write:,}, "
            f"cache read {today.cache_read:,}.",
            *(f"{model}: {tokens:,}" for model, tokens in today.models), "",
            "This counts Claude Code on this machine, from its transcripts. Other machines and claude.ai are not "
            "in it.",
            f"Click to open {rp.CLAUDE_USAGE_PAGE} for the plan's limits."]))

    def stop(self) -> None:
        self.timer.stop()
        self.checker.stop(2000)




class ReleaseWindow(QMainWindow):
    def __init__(self, root: Path = CHECKOUT, runs_source=rp.fetch_runs, notify=desktop_notify, settings=None,
                 status_source=rp.fetch_github_status, claude_source=rp.fetch_claude_usage, jobs_source=rp.fetch_jobs,
                 release_source=rp.fetch_release):
        """*runs_source* reads the GitHub Actions runs (None: no build indicator and no ticker); *jobs_source* the
        jobs of a run, for the ticker (None: the runs only); *notify* shows a desktop notification; *settings* keeps
        the command line's history (None: this session only); *status_source* reads githubstatus.com (None: no
        GitHub status); *claude_source* reads Claude Code's usage (None: no Claude pill); *release_source* reads the
        release of a tag on GitHub, a draft too (None: no draft is known)."""
        super().__init__()
        self.release_source = release_source
        self.root = root
        self.settings = settings
        self.base_ref = f"origin/{rp.BRANCH}"   # the last push, which the steps compare with (tests use another)
        self.setWindowTitle(APP_NAME)
        self.resize(1100, 640)
        self.setStyleSheet(SELECTION_STYLESHEET)
        header = self.header = AppHeader(APP_NAME, rp.checkout_stamp(root))   # never released: the commit says which
        self.refresh_pill = Pill("Refresh", "Click to refresh", "Read the checkout and its tags again, for changes "
                                 "made in a terminal")
        self.refresh_pill.clicked.connect(self.refresh)
        self.build = BuildIndicator(self, runs_source, notify)
        self.build.checker.finished.connect(self.refreshed)     # after the build's own slot: the steps are drawn
        self.ticker = WorkflowTicker(jobs_source)       # under the release tab's pills, fed by the build's looks
        self.ticker.on_rerun = self.run_git
        self.rerun_asked = self.ticker.rerun_asked      # Run CI again and the ticker's Run again, one memory
        self.github_status = GitHubStatusIndicator(status_source)
        self.claude = ClaudeUsageIndicator(claude_source)
        self.tabs = QTabWidget()
        self.release_page = ReleasePage(self)
        self.tabs.addTab(self.release_page, "Driver release")
        pills = [self.refresh_pill, self.build, self.build.rate, self.github_status, self.claude]
        for pill in pills:
            header.add_second(pill)
        same_width(pills)
        header.second_row.addStretch(1)
        header.add_action(self.release_page.info)       # the steps' explanation, at the right end of the title row
        self.tabs.addTab(self.release_page.contents, "Contents")
        self.commands = CommandLine(root, settings, finished=self.command_finished,
                                    log_dir=COMMAND_LOG_DIR if settings is not None else None)
        self.commands.output_callback = self.release_page.command_output
        self.commands_tab = self.tabs.addTab(self.commands, "Commands")
        self.tabs.setTabToolTip(self.commands_tab, "Runs a command in the checkout and shows its output, with what "
                                                   "each step wrote")
        self.seen = ""                          # the checkout as last read: fingerprint()
        central = QWidget()
        lay = QVBoxLayout(central)
        lay.addLayout(header)
        columns = QHBoxLayout()
        columns.setContentsMargins(0, lay.spacing(), 0, 0)
        columns.addWidget(self.tabs, 1)
        lay.addLayout(columns, 1)
        self.setCentralWidget(central)
        self.reload()
        self.build.check()
        self.github_status.check()
        self.claude.check()

    def step_wrote(self, page: QWidget, name: str, text: str) -> None:
        """A step's log: it shows in Commands under the step's name, and Commands opens when the step's page is the
        tab open."""
        self.commands.note(name, text)
        if self.tabs.currentWidget() is page and text.strip():
            self.tabs.setCurrentIndex(self.commands_tab)

    def run_git(self, command: str) -> None:
        if self.commands.run_now(command):
            self.tabs.setCurrentIndex(self.commands_tab)
        self.release_page.show_state()          # the pills rest while the command runs

    def confirm_git(self, title: str, what: str, command: str) -> bool:
        """Push and release reach GitHub: they ask first, with the command and what it sends, and say when the token
        on this machine reaches more than this repository."""
        warning = rp.token_warning(rp.github_token())
        text = f"{what}\n\n{command}" + (f"\n\n\u26a0 {warning}" if warning else "") + "\n\nGo ahead?"
        return QMessageBox.question(self, title, text) == QMessageBox.StandardButton.Yes

    def push(self) -> None:
        commits = (rp.git(self.root, "log", "--oneline", f"{self.base()}..HEAD") or "").strip()
        if self.confirm_git("git push", f"Push to GitHub:\n\n{commits}", rp.push_command()):
            self.run_git(rp.push_command())

    def fingerprint(self) -> str:
        """The checkout as the window reads it: HEAD, the last push, the working tree and the tags. A command that
        left them as they were needs no reload."""
        return "\n".join(rp.git(self.root, *args) or "" for args in (
            ("rev-parse", "HEAD"), ("rev-parse", "-q", "--verify", self.base()), ("status", "--porcelain"),
            ("for-each-ref", "--format=%(refname) %(objectname)", "refs/tags")))

    def command_finished(self) -> None:
        """A command ended: the checkout is read again when it changed anything, else only the steps' pills and
        GitHub's state."""
        self.release_page.command_ended()
        if self.fingerprint() != self.seen:
            self.refresh()
            return
        self.release_page.show_state()
        self.build.check()
        self.github_status.check()
        self.claude.check()

    def base(self) -> str:
        return self.base_ref

    def refresh(self) -> None:
        """reload(). The pill says it is at it until GitHub's runs are in: the checkout is read here, GitHub's runs
        in a thread."""
        self.refresh_pill.caption.setText("Refreshing…")
        self.refresh_pill.caption.repaint()             # drawn before the checkout is read, which holds the window
        QApplication.setOverrideCursor(Qt.CursorShape.WaitCursor)
        try:
            self.reload()
        finally:
            QApplication.restoreOverrideCursor()
        if self.build.source is None:
            self.refreshed()
        self.build.check()
        self.github_status.check()
        self.claude.check()

    def refreshed(self, _result: object = None) -> None:
        """GitHub's runs are in (or could not be had: the build pill says so): the time of this refresh."""
        if self.refresh_pill.caption.text() == "Refreshing…":
            self.refresh_pill.caption.setText(f"Refreshed {time.strftime('%H:%M')}")

    def reload(self) -> None:
        self.release_page.fill()
        self.release_page.show_state()
        self.release_page.check_release()
        self.seen = self.fingerprint()

    def closeEvent(self, event) -> None:  # noqa: N802 (Qt override)
        self.build.stop()
        self.release_page.release_checker.stop(2000)
        self.ticker.stop()
        if _tray is not None:                           # no icon left behind in the notification area
            _tray.hide()
        self.github_status.stop()
        self.claude.stop()
        self.commands.shutdown()
        super().closeEvent(event)
