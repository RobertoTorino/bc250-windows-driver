# SPDX-License-Identifier: GPL-3.0-or-later
"""The steps of a release of the driver, in their order, and where each one stands. No Qt here; the page is
release_page.py.

The steps are Nexus Release Tool's: Git pull, Commit, Push, CI passes, Start release, the test and Publish. After
Commit the tool goes on by itself: Push follows the commit, and Start release follows when CI passes. Start release
runs draft.ps1 draft, which builds and makes the release a draft on GitHub. The tool then stops at the test, which
you do on the BC-250 with install.ps1. Publish makes the draft the release, and GitHub makes its tag. Not OK
leaves it a draft: the fix goes through Commit again, and the next Start release replaces the draft.

When the version's tag exists, Commit first writes the next build ($Build one higher in build.ps1, with its
CHANGELOG entry), so the next release has a tag of its own."""

from __future__ import annotations

import re
from dataclasses import dataclass

from . import plan as rp

CI_WORKFLOW = "ci.yml"
_RUN_ID = re.compile(r"/actions/runs/(\d+)")

STEPS = (
    ("pull", "Get up to date", "Bring in what was pushed from the other machine."),
    ("commit", "Commit your changes", "Everything changed here, in one commit, after the repository's rules."),
    ("push", "Push them", "Sends your commits to GitHub. First, what GitHub has that this checkout lacks comes in "
                          "under them (git pull --rebase). Then the checks CI runs run here (draft.ps1 checks)."),
    ("ci", "CI passes", "GitHub's CI on that commit. Nothing to press. Wait until it passes."),
    ("start", "Start release", "Starts by itself when CI passes while this window is open. It builds, writes the "
                               "notes and makes the release a draft on GitHub (draft.ps1 draft)."),
    ("test", "Test", "Test the draft's build on the BC-250 with install.ps1. Then Publish, or Not "
                     "OK."),
    ("publish", "Publish", "The test passed: publish the draft. GitHub makes its tag. Not OK leaves it a draft."),
)
KEYS = tuple(key for key, _title, _what in STEPS)


@dataclass
class Facts:
    """What the steps are read from: the checkout and the runs the window's header fetched."""
    behind: int = 0                     # commits on the last push that HEAD lacks
    dirty: bool = False                 # changes not committed
    ahead: int = 0                      # commits not pushed
    ci: str = "none"                    # CI on HEAD: none, building, passed, failed; unknown without GitHub
    something: bool = False             # something to release: a commit since the last release, or none yet
    taken: bool = False                 # the version's tag exists: the release is out
    draft: bool = False                 # a draft of the version waits on GitHub, made on HEAD
    rejected: bool = False              # the test of that draft failed (Not OK)
    push_failed: str = ""               # the last Push of these commits ended badly: why (push_failure)


_PASSED = re.compile(r"^\s+passed: (.+)$", re.M)
_STOPPED = re.compile(r"^STOPPED: (.+)$", re.M)
# git push: GitHub turned the push down ("! [remote rejected] main -> main (reason"), or its servers failed
_REMOTE_REJECTED = re.compile(r"^\s*! \[remote rejected\] \S+ -> \S+ \(([^)\n]*)", re.M)
_GITHUB_FAULT = re.compile(r"^(?:remote: .*fatal error|error: RPC failed; HTTP 5\d\d"
                           r"|fatal: unable to access .*error: 5\d\d)", re.M | re.I)


@dataclass(frozen=True)
class LocalChecks:
    """Where draft.ps1 checks stands, read from its output so far (the Push step runs it before git push)."""
    passed: tuple[str, ...] = ()        # the checks that passed, by name
    stopped: str = ""                   # why it stopped: a check failed
    started: bool = False

    def line(self) -> str:
        """In words, for the Push step and the ticker."""
        if self.stopped:
            return f"The checks here, before the push: {self.stopped}"
        last = f"; the last one passed: {self.passed[-1]}" if self.passed else ""
        return f"The checks here, before the push: {len(self.passed)} passed{last}."


def local_checks(output: str) -> LocalChecks:
    """draft.ps1 checks' progress in *output* (the Push command's output so far)."""
    stopped = _STOPPED.search(output)
    return LocalChecks(tuple(_PASSED.findall(output)), stopped[1].strip() if stopped else "",
                       "local checks" in output)


def push_failure(output: str, code: int | None) -> str:
    """Why the Push command ended badly, for its step; "" when it went well. *code*: its exit code, None when it was
    stopped."""
    if code == 0:
        return ""
    if code is None or code == 130:
        return "The push was stopped, so nothing was pushed. Push again."
    stopped = local_checks(output).stopped
    if stopped:
        return (f"A check failed here, so nothing was pushed: {stopped} Its output is on the Commands tab. Fix it, "
                "then Commit and Push.")
    rejected = _REMOTE_REJECTED.search(output)
    if _GITHUB_FAULT.search(output) or (rejected and "fatal error" in rejected[1]):
        return ("GitHub's servers failed during the push, so nothing was pushed. The fault is GitHub's, not your "
                "code's. Wait a few minutes, then Push again.")
    if rejected:
        return (f"GitHub refused the push, so nothing was pushed. GitHub's reason is \"{rejected[1].strip()}\". "
                "The Commands tab says more.")
    return f"The push ended with exit code {code}, so nothing was pushed. The Commands tab says why. Then Push again."


def run_id(run: rp.BuildRun) -> str:
    found = _RUN_ID.search(run.url)
    return found[1] if found else ""


def ci_runs(runs: list[rp.BuildRun], sha: str) -> list[rp.BuildRun]:
    """The CI runs on *sha* (ci.yml) that the release waits for."""
    return [r for r in runs if r.sha == sha and (r.file == CI_WORKFLOW or r.workflow == "CI")]


def ci_state(runs: list[rp.BuildRun], sha: str) -> str:
    """CI on *sha*: building while one runs, passed when every one passed, failed when one failed; none before GitHub
    has one."""
    found = ci_runs(runs, sha)
    if not found:
        return "none"
    if any(not r.done for r in found):
        return "building"
    return "passed" if all(r.passed for r in found) else "failed"


def failed_ci(runs: list[rp.BuildRun], sha: str) -> list[rp.BuildRun]:
    """The CI runs on *sha* that ended badly: what Run CI again starts again."""
    return [r for r in ci_runs(runs, sha) if r.done and not r.passed]


def failed_runs(runs: list[rp.BuildRun]) -> list[rp.BuildRun]:
    """The runs of *runs* that ended badly, not counting one canceled for a later run of its workflow: what the
    ticker's Run again starts again."""
    return [r for r in runs if r.done and not r.passed and not rp.superseded(r, runs)]


def not_asked(runs: list[rp.BuildRun], asked: set[tuple[str, int]]) -> list[rp.BuildRun]:
    """The failed *runs* no Run again was pressed for: *asked* holds each run's (url, attempt). Until GitHub shows the
    next attempt, the run still reads as failed, and a second press would fail."""
    return [r for r in runs if (r.url, r.attempt) not in asked]


def rerun_ci_command(runs: list[rp.BuildRun]) -> str:
    """Each failed run's failed jobs started again (gh run rerun --failed), on the same commit."""
    return " && ".join(f"gh run rerun {run_id(r)} --failed" for r in runs)


def pushed_elsewhere(root, runs: list[rp.BuildRun]) -> rp.BuildRun | None:
    """GitHub's newest run on main when its commit is not in this checkout: a push git has not fetched yet."""
    pushed = next((r for r in runs if r.ref == rp.BRANCH), None)
    if pushed is None or not pushed.sha or rp.git(root, "cat-file", "-e", f"{pushed.sha}^{{commit}}") is not None:
        return None
    return pushed


def current_step(facts: Facts) -> str:
    """The step to do now, its key in STEPS; "" when there is nothing to do."""
    if facts.behind:
        return "pull"
    if facts.dirty:
        return "commit"
    if facts.ahead:
        return "push"
    if facts.ci in ("none", "building", "failed"):
        return "ci"
    if facts.taken:
        return ""                           # out: nothing to do until the next change
    if facts.draft:
        return "test"
    return "start" if facts.something else ""


def step_states(facts: Facts) -> dict[str, str]:
    """Each step's state: done, now, failed (the step to do now, which went wrong) or later."""
    now = current_step(facts)
    if not now:
        return {key: "done" for key in KEYS}
    at = KEYS.index(now)
    states = {key: "done" if i < at else "later" for i, key in enumerate(KEYS)}
    states[now] = "failed" if (now == "ci" and facts.ci == "failed") or (now == "push" and facts.push_failed) \
        or (now == "test" and facts.rejected) else "now"
    if now == "test" and not facts.rejected:
        states["publish"] = "now"           # the test is yours: Publish or Not OK once it is done
    return states


def autostart(facts: Facts, waited: str, head: str) -> bool:
    """Whether Start release starts by itself now: the step to do is Start, and this window saw CI as the step to do
    on HEAD (*waited*) before, that is, it saw CI pass. A window opened on a commit whose CI passed earlier starts
    nothing by itself."""
    return bool(head) and waited == head and current_step(facts) == "start"


def dirty_paths(root) -> list[str]:
    """The files the Commit step commits: changed ones and new ones."""
    changed = (rp.git(root, "diff", "--name-only", "HEAD") or "").splitlines()
    new = (rp.git(root, "ls-files", "--others", "--exclude-standard") or "").splitlines()
    return [p for p in changed + new if p.strip()]


def ready(root, base: str) -> list[str]:
    """Why Start release cannot go yet ([] when it can): the working tree must be clean and HEAD what was pushed
    last. draft.ps1 checks this too."""
    dirty = rp.git(root, "status", "--porcelain")
    if dirty is None:
        return ["This folder is not a git checkout."]
    reasons = []
    if dirty.strip():
        reasons.append("The working tree has changes. Commit and push them first.")
    head = (rp.git(root, "rev-parse", "HEAD") or "").strip()
    pushed = (rp.git(root, "rev-parse", "--verify", "-q", base) or "").strip()
    if not pushed:
        reasons.append(f"No {base} here. Run git fetch first.")
    elif head != pushed:
        reasons.append("HEAD is not what was pushed last. Pull or push first.")
    return reasons
