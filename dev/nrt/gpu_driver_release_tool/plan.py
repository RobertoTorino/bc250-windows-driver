# SPDX-License-Identifier: GPL-3.0-or-later
"""What a release of the driver is made of, for the window in main_window.py, and on its own: dev\\nrt\\run.ps1 --list
prints it. It needs no PyQt6. Nothing here commits, tags or pushes: it gives the commands for that, which the window
runs when you press a pill.

The driver's version is upstream's four numbers with our label, such as 0.7.216.115-bc250.1 (CLAUDE.md, rule 9):
build.ps1 names upstream's version and $Build, which counts our builds of one pin. Its tag is v<version>. A new
release of the same pin needs a higher $Build first: next_build() writes it, with its CHANGELOG entry.

The GitHub part reads the workflow runs, their jobs, GitHub's hourly limit and githubstatus.com, as Nexus Release
Tool does. The Claude part counts the tokens Claude Code on this machine used, from its own transcripts.

A release goes up as a draft (draft.ps1 draft), waits for the test on the BC-250, and Publish makes it a release, as
in Nexus Release Tool. GitHub makes the tag when the draft is published."""

from __future__ import annotations

import datetime
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

CHECKOUT = Path(__file__).resolve().parents[3]        # dev/nrt/gpu_driver_release_tool/plan.py: the repository
BUILD_SCRIPT = "build.ps1"
DRAFT_SCRIPT = "dev/nrt/draft.ps1"      # the checks before a push, and the draft release (build, notes, draft)
RULES_CHECK = "tools/check_repo.py"     # the repository's rules: before a commit, as CI's first job
BRANCH = "main"
DEFAULT_MESSAGE = "see changelog"       # every commit's message: what changed is in the CHANGELOG
_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)\.(\d+)-bc250\.(\d+)$")
USER_AGENT = "gpu-driver-release-tool"


# --- git (read-only) -------------------------------------------------------------------------------------------

def git_run(root: Path, *args: str) -> subprocess.CompletedProcess:
    """git *args in *root*, finished. UTF-8 whatever the locale says, and no optional locks: the build pill's looks
    run git status here, which would otherwise take .git/index.lock while the Commands tab runs git add."""
    return subprocess.run(["git", *args], cwd=root, capture_output=True, text=True, encoding="utf-8",
                          errors="replace", env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"},
                          creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))


def git(root: Path, *args: str) -> str | None:
    try:
        result = git_run(root, *args)
    except OSError:
        return None
    return result.stdout if result.returncode == 0 else None


def amsterdam_now(now: datetime.datetime | None = None) -> datetime.datetime:
    """Europe/Amsterdam time without a tz database: CET, CEST from the last Sunday of March to the last Sunday of
    October, switching at 01:00 UTC."""
    utc = (now or datetime.datetime.now(datetime.timezone.utc)).astimezone(datetime.timezone.utc)

    def last_sunday(month: int) -> datetime.datetime:
        day = datetime.datetime(utc.year, month, 31, 1, tzinfo=datetime.timezone.utc)
        return day - datetime.timedelta(days=(day.weekday() + 1) % 7)

    summer = last_sunday(3) <= utc < last_sunday(10)
    return (utc + datetime.timedelta(hours=2 if summer else 1)).replace(tzinfo=None)


def checkout_stamp(root: Path = CHECKOUT) -> str:
    """The checkout's last commit and its time in Amsterdam ("c109b51 · 15-12-2026 03:46"), where a released app
    shows its version; "" outside a git checkout."""
    out = (git(root, "log", "-1", "--format=%h %ct") or "").split()
    if len(out) != 2 or not out[1].isdigit():
        return ""
    when = amsterdam_now(datetime.datetime.fromtimestamp(int(out[1]), datetime.timezone.utc))
    return f"{out[0]} · {when:%d-%m-%Y %H:%M}"


# --- the driver's version --------------------------------------------------------------------------------------

def build_value(root: Path, name: str) -> str:
    """A value build.ps1 sets at the start of a line ($Tag = '...', $Build = 1), as draft.ps1 reads it; ""
    when it sets none."""
    try:
        text = (root / BUILD_SCRIPT).read_text(encoding="utf-8")
    except OSError:
        return ""
    found = re.search(rf"(?m)^\${re.escape(name)} = '?([^'\r\n]+?)'?\s*$", text)
    return found[1] if found else ""


def driver_version(root: Path) -> str:
    """0.7.216.117-bc250.1: upstream's four numbers with our label and the build number; "" without both."""
    upstream, build = build_value(root, "UpstreamVersion"), build_value(root, "Build")
    return f"{upstream.split('-')[0]}-bc250.{build}" if upstream and build.isdigit() else ""


def tag_key(tag: str) -> tuple[int, ...]:
    found = _TAG.match(tag)
    return tuple(int(x) for x in found.groups()) if found else ()


def release_tags(root: Path) -> list[str]:
    """The driver's release tags here, oldest first."""
    return sorted((t for t in (git(root, "tag", "--list", "v*") or "").split() if _TAG.match(t)), key=tag_key)


def tag_commit(root: Path, tag: str) -> str:
    return (git(root, "rev-list", "-n", "1", tag) or "").strip()


_ENTRY = re.compile(r"^Changelog: .*$", re.M)
KINDS = ("Breaking.", "Added.", "Fixed.")


def changelog_entries(text: str) -> list[str]:
    """Each entry of a CHANGELOG, its Changelog: line included, newest first."""
    starts = [m.start() for m in _ENTRY.finditer(text)]
    return [text[a:b].strip() for a, b in zip(starts, starts[1:] + [len(text)])]


def new_entries(root: Path, since: str | None) -> list[str]:
    """The CHANGELOG's entries since the tag *since*, newest first: every entry without a tag."""
    now = changelog_entries((root / "CHANGELOG").read_text(encoding="utf-8") if (root / "CHANGELOG").is_file() else "")
    if not since:
        return now
    before = set(changelog_entries(git(root, "show", f"{since}:CHANGELOG") or ""))
    return [entry for entry in now if entry not in before]


@dataclass
class Release:
    """What the next release is: its version and tag from build.ps1, and what changed since the last release."""
    version: str                        # 0.7.216.117-bc250.1
    tag: str                            # v0.7.216.117-bc250.1
    upstream_tag: str                   # upstream's tag build.ps1 pins
    upstream_commit: str
    build: int                          # $Build
    last_tag: str | None                # the newest release tag here
    commits: int                        # commits since it (all of them without one)
    taken: bool                         # the version's tag exists already: the next release needs a higher $Build
    entries: list[str] = field(default_factory=list)    # the CHANGELOG's entries since the last release

    @property
    def something(self) -> bool:
        """Whether there is anything to release: a commit since the last release, or no release yet."""
        return self.last_tag is None or self.commits > 0

    @property
    def next_version(self) -> str:
        return f"{self.version.rsplit('.', 1)[0]}.{self.build + 1}"


def load_release(root: Path) -> Release:
    version = driver_version(root)
    tags = release_tags(root)
    last = tags[-1] if tags else None
    count = (git(root, "rev-list", "--count", f"{last}..HEAD" if last else "HEAD") or "0").strip()
    build = build_value(root, "Build")
    tag = f"v{version}" if version else ""
    return Release(version, tag, build_value(root, "Tag"), build_value(root, "Commit"),
                   int(build) if build.isdigit() else 0, last, int(count) if count.isdigit() else 0,
                   bool(tag) and tag in tags, new_entries(root, last))


def next_build(root: Path, release: Release, now: datetime.datetime | None = None) -> list[Path]:
    """Writes $Build one higher in build.ps1, with its CHANGELOG entry: what a new release of the same pin needs
    first. Returns the files written."""
    script = root / BUILD_SCRIPT
    text = script.read_text(encoding="utf-8")
    new = release.build + 1
    text, count = re.subn(r"(?m)^\$Build = \d+\s*$", f"$Build = {new}", text, count=1)
    if count != 1:
        raise ValueError(f"{BUILD_SCRIPT} sets no $Build")
    script.write_bytes(text.encode("utf-8"))
    log = root / "CHANGELOG"
    stamp = amsterdam_now(now).strftime("%d-%m-%Y %H:%M:%S")
    entry = (f"Added. Build {new} of the pin `{release.upstream_tag}`: `$Build` in `{BUILD_SCRIPT}` is {new}, so "
             f"the next release is `v{release.next_version}`.")
    log.write_bytes(f"Changelog: {stamp}\n\n{entry}\n\n{log.read_text(encoding='utf-8')}".encode("utf-8"))
    return [script, log]


def release_page(tag: str) -> str:
    return f"https://github.com/{repo_slug()}/releases/tag/{tag}"


# --- GitHub Actions: did the push build? -----------------------------------------------------------------------

_slug: str | None = None


def repo_slug(root: Path = CHECKOUT) -> str:
    """owner/name of the repository on GitHub, from the remote origin; read once."""
    global _slug
    if _slug is None:
        url = (git(root, "remote", "get-url", "origin") or "").strip()
        found = re.search(r"github\.com[:/](.+?)(?:\.git)?/?$", url)
        _slug = found[1] if found else ""
    return _slug


def repo_url() -> str:
    return f"https://github.com/{repo_slug()}"

RUNS_URL = "https://api.github.com/repos/{repo}/actions/runs?per_page={page}"
RUNS_PAGE = 30
HEAD_RUNS_URL = "https://api.github.com/repos/{repo}/actions/runs?head_sha={sha}&per_page=100"
WORKFLOW_RUNS_URL = "https://api.github.com/repos/{repo}/actions/workflows/{file}/runs?branch=main&per_page=10"
ACTIONS_URL = "{repo_url}/actions"
OK_CONCLUSIONS = ("success", "skipped", "neutral")


@dataclass(frozen=True)
class BuildRun:
    """One workflow run on GitHub: CI or the wiki, on a branch."""
    workflow: str                       # "CI"
    ref: str                            # "main"
    status: str                         # "queued", "in_progress", "completed", ...
    conclusion: str                     # "success", "failure", "canceled", ...; "" until it is completed
    url: str                            # its page; also what tells two runs apart
    sha: str
    title: str                          # the commit message's first line
    jobs_url: str = ""                  # its jobs on GitHub's API (fetch_jobs)
    started: float = 0.0                # seconds since the epoch; 0 when GitHub does not say
    file: str = ""                      # its workflow's file: "ci.yml", "docs.yml"
    attempt: int = 1                    # GitHub's run_attempt: a rerun is the same run, one attempt on
    ended: float = 0.0                  # when it ended (GitHub's updated_at once completed); 0 while it runs

    @property
    def done(self) -> bool:
        return self.status == "completed"

    @property
    def passed(self) -> bool:
        return self.done and self.conclusion in OK_CONCLUSIONS

    @property
    def outcome(self) -> str:
        return ("passed" if self.passed else self.conclusion.replace("_", " ") or "failed") if self.done \
            else self.status.replace("_", " ")

    @property
    def label(self) -> str:
        return f"{self.workflow} on {self.ref}"


def parse_runs(data: object) -> list[BuildRun]:
    runs = data.get("workflow_runs", []) if isinstance(data, dict) else []
    return [BuildRun(str(r.get("name") or ""), str(r.get("head_branch") or ""), str(r.get("status") or ""),
                     str(r.get("conclusion") or ""), str(r.get("html_url") or ""), str(r.get("head_sha") or ""),
                     str(r.get("display_title") or ""), str(r.get("jobs_url") or ""),
                     epoch(r.get("run_started_at")), str(r.get("path") or "").split("@")[0].rsplit("/", 1)[-1],
                     int(r.get("run_attempt") or 1),
                     epoch(r.get("updated_at")) if r.get("status") == "completed" else 0.0)
            for r in runs if isinstance(r, dict)]


def epoch(text: object) -> float:
    """GitHub's time ("2026-10-28T09:12:03Z") in seconds since the epoch; 0 without one."""
    try:
        return datetime.datetime.fromisoformat(str(text).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


@dataclass(frozen=True)
class RateInfo:
    """GitHub's hourly limit as its last answer reported it (the X-RateLimit headers, also on unchanged answers)."""
    limit: int
    remaining: int
    reset: float                        # seconds since the epoch
    signed_in: bool

    @classmethod
    def from_headers(cls, headers, signed_in: bool) -> "RateInfo | None":
        try:
            return cls(int(headers.get("X-RateLimit-Limit")), int(headers.get("X-RateLimit-Remaining")),
                       float(headers.get("X-RateLimit-Reset")), signed_in)
        except (TypeError, ValueError, AttributeError):
            return None

    @property
    def until(self) -> str:
        return time.strftime("%H:%M", time.localtime(self.reset))

    @property
    def text(self) -> str:
        who = "signed in" if self.signed_in else "not signed in"
        return f"GitHub API: {self.remaining:,} of {self.limit:,} left until {self.until}, {who}"


class RateLimited(OSError):
    """GitHub refuses until *reset* (seconds since the epoch): the hour's requests are used up."""

    def __init__(self, reset: float, signed_in: bool, rate: RateInfo | None = None):
        super().__init__(f"GitHub's hourly limit is used up until {time.strftime('%H:%M', time.localtime(reset))}")
        self.reset = reset
        self.signed_in = signed_in
        self.rate = rate or RateInfo(60 if not signed_in else 5000, 0, reset, signed_in)


_token: str | None = None               # the token found once per run; "" when there is none
_token_lock = threading.Lock()          # the checks run in worker threads: one asks gh, the others wait for it


def github_token(run=subprocess.run) -> str:
    """GITHUB_TOKEN or GH_TOKEN, else the token of a gh login (gh auth token); "" without one. With a token GitHub
    allows 5,000 requests an hour instead of 60. It is only sent to GitHub's API and never stored here."""
    global _token
    with _token_lock:
        if _token is None:
            token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
            gh = shutil.which("gh") or ""
            if not token and gh:
                try:
                    out = run([gh, "auth", "token"], capture_output=True, text=True, timeout=10)
                    token = out.stdout.strip() if out.returncode == 0 else ""
                except (OSError, subprocess.SubprocessError):
                    token = ""
            _token = token              # only the finished answer: never "" while gh is still being asked
        return _token


def token_warning(token: str) -> str:
    """What push and tag say about the GitHub token on this machine: a gh login (gho_) or a classic token (ghp_)
    reaches every repository of the account, a fine-grained one (github_pat_) only those it names. "" when it is
    fine-grained or there is none."""
    if not token or token.startswith("github_pat_"):
        return ""
    return ("The GitHub token on this machine is a gh login or a classic token. It reaches every repository of "
            "your account, not just this one. A fine-grained token for just this repository limits what someone "
            "with this account can do. Make one on github.com under Settings, Developer settings, Fine-grained tokens.")


def github_get(url: str, etag: str = "") -> tuple[object | None, str, RateInfo | None]:
    """GitHub's API answer at *url* (parsed JSON), the ETag to send next time and GitHub's hourly limit as it
    stands; the answer None when nothing changed since *etag*. GitHub answers that with 304, which does not count
    against the limit (60 requests without a token, 5,000 with the token of a gh login). Raises RateLimited when
    the limit is used up, OSError offline."""
    global _token
    token = github_token()
    headers = {"Accept": "application/vnd.github+json", "User-Agent": USER_AGENT}
    if etag:
        headers["If-None-Match"] = etag
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            return (json.load(response), response.headers.get("ETag", ""),
                    RateInfo.from_headers(response.headers, bool(token)))
    except urllib.error.HTTPError as exc:
        if exc.code == 304:
            return None, etag, RateInfo.from_headers(exc.headers, bool(token))
        if exc.code == 401 and token:            # an expired or revoked login: go on without it
            _token = ""
            return github_get(url, etag)
        if exc.code in (403, 429) and exc.headers.get("X-RateLimit-Remaining") == "0":
            raise RateLimited(float(exc.headers.get("X-RateLimit-Reset") or time.time() + 3600), bool(token),
                              RateInfo.from_headers(exc.headers, bool(token))) from exc
        raise


_pages: dict[str, tuple[str, list[BuildRun]]] = {}     # the runs read last at each url: its ETag and its runs


def runs_at(url: str, etag: str) -> tuple[list[BuildRun], str, bool, RateInfo | None]:
    """The runs at *url*, the ETag to send next time, whether they changed since *etag* and GitHub's limit; when
    GitHub says nothing changed (304, which costs no request), the runs read last at that url."""
    data, etag, rate = github_get(url, etag)
    runs = parse_runs(data) if data is not None else _pages.get(url, ("", []))[1]
    _pages[url] = (etag, runs)
    return runs, etag, data is not None, rate


def runs_again(url: str) -> list[BuildRun]:
    """The runs at *url*, asked with the ETag of the last time: unchanged, they cost no request (runs_at)."""
    return runs_at(url, _pages.get(url, ("", []))[0])[0]


def fetch_runs(etag: str = "", sha: str = "") -> tuple[list[BuildRun] | None, str, RateInfo | None]:
    """The newest workflow runs (newest first), the ETag to send next time and GitHub's hourly limit as it stands;
    runs None when nothing changed since *etag* (github_get). With *sha*, the checkout's HEAD: when the page is
    full and ends on a run of that commit, its older runs are under the page, so they come from GitHub's list of
    that commit's runs too (one more request, with an ETag of its own)."""
    repo = repo_slug()
    runs, etag, changed, rate = runs_at(RUNS_URL.format(repo=repo, page=RUNS_PAGE), etag)
    more: list[BuildRun] = []
    if sha and len(runs) >= RUNS_PAGE and runs[-1].sha == sha:
        url = HEAD_RUNS_URL.format(repo=repo, sha=sha)
        more, _etag, found_changed, rate = runs_at(url, _pages.get(url, ("", []))[0])
        changed = changed or found_changed
    if not changed:
        return None, etag, rate
    seen = {r.url for r in runs}
    return runs + [r for r in more if r.url not in seen], etag, rate


def latest_push(runs: list[BuildRun]) -> list[BuildRun]:
    """The runs of the newest commit: a push starts CI and the wiki on the same commit."""
    return [r for r in runs if r.sha == runs[0].sha] if runs else []


def superseded(run: BuildRun, runs: list[BuildRun]) -> bool:
    """Whether *run* was canceled for a later run of its workflow on the same commit and ref: GitHub cancels a
    waiting run when a newer one of the same concurrency group comes, so it was never a failure."""
    return (run.done and run.conclusion in ("cancelled", "canceled")
            and any(r is not run and r.workflow == run.workflow and r.sha == run.sha and r.ref == run.ref
                    and (r.started >= run.started or not r.done) for r in runs))


def build_state(runs: list[BuildRun]) -> str:
    """"running" while one of *runs* has not finished, else "failed" when one did not pass, else "passed"; ""
    without runs. A run canceled for a later one of its workflow on the same commit does not count (superseded)."""
    runs = [r for r in runs if not superseded(r, runs)]
    if not runs:
        return ""
    if not all(r.done for r in runs):
        return "running"
    return "passed" if all(r.passed for r in runs) else "failed"


def just_finished(before: dict[str, BuildRun], runs: list[BuildRun]) -> list[BuildRun]:
    """The runs that were running at the last look (*before*, by url) and have finished now."""
    return [r for r in runs if r.done and r.url in before and not before[r.url].done]


# --- GitHub Actions: the jobs of a run and the step each is at, for the ticker -----------------------------------

@dataclass(frozen=True)
class BuildJob:
    """One job of a workflow run (a CI matrix entry, the release build) and the step it is at."""
    name: str                           # "pytest (core)"
    status: str                         # "queued", "in_progress", "completed"
    conclusion: str                     # "success", "failure", ...; "" until it is completed
    url: str                            # its page, with its log
    step: str = ""                      # the step that runs, else the first that failed, else the next; ""
    step_number: int = 0                # its place among the job's steps, from 1; 0 without one
    steps: int = 0

    @property
    def done(self) -> bool:
        return self.status == "completed"

    @property
    def passed(self) -> bool:
        return self.done and self.conclusion in OK_CONCLUSIONS

    @property
    def outcome(self) -> str:
        return ("passed" if self.passed else self.conclusion.replace("_", " ") or "failed") if self.done \
            else self.status.replace("_", " ")


def current_step(steps: list[dict]) -> tuple[str, int]:
    """The step a job is at, with its place from 1: the one running, else the first that did not pass (a failed
    job's), else the first not finished (between two steps); ("", 0) without one."""
    for pick in (lambda st: st.get("status") == "in_progress",
                 lambda st: st.get("status") == "completed" and (st.get("conclusion") or "") not in OK_CONCLUSIONS,
                 lambda st: st.get("status") != "completed"):
        for i, st in enumerate(steps):
            if pick(st):
                return str(st.get("name") or ""), i + 1
    return "", 0


def parse_jobs(data: object) -> list[BuildJob]:
    jobs = data.get("jobs", []) if isinstance(data, dict) else []
    found = []
    for job in jobs:
        if not isinstance(job, dict):
            continue
        steps = [st for st in job.get("steps") or [] if isinstance(st, dict)]
        step, number = current_step(steps)
        found.append(BuildJob(str(job.get("name") or ""), str(job.get("status") or ""),
                              str(job.get("conclusion") or ""), str(job.get("html_url") or ""), step, number,
                              len(steps)))
    return found


def fetch_jobs(url: str, etag: str = "") -> tuple[list[BuildJob] | None, str, RateInfo | None]:
    """The jobs of a run (its BuildRun.jobs_url) with the step each is at, read as fetch_runs reads the runs."""
    data, etag, rate = github_get(f"{url}?per_page=100", etag)
    return (None if data is None else parse_jobs(data)), etag, rate


def elapsed(seconds: float) -> str:
    """2:14, or 1:02:03 past an hour."""
    total = max(0, int(seconds))
    hours, rest = divmod(total, 3600)
    return f"{hours}:{rest // 60:02d}:{rest % 60:02d}" if hours else f"{rest // 60}:{rest % 60:02d}"


def ticker_runs(runs: list[BuildRun]) -> list[BuildRun]:
    """The ticker's runs in its order: those running, then those that failed, then those that passed."""
    return sorted(runs, key=lambda r: 0 if not r.done else 2 if r.passed else 1)


def run_line(run: BuildRun, jobs: list[BuildJob] | None, now: float) -> str:
    """Where one run stands, for the ticker: "CI on main: 3 of 8 jobs done · pytest (core): Run tests (4/7) ·
    2:14"; a failed run names its job and step; without its jobs (not read), the run's own state."""
    if run.passed:
        return f"{run.label}: passed"
    failed = [j for j in jobs or [] if j.done and not j.passed]
    if run.done:
        where = (f" in {failed[0].name}" + (f", step {failed[0].step}" if failed[0].step else "")) if failed else ""
        return f"{run.label}: {run.outcome}{where}"
    parts = [f"{run.label}: {run.outcome}"]
    if jobs:
        parts = [f"{run.label}: {sum(j.done for j in jobs)} of {len(jobs)} jobs done"]
        if failed:
            parts.append(f"{len(failed)} failed")
        parts += [f"{j.name}: {j.step} ({j.step_number}/{j.steps})" if j.step else j.name
                  for j in jobs if j.status == "in_progress"]
    if run.started:
        parts.append(elapsed(now - run.started))
    return " · ".join(parts)


def ticker_line(runs: list[BuildRun], jobs: dict[str, list[BuildJob]], now: float) -> str:
    """The ticker: every run of the newest push, the running ones first (run_line)."""
    return "   |   ".join(run_line(r, jobs.get(r.url), now) for r in ticker_runs(runs))


def ticker_details(runs: list[BuildRun], jobs: dict[str, list[BuildJob]], now: float) -> str:
    """The ticker's tooltip: the commit, then each run with every job and the step it is at."""
    if not runs:
        return ""
    lines = [f"{runs[0].sha[:7]} {runs[0].title}"]
    for run in ticker_runs(runs):
        lines += ["", f"{run.label}: {run.outcome}"
                  + (f", {elapsed(now - run.started)}" if run.started and not run.done else "")]
        for job in jobs.get(run.url) or []:
            step = f", step {job.step_number} of {job.steps}: {job.step}" if job.step and not job.passed else ""
            lines.append(f"    {job.name}: {job.outcome}{step}")
    return "\n".join(lines)


def ticker_target(runs: list[BuildRun], jobs: dict[str, list[BuildJob]]) -> str:
    """What a click on the ticker opens: the job that runs, else the one that failed, else the run that runs or
    failed, else the newest run; "" without runs."""
    ordered = ticker_runs(runs)
    for run in ordered:
        if run.passed:
            break
        listed = jobs.get(run.url) or []
        pick = next((j for j in listed if j.status == "in_progress"), None) or \
            next((j for j in listed if j.done and not j.passed), None)
        return pick.url if pick and pick.url else run.url
    return ordered[0].url if ordered else ""


# --- GitHub's own status: is GitHub up? ------------------------------------------------------------------------

STATUS_PAGE = "https://www.githubstatus.com/"
STATUS_URL = STATUS_PAGE + "api/v2/summary.json"


@dataclass(frozen=True)
class GitHubStatus:
    """What githubstatus.com reports: up when every part of GitHub works as it should and no incident is open. The
    page's indicator goes back to "none" while an incident is still being monitored, so an open incident counts as a
    problem by itself."""
    indicator: str                      # "none", "minor", "major", "critical" (Statuspage's)
    description: str                    # "All Systems Operational", "Partially Degraded Service"
    affected: tuple[str, ...] = ()      # "Actions: degraded performance"
    incidents: tuple[str, ...] = ()     # the open incidents: their names, with their stage ("monitoring")

    @property
    def up(self) -> bool:
        return self.indicator == "none" and not self.incidents


def parse_github_status(data: object) -> GitHubStatus:
    data = data if isinstance(data, dict) else {}
    status = data.get("status") if isinstance(data.get("status"), dict) else {}
    affected = tuple(f"{c.get('name')}: {str(c.get('status')).replace('_', ' ')}" for c in data.get("components") or []
                     if isinstance(c, dict) and c.get("status") not in (None, "operational"))
    incidents = tuple(str(i.get("name")) + (f" ({i.get('status')})" if i.get("status") else "")
                      for i in data.get("incidents") or [] if isinstance(i, dict) and i.get("name"))
    return GitHubStatus(str(status.get("indicator") or ""), str(status.get("description") or ""), affected, incidents)


def fetch_github_status() -> GitHubStatus:
    """githubstatus.com's summary (a public page: no token, no limit to count). Raises OSError offline."""
    request = urllib.request.Request(STATUS_URL, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=15) as response:
        return parse_github_status(json.load(response))


# --- Claude usage: the tokens Claude Code used, from its transcripts on this machine ------------------------------

CLAUDE_USAGE_PAGE = "https://claude.ai/settings/usage"
CLAUDE_WINDOW = 5 * 3600                # Claude's usage limits count in windows of 5 hours


@dataclass(frozen=True)
class ClaudeUsage:
    """The tokens of Claude Code's answers since *since* (seconds since the epoch), by kind and by model."""
    since: float
    messages: int = 0
    input: int = 0
    output: int = 0
    cache_write: int = 0
    cache_read: int = 0
    models: tuple[tuple[str, int], ...] = ()     # (model, tokens), the most first

    @property
    def total(self) -> int:
        return self.input + self.output + self.cache_write + self.cache_read


def claude_dir() -> Path:
    """Claude Code's folder: CLAUDE_CONFIG_DIR, else ~/.claude."""
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")


def read_claude_answers(folder: Path, since: float) -> list[tuple[float, str, dict]]:
    """Each answer of Claude since *since* in the transcripts under *folder*/projects (subagents' included), once:
    (time, model, usage). An answer of several parts repeats its usage on every part, so it counts by its ids.
    Only files written since then are read; a line that is not an answer, or not JSON, is skipped."""
    seen: set[tuple[str, str]] = set()
    answers = []
    for path in (folder / "projects").rglob("*.jsonl"):
        try:
            if path.stat().st_mtime < since:
                continue
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            if '"usage"' not in line:
                continue
            try:
                entry = json.loads(line)
                message = entry["message"]
                usage = message["usage"]
                at = datetime.datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00")).timestamp()
            except (ValueError, KeyError, TypeError, AttributeError):
                continue
            key = (str(message.get("id")), str(entry.get("requestId")))
            if entry.get("type") != "assistant" or not isinstance(usage, dict) or at < since or key in seen:
                continue
            seen.add(key)
            answers.append((at, str(message.get("model") or "unknown"), usage))
    return answers


def sum_claude_usage(answers: list[tuple[float, str, dict]], since: float) -> ClaudeUsage:
    def count(usage: dict, name: str) -> int:
        value = usage.get(name)
        return value if isinstance(value, int) else 0

    kinds = {"input": "input_tokens", "output": "output_tokens", "cache_write": "cache_creation_input_tokens",
             "cache_read": "cache_read_input_tokens"}
    totals = dict.fromkeys(kinds, 0)
    models: dict[str, int] = {}
    messages = 0
    for at, model, usage in answers:
        if at < since or model == "<synthetic>":         # Claude Code's own notes, not answers of the model
            continue
        messages += 1
        for kind, name in kinds.items():
            totals[kind] += count(usage, name)
        models[model] = models.get(model, 0) + sum(count(usage, name) for name in kinds.values())
    ranked = tuple(sorted(models.items(), key=lambda m: -m[1]))
    return ClaudeUsage(since, messages, models=ranked, **totals)


def fetch_claude_usage(now: float | None = None, folder: Path | None = None) -> tuple[ClaudeUsage, ClaudeUsage] | None:
    """Claude Code's tokens today (since local midnight) and in the last 5 hours; None without Claude Code here."""
    folder = claude_dir() if folder is None else folder
    if not (folder / "projects").is_dir():
        return None
    now = time.time() if now is None else now
    midnight = datetime.datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    recent = now - CLAUDE_WINDOW
    answers = read_claude_answers(folder, min(midnight, recent))
    return sum_claude_usage(answers, midnight), sum_claude_usage(answers, recent)


def short_count(n: int) -> str:
    """12,345 as 12.3k, 4,567,890 as 4.6M: for a pill."""
    for size, unit in ((1_000_000_000, "B"), (1_000_000, "M"), (1_000, "k")):
        if n >= size:
            return f"{n / size:.1f}{unit}"
    return str(n)




# --- The commands the steps run (bash, in the checkout: command_line.py) --------------------------------------

def pull_command() -> str:
    """Git pull: what was pushed from the other machine, with this checkout's own commits put on top of it (--rebase:
    no merge commit) and its changes not committed yet kept as they are (--autostash)."""
    return "git pull --rebase --autostash"


def commit_command(message: str = DEFAULT_MESSAGE) -> str:
    """Commit: the repository's rules first (tools/check_repo.py, CI's first job), then every change and new file in
    one commit."""
    return f"python3 {RULES_CHECK} && git add -A && git commit -q -m {shlex.quote(message)} && git log -1 --oneline"


# Windows' own programs before Git Bash's: build.ps1 unpacks with tar, and Git Bash's GNU tar takes C:\ for a host
WINDOWS_FIRST = 'PATH="$(cygpath -S):$PATH" '


def checks_command() -> str:
    """draft.ps1 checks: the checks CI runs, here first."""
    return f"{WINDOWS_FIRST}pwsh -NoProfile -File {DRAFT_SCRIPT} checks"


def push_command() -> str:
    """Push: what GitHub has that this checkout lacks first, under its commits; then the checks CI runs, here; then
    git push."""
    return f"{pull_command()} && {checks_command()} && git push origin {BRANCH}"


def draft_command() -> str:
    """Start release: draft.ps1 draft, which builds, writes the notes and makes the release a draft on GitHub."""
    return f"{WINDOWS_FIRST}pwsh -NoProfile -File {DRAFT_SCRIPT} draft"


def publish_command(tag: str) -> str:
    """Publish, after the test passed: the draft becomes the release, and GitHub's Latest, which makes its tag. The
    tag is fetched at once, so the steps see the release published when the command ends."""
    return f"gh release edit {shlex.quote(tag)} --draft=false --latest && git fetch -q --tags origin"


@dataclass(frozen=True)
class GitHubRelease:
    """The release of a tag on GitHub, as gh sees it."""
    draft: bool
    target: str                         # the commit a draft was made on
    url: str


def fetch_release(tag: str, root: Path = CHECKOUT, run=subprocess.run) -> GitHubRelease | None:
    """The release of *tag* on GitHub (a draft too, which only a signed-in gh sees); None when there is none. Raises
    OSError when gh cannot be asked. For a worker thread."""
    try:
        done = run(["gh", "release", "view", tag, "--json", "isDraft,targetCommitish,url"], cwd=root,
                   capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
                   creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except subprocess.TimeoutExpired as exc:
        raise OSError("gh did not answer") from exc
    if done.returncode != 0:
        if "not found" in (done.stderr or "").lower():
            return None
        raise OSError((done.stderr or "gh release view failed").strip())
    data = json.loads(done.stdout or "{}")
    return GitHubRelease(bool(data.get("isDraft")), str(data.get("targetCommitish") or ""), str(data.get("url") or ""))


def behind(root: Path, base: str) -> int:
    """How many commits *base* (GitHub's main, as git last fetched it) has that HEAD lacks. 0 when unknown."""
    out = (git(root, "rev-list", "--count", f"HEAD..{base}") or "0").strip()
    return int(out) if out.isdigit() else 0


def git_state(root: Path, base: str) -> tuple[bool, bool, int]:
    """Whether something is not staged (changed or new), whether something is staged, and how many commits HEAD has
    that *base* (the last push) lacks."""
    status = git(root, "status", "--porcelain") or ""
    lines = [line for line in status.splitlines() if len(line) > 2]
    unstaged = any(line[1] != " " for line in lines)
    staged = any(line[0] not in " ?" for line in lines)
    ahead = (git(root, "rev-list", "--count", f"{base}..HEAD") or "0").strip()
    return unstaged, staged, int(ahead) if ahead.isdigit() else 0


def describe(release: Release) -> list[str]:
    """The release in lines: what dev\\nrt\\run.ps1 --list prints, and the Contents tab shows."""
    if not release.version:
        return [f"{BUILD_SCRIPT} names no $UpstreamVersion or no $Build."]
    tag = (f"{release.tag}, taken: the next release needs $Build {release.build + 1} first" if release.taken
           else f"{release.tag}, new")
    since = (f"{release.commits} commit{'s' if release.commits != 1 else ''} since {release.last_tag}"
             if release.last_tag else "no release yet")
    return [f"version   {release.version}", f"tag       {tag}",
            f"upstream  {release.upstream_tag} at {release.upstream_commit[:12]}", f"last      {since}",
            f"entries   {len(release.entries)} in CHANGELOG since then"]


def main() -> int:
    """dev\\nrt\\run.ps1 --list."""
    for line in describe(load_release(CHECKOUT)):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
