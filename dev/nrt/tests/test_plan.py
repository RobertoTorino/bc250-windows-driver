# SPDX-License-Identifier: GPL-3.0-or-later
"""What a release of the driver is, read from build.ps1, the tags and the CHANGELOG, and the commands the steps run."""

from __future__ import annotations

import datetime
import re

from conftest import git

from gpu_driver_release_tool import plan


def test_the_version_is_upstreams_four_numbers_with_our_label(checkout):
    assert plan.build_value(checkout, "Build") == "1"
    assert plan.build_value(checkout, "Tag") == "v0.7.216.117-tester.39v5"
    assert plan.driver_version(checkout) == "0.7.216.117-bc250.1"


def test_without_a_build_there_is_no_version(tmp_path):
    (tmp_path / "build.ps1").write_text("$UpstreamVersion = '0.7.216.117-tester.39v5'\n", encoding="utf-8")
    assert plan.driver_version(tmp_path) == ""
    assert plan.describe(plan.load_release(tmp_path)) == ["build.ps1 names no $UpstreamVersion or no $Build."]


def test_a_first_release_holds_every_entry(checkout):
    release = plan.load_release(checkout)
    assert (release.tag, release.last_tag, release.taken, release.something) == \
        ("v0.7.216.117-bc250.1", None, False, True)
    assert release.entries == ["Changelog: 14-12-2026 10:00:00\n\nAdded. The first thing."]
    assert release.upstream_tag == "v0.7.216.117-tester.39v5"


def test_after_a_release_the_tag_is_taken_and_only_new_entries_count(checkout):
    git(checkout, "tag", "v0.7.216.117-bc250.1")
    release = plan.load_release(checkout)
    assert (release.last_tag, release.taken, release.commits, release.something) == \
        ("v0.7.216.117-bc250.1", True, 0, False)
    log = checkout / "CHANGELOG"
    log.write_bytes(b"Changelog: 15-12-2026 10:00:00\n\nFixed. A second thing.\n\n" + log.read_bytes())
    git(checkout, "commit", "-q", "-am", "see changelog")
    release = plan.load_release(checkout)
    assert (release.commits, release.something, release.next_version) == (1, True, "0.7.216.117-bc250.2")
    assert release.entries == ["Changelog: 15-12-2026 10:00:00\n\nFixed. A second thing."]


def test_the_local_checks_cover_every_job_of_ci():
    script = (plan.CHECKOUT / plan.DRAFT_SCRIPT).read_text(encoding="utf-8")
    ci = (plan.CHECKOUT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
    here = {"rules": "check_repo.py", "tests": "'pytest'", "scripts": "check-scripts.ps1", "patches": "-PatchesOnly",
            "wiki": "'mkdocs', 'build', '--strict'"}
    jobs = re.findall(r"(?m)^  ([a-z]+):$", ci.partition("\njobs:\n")[2])
    assert jobs == list(here)
    for job, command in here.items():
        assert command in script, job


def test_tags_sort_by_their_numbers(checkout):
    for build in (2, 10, 9):
        git(checkout, "tag", f"v0.7.216.117-bc250.{build}")
    git(checkout, "tag", "not-a-release")
    assert plan.release_tags(checkout)[-1] == "v0.7.216.117-bc250.10"
    assert "not-a-release" not in plan.release_tags(checkout)


def test_the_next_build_is_written_with_its_entry(checkout):
    release = plan.load_release(checkout)
    when = datetime.datetime(2026, 12, 15, 1, 0, tzinfo=datetime.timezone.utc)
    written = plan.next_build(checkout, release, when)
    assert [p.name for p in written] == ["build.ps1", "CHANGELOG"]
    assert plan.build_value(checkout, "Build") == "2"
    text = (checkout / "CHANGELOG").read_bytes().decode()
    assert text.startswith("Changelog: 15-12-2026 02:00:00\n\nAdded. Build 2 of the pin")
    assert "\r" not in text and "v0.7.216.117-bc250.2" in text


def test_amsterdam_time_follows_summer_time():
    winter = datetime.datetime(2026, 12, 15, 12, 0, tzinfo=datetime.timezone.utc)
    summer = datetime.datetime(2026, 7, 1, 12, 0, tzinfo=datetime.timezone.utc)
    assert plan.amsterdam_now(winter).hour == 13
    assert plan.amsterdam_now(summer).hour == 14


def test_the_repository_comes_from_the_remote(checkout, monkeypatch):
    monkeypatch.setattr(plan, "_slug", None)
    git(checkout, "remote", "set-url", "origin", "https://github.com/someone/bc250-windows-driver.git")
    assert plan.repo_slug(checkout) == "someone/bc250-windows-driver"
    assert plan.release_page("v1") == "https://github.com/someone/bc250-windows-driver/releases/tag/v1"
    monkeypatch.setattr(plan, "_slug", None)


def test_the_steps_commands():
    assert plan.pull_command() == "git pull --rebase --autostash"
    assert plan.commit_command().startswith("python3 tools/check_repo.py && git add -A && git commit -q -m ")
    windows_first = 'PATH="$(cygpath -S):$PATH" '
    assert plan.push_command() == ("git pull --rebase --autostash && " + windows_first + "pwsh -NoProfile -File "
                                   "dev/nrt/draft.ps1 checks && git push origin main")
    assert plan.draft_command() == windows_first + "pwsh -NoProfile -File dev/nrt/draft.ps1 draft"
    assert plan.publish_command("v1") == "gh release edit v1 --draft=false --latest && git fetch -q --tags origin"


def test_the_release_on_github_is_read_with_gh():
    class Done:
        def __init__(self, code, out="", err=""):
            self.returncode, self.stdout, self.stderr = code, out, err

    found = plan.fetch_release("v1", run=lambda *a, **k: Done(
        0, '{"isDraft": true, "targetCommitish": "abc", "url": "https://github.com/o/r/releases/tag/untagged-1"}'))
    assert found == plan.GitHubRelease(True, "abc", "https://github.com/o/r/releases/tag/untagged-1")
    assert plan.fetch_release("v1", run=lambda *a, **k: Done(1, err="release not found")) is None


def test_the_state_of_the_checkout(checkout):
    assert plan.git_state(checkout, "origin/main") == (False, False, 0)
    (checkout / "new.txt").write_text("x", encoding="utf-8")
    assert plan.git_state(checkout, "origin/main")[0]
    git(checkout, "add", "-A")
    git(checkout, "commit", "-q", "-m", "see changelog")
    assert plan.git_state(checkout, "origin/main") == (False, False, 1)
    assert plan.behind(checkout, "origin/main") == 0


def test_list_prints_the_release(capsys, checkout, monkeypatch):
    monkeypatch.setattr(plan, "CHECKOUT", checkout)
    assert plan.main() == 0
    out = capsys.readouterr().out
    assert "version   0.7.216.117-bc250.1" in out and "tag       v0.7.216.117-bc250.1, new" in out
