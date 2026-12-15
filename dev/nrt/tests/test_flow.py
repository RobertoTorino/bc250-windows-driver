# SPDX-License-Identifier: GPL-3.0-or-later
"""The steps in their order, and how a Push that went wrong is told."""

from __future__ import annotations

from gpu_driver_release_tool import flow, plan


def run(sha="abc", done=True, conclusion="success", file="ci.yml", workflow="CI", url="https://github.com/o/r/actions/runs/42"):
    return plan.BuildRun(workflow=workflow, title="t", sha=sha, status="completed" if done else "in_progress",
                         conclusion=conclusion if done else "", url=url, ref="main", file=file)


def test_the_steps_go_in_their_order():
    assert flow.current_step(flow.Facts(behind=1, dirty=True, ahead=1)) == "pull"
    assert flow.current_step(flow.Facts(dirty=True, ahead=1)) == "commit"
    assert flow.current_step(flow.Facts(ahead=1)) == "push"
    assert flow.current_step(flow.Facts(ci="building", something=True)) == "ci"
    assert flow.current_step(flow.Facts(ci="passed", something=True)) == "start"
    assert flow.current_step(flow.Facts(ci="passed")) == ""
    assert flow.current_step(flow.Facts(ci="passed", something=True, draft=True)) == "test"
    assert flow.current_step(flow.Facts(ci="passed", something=True, taken=True)) == ""


def test_each_step_has_its_state():
    states = flow.step_states(flow.Facts(ci="failed", something=True))
    assert states == {"pull": "done", "commit": "done", "push": "done", "ci": "failed", "start": "later",
                      "test": "later", "publish": "later"}
    states = flow.step_states(flow.Facts(ci="passed", something=True, draft=True))
    assert (states["start"], states["test"], states["publish"]) == ("done", "now", "now")
    rejected = flow.step_states(flow.Facts(ci="passed", something=True, draft=True, rejected=True))
    assert (rejected["test"], rejected["publish"]) == ("failed", "later")


def test_start_follows_ci_only_when_this_window_saw_it_pass():
    facts = flow.Facts(ci="passed", something=True)
    assert flow.autostart(facts, "abc", "abc")
    assert not flow.autostart(facts, "", "abc")
    assert not flow.autostart(flow.Facts(ci="passed", something=True, draft=True), "abc", "abc")
    assert flow.step_states(flow.Facts(ahead=1, push_failed="why"))["push"] == "failed"
    assert set(flow.step_states(flow.Facts(ci="passed")).values()) == {"done"}


def test_ci_on_a_commit():
    assert flow.ci_state([], "abc") == "none"
    assert flow.ci_state([run(done=False)], "abc") == "building"
    assert flow.ci_state([run(), run(file="docs.yml", workflow="Wiki", conclusion="failure")], "abc") == "passed"
    failed = run(conclusion="failure")
    assert flow.ci_state([failed], "abc") == "failed"
    assert flow.failed_ci([failed], "abc") == [failed]
    assert flow.rerun_ci_command([failed]) == "gh run rerun 42 --failed"
    assert flow.not_asked([failed], {(failed.url, failed.attempt)}) == []


def test_the_local_checks_are_read_from_their_output():
    output = "local checks\n  passed: the rules\n  passed: the tests\n"
    progress = flow.local_checks(output)
    assert progress.started and progress.passed == ("the rules", "the tests")
    assert "2 passed" in progress.line()
    stopped = flow.local_checks(output + "STOPPED: the check of the patches failed. Nothing was committed.\n")
    assert stopped.stopped.startswith("the check of the patches failed")


def test_why_a_push_failed():
    assert flow.push_failure("", 0) == ""
    assert "stopped" in flow.push_failure("", None)
    assert "A check failed here" in flow.push_failure("local checks\nSTOPPED: the check of the rules failed.\n", 2)
    assert "GitHub refused" in flow.push_failure(" ! [remote rejected] main -> main (protected branch)\n", 1)
    assert "GitHub's servers failed" in flow.push_failure("error: RPC failed; HTTP 500 curl 22\n", 1)
    assert "exit code 1" in flow.push_failure("", 1)


def test_start_waits_for_a_clean_pushed_checkout(checkout):
    assert flow.ready(checkout, "origin/main") == []
    (checkout / "new.txt").write_text("x", encoding="utf-8")
    assert flow.ready(checkout, "origin/main")[0].startswith("The working tree has changes")
    assert flow.dirty_paths(checkout) == ["new.txt"]
