# SPDX-License-Identifier: GPL-3.0-or-later
"""The dependency list (tools/deps.toml) against the files: every pin is the one its file holds, the wiki's table
is the list's, and nothing the workflows, the requirements or the build use is missing from the list. The parts that go over the network (available, newer and known vulnerabilities) are
tested with answers of our own: no test goes over the network."""
import importlib.util
import re
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("check_deps", ROOT / "tools" / "check_deps.py")
check_deps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_deps)
DEPS = check_deps.load()
NAMES = {dep["name"] for dep in DEPS}


def test_every_pin_is_the_one_its_file_holds():
    assert check_deps.check(DEPS) == []


def test_a_pin_that_differs_is_found():
    changed = [dict(dep, pin="14.0.0") if dep["name"] == "MSVC" else dep for dep in DEPS]
    assert check_deps.check(changed) == ["MSVC: build.ps1 holds '14.44.35207', the list says '14.0.0'"]
    gone = [dict(dep, pattern=r"^\$Nothing = '([^']+)'") if dep["name"] == "MSVC" else dep for dep in DEPS]
    assert check_deps.check(gone) == ["MSVC: build.ps1 does not name it anymore"]


def test_the_wikis_table_is_the_lists():
    text = check_deps.PAGE.read_text(encoding="utf-8")
    assert check_deps.page_with(DEPS, text) == text
    for dep in DEPS:
        assert f"| {dep['name']} |" in text


def test_every_action_the_workflows_use_is_listed():
    used = set()
    for workflow in (ROOT / ".github" / "workflows").glob("*.yml"):
        used |= set(re.findall(r"uses: ([\w./-]+)@", workflow.read_text(encoding="utf-8")))
    assert used and used <= NAMES, sorted(used - NAMES)


def test_every_python_package_is_listed():
    lines = (ROOT / "requirements-dev.txt").read_text(encoding="utf-8").splitlines()
    packages = {re.match(r"[A-Za-z0-9_-]+", line).group(0) for line in lines if line and not line.startswith("#")}
    assert packages and packages <= NAMES, sorted(packages - NAMES)


def test_every_pin_of_the_build_is_listed():
    files = {path for dep in DEPS for path in dep.get("files", [])}
    patterns = " ".join(dep.get("pattern", "") for dep in DEPS)
    assert "build.ps1" in files
    for variable in ("Tag", "Msvc", "KitVersion", "FirmwareCommit"):
        assert rf"\${variable} = " in patterns, variable


def test_newest_reads_each_kind_of_source():
    answers = {
        "https://api.github.com/repos/o/r/releases?per_page=1": [{"tag_name": "v2.0.0-tester.1"}],
        "https://api.github.com/repos/o/t/tags?per_page=50": [{"name": "v6.6"}, {"name": "v6.10"}, {"name": "old-1"}],
        "https://pypi.org/pypi/pkg/json": {"info": {"version": "9.8.2"}},
    }
    assert check_deps.newest("releases:o/r", answers.__getitem__) == "v2.0.0-tester.1"
    assert check_deps.newest("tags:o/t", answers.__getitem__) == "v6.10"
    assert check_deps.newest("pypi:pkg", answers.__getitem__) == "9.8.2"


def test_downloads_takes_the_highest_tag_whose_download_answers():
    """LanguageTool tagged v6.7 and v6.8 with no download yet: the newest is v6.6, at the pin, not past it."""
    import urllib.error
    there = {"https://x.org/LT-6.6.zip"}
    asked = []

    def get(address, method=None):
        asked.append(address)
        if address.endswith("tags?per_page=50"):
            return [{"name": "v6.8"}, {"name": "v6.7"}, {"name": "v6.6"}, {"name": "v6.3-branch"}]
        if address in there:
            return True
        raise urllib.error.HTTPError(address, 404, "Not Found", {}, None)
    assert check_deps.newest("downloads:o/t", get, "https://x.org/LT-{pin}.zip") == "v6.6"
    assert asked[1:] == ["https://x.org/LT-6.8.zip", "https://x.org/LT-6.7.zip", "https://x.org/LT-6.6.zip"]
    assert check_deps.verdict("6.6", "v6.6") == "at the pin"
    there.clear()
    assert check_deps.newest("downloads:o/t", get, "https://x.org/LT-{pin}.zip") is None


def test_the_network_failing_on_a_download_is_no_answer():
    def get(address, method=None):
        if method == "HEAD":
            raise OSError("no network")
        return [{"name": "v6.8"}]
    deps = [{"name": "LT", "pin": "6.6", "newer": "downloads:o/t", "address": "https://x.org/LT-{pin}.zip"}]
    assert check_deps.newer(deps, get) == ["  LT: no answer (no network)"]


def test_verdict_says_what_a_newest_version_means():
    assert check_deps.verdict("6.6", "v6.6") == "at the pin"
    assert check_deps.verdict("6.6", "v6.7").startswith("MOVED PAST THE PIN")
    assert check_deps.verdict("v0.7.216.115-tester.39v3", "v0.7.216.115-tester.39v3") == "at the pin"
    assert check_deps.verdict("v0.7.216.115-tester.39v3", "v0.7.216.115-tester.40").startswith("MOVED PAST THE PIN")
    assert check_deps.verdict("v7", "v7.2.1") == "at the pin"
    assert check_deps.verdict("v7", "v8.0.0").startswith("MOVED PAST THE PIN")
    assert check_deps.verdict("any", "9.8.2") == "newest is 9.8.2, and the project takes it"
    assert check_deps.verdict(">=1.6,<2", "1.6.1") == "newest is 1.6.1, inside the pin >=1.6,<2"
    assert check_deps.verdict(">=1.6,<2", "2.0.1") == "newest is 2.0.1, which the pin >=1.6,<2 keeps out"


def test_no_answer_does_not_stop_the_others():
    def get(address, method=None):
        if "pypi" in address:
            raise OSError("no network")
        return [{"tag_name": "v7.0.0", "name": "v6.6"}]
    lines = check_deps.newer(DEPS, get)
    assert any("no answer (no network)" in line for line in lines)
    assert "  actions/checkout: at the pin" in lines


def test_available_says_what_is_there_and_what_is_missing():
    deps = [{"name": "git", "pin": "any", "have": "command:git"},
            {"name": "tar", "pin": "any", "have": "command:tar"},
            {"name": "podman", "pin": "any", "have": "podman"},
            {"name": "mkdocs", "pin": "any", "have": "venv:mkdocs"},
            {"name": "pytest", "pin": "any", "have": "venv:pytest"},
            {"name": "MSVC", "pin": "14", "have": "build"},
            {"name": "zip", "pin": "6.6", "address": "https://example.org/LT-{pin}.zip"},
            {"name": "gone", "pin": "1", "address": "https://example.org/gone-{pin}"}]
    asked = []

    def get(address, method=None, accept=None):
        asked.append((address, method))
        if "gone" in address:
            raise OSError("404")
        return True

    class Ran:
        returncode = 0

    lines, problems = check_deps.available(
        deps, get=get, packages={"mkdocs": "1.6.1"}, build=(False, "build.ps1 -Check: MSVC 14  not installed"),
        which=lambda name: "x" if name in ("git", "wsl") else None, runner=lambda command: Ran())
    assert lines == ["  git: on this computer",
                     "  tar: MISSING: not on this computer",
                     "  podman: in WSL",
                     "  mkdocs: 1.6.1 in the venv",
                     "  pytest: MISSING: not in the venv",
                     "  MSVC: MISSING: build.ps1 -Check: MSVC 14  not installed",
                     "  zip: its download address answers",
                     "  gone: NO ANSWER from https://example.org/gone-1 (404)"]
    assert problems == 4
    assert asked == [("https://example.org/LT-6.6.zip", "HEAD"), ("https://example.org/gone-1", "HEAD")]


def test_available_without_a_venv_says_so():
    lines, problems = check_deps.available([{"name": "mkdocs", "pin": "any", "have": "venv:mkdocs"}], packages=None)
    assert lines == ["  mkdocs: MISSING: the project has no venv: see requirements-dev.txt"] and problems == 1


def test_no_line_of_available_holds_a_path():
    """A path can hold the user's name, and the checker's output is shown and shared."""
    lines, _ = check_deps.available([{"name": "git", "pin": "any", "have": "command:git"}],
                                    which=lambda name: r"C:\Users\Someone\git.exe")
    assert lines == ["  git: on this computer"]


def test_every_dependency_with_a_venv_package_is_asked_about_cves():
    for dep in DEPS:
        if dep.get("have", "").startswith("venv:"):
            assert dep.get("cve") == "PyPI:" + dep["have"].partition(":")[2], dep["name"]
        if dep["name"].startswith("actions/"):
            assert dep.get("cve") == "GitHub Actions:" + dep["name"], dep["name"]


def test_cve_asks_about_the_versions_in_use_and_reports_what_is_found():
    deps = [{"name": "mkdocs", "pin": ">=1.6,<2", "cve": "PyPI:mkdocs"},
            {"name": "pytest", "pin": "any", "cve": "PyPI:pytest"},
            {"name": "LanguageTool", "pin": "6.6", "cve": "Maven:org.languagetool:languagetool-core"},
            {"name": "actions/checkout", "pin": "v7", "newer": "releases:actions/checkout",
             "cve": "GitHub Actions:actions/checkout"},
            {"name": "actions/old", "pin": "v1", "newer": "releases:actions/old", "cve": "GitHub Actions:actions/old"}]
    sent = []

    def get(address, body=None, method=None, accept=None):
        if address.endswith("actions/checkout/releases?per_page=1"):
            return [{"tag_name": "v7.2.1"}]
        if address.endswith("actions/old/releases?per_page=1"):
            return [{"tag_name": "v3.0.0"}]
        if address.endswith("/v1/querybatch"):
            sent.extend((q["package"]["ecosystem"], q["package"]["name"], q["version"]) for q in body["queries"])
            return {"results": [{}, {}, {}, {"vulns": [{"id": "GHSA-aaaa"}]}]}
        if address.endswith("/v1/vulns/GHSA-aaaa"):
            return {"aliases": ["CVE-2026-0001", "PYSEC-1"], "summary": "A hole"}
        raise AssertionError(address)

    lines, found = check_deps.cve(deps, {"mkdocs": "1.6.1", "jinja2": "3.1.6"}, get)
    assert sent == [("PyPI", "mkdocs", "1.6.1"), ("Maven", "org.languagetool:languagetool-core", "6.6"),
                    ("GitHub Actions", "actions/checkout", "7.2.1"), ("PyPI", "jinja2", "3.1.6")]
    assert lines == ["  pytest: not in the venv, so no version to ask about",
                     "  actions/old: the newest release is past the pin, so its version is not known",
                     "  FOUND in jinja2 (in the venv) 3.1.6: GHSA-aaaa, CVE-2026-0001: A hole",
                     "  4 versions asked about, 1 vulnerabilities reported"]
    assert found == 1


def test_cve_without_an_answer_counts_as_wrong():
    def get(address, body=None, method=None, accept=None):
        raise OSError("no network")
    lines, found = check_deps.cve([{"name": "x", "pin": "1", "cve": "Maven:x"}], None, get)
    assert lines == ["  no answer from OSV.dev (no network)"] and found == 1


def upstream_answers(files, tag="v0.7.216.116-tester.40"):
    def get(address, body=None, method=None, accept=None):
        if "/releases?per_page=1" in address:
            return [{"tag_name": tag, "published_at": "2026-12-11T08:00:00Z"}]
        if "/commits/" in address:
            return {"sha": "a" * 40}
        if "/compare/" in address:
            assert f"{check_deps.build_value('Commit')}...{'a' * 40}" in address
            return {"total_commits": 7, "files": [{"filename": name} for name in files]}
        raise AssertionError(address)
    return get


def test_upstream_at_the_pin_gives_no_notice():
    pin = next(dep["pin"] for dep in DEPS if dep["name"] == "amdgpu-wddm")
    lines, report = check_deps.upstream(DEPS, upstream_answers([], tag=pin), patches=None)
    assert lines == [f"  amdgpu-wddm: at the pin {pin}, nothing changed"] and report is None


def test_upstream_that_moved_says_what_changed():
    patched = sorted(check_deps.patched_files())
    assert patched and all(name.startswith("driver/") for name in patched)
    files = ["README.md", "driver/kmd/device.c", "driver/umd/x.c", patched[0], "tools/firmware/cyan_skillfish2.json"]
    lines, report = check_deps.upstream(DEPS, upstream_answers(files), patches=lambda commit: (True, "every patch still applies"))
    assert lines[0] == "  amdgpu-wddm: UPSTREAM MOVED"
    text = "\n".join(lines)
    assert "to v0.7.216.116-tester.40, published 2026-12-11" in text
    assert "7 commits, 5 files changed" in text
    assert "3 changed files in upstream's driver/" in text
    assert f"1 changed files that our patches change too: {patched[0]}" in text
    assert "the firmware's list: changed" in text
    assert "The driver's source changed. The pin can move after a look at what changed." in text
    assert report.split("\n")[0] == "Upstream moved to v0.7.216.116-tester.40"
    assert "/releases/tag/v0.7.216.116-tester.40" in report


def test_upstream_without_a_change_to_the_driver_keeps_the_pin():
    lines, _ = check_deps.upstream(DEPS, upstream_answers(["docs/x.md"]), patches=lambda commit: (True, "x"))
    assert lines[-1] == "    The driver's source did not change. By the project's rule the pin stays."


def test_upstream_with_patches_that_fail_says_they_need_work():
    lines, _ = check_deps.upstream(DEPS, upstream_answers(["driver/kmd/a.c"]),
                                   patches=lambda commit: (False, "0001-no-safeguards.patch does not apply anymore"))
    assert "    our patches on the new release: 0001-no-safeguards.patch does not apply anymore" in lines
    assert lines[-1] == "    The driver's source changed, and our patches need work before the pin can move."


def test_only_a_patch_that_fails_counts_as_not_applying(monkeypatch):
    monkeypatch.setattr(check_deps.shutil, "which", lambda name: name)

    def tried(code, stdout="", stderr=""):
        return check_deps.try_patches("0" * 40, lambda command: SimpleNamespace(returncode=code, stdout=stdout, stderr=stderr))

    assert tried(0) == (True, "every patch still applies")
    assert tried(1, stderr="\x1b[31;1m0001-no-safeguards.patch does not apply to commit 0\x1b[0m") \
        == (False, "0001-no-safeguards.patch does not apply anymore")
    assert tried(1, stderr="tar: Cannot connect to C: resolve failed\nunpacking x.zip failed (128)") \
        == (None, "not known: build.ps1 stopped before it could tell")


def test_a_tag_that_is_not_plain_never_reaches_a_title():
    lines, report = check_deps.upstream(DEPS, upstream_answers([], tag='v1"; rm -rf / #'), patches=None)
    assert report is None and "a tag this check does not take" in lines[0]


def test_the_upstream_workflow_opens_one_issue_per_release():
    text = (ROOT / ".github" / "workflows" / "upstream.yml").read_text(encoding="utf-8")
    assert "schedule:" in text and "issues: write" in text and "contents: read" in text
    assert 'tools/check_deps.py --upstream --report "$RUNNER_TEMP/upstream-notice.md"' in text
    assert "--state all" in text and "gh issue create" in text
    assert "${{ github.event" not in text
