# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""The release script: everything it writes goes through one function, which a dry run turns into a line of text,
and every write comes after a question."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TEXT = (ROOT / "tools" / "release.ps1").read_text(encoding="utf-8")
WRITES = re.compile(r"\bgit'? @?\(?'?(add|commit|push|tag -a|tag', '-a)|'git' @\('(add|commit|push|tag)'|"
                    r"'gh' @\('(release|api', '-X|repo', 'edit)")


def code_lines():
    return [line for line in TEXT.split("\n") if not line.lstrip().startswith("#")]


def test_every_write_goes_through_invoke_write():
    writes = [line.strip() for line in code_lines() if WRITES.search(line)]
    assert len(writes) == 8, writes
    for line in writes:
        assert re.search(r"(^|\{ )Invoke-Write ", line), line
    for line in code_lines():
        assert not re.search(r"&\s*(git|gh)\s+(add|commit|push|tag\s+-a|release\s+create|api\s+-X|repo\s+edit)", line), line


def test_a_dry_run_runs_no_write():
    body = TEXT[TEXT.index("function Invoke-Write"):TEXT.index("function Get-BuildValue")]
    assert body.index("if ($DryRun)") < body.index("& $File @Arguments")
    assert 'return }' in body[body.index("if ($DryRun)"):body.index("& $File @Arguments")]


def test_every_write_comes_after_a_question():
    for action, start in (("push", "if ($Action -eq 'push')"), ("release", "# release\n")):
        part = TEXT[TEXT.index(start):]
        assert part.index("Confirm-Step") < part.index("Invoke-Write"), action


def test_the_release_stops_before_the_tag_when_a_check_fails():
    part = TEXT[TEXT.index("# release\n"):]
    assert part.index("Stop-Here 'nothing was tagged.'") < part.index("Invoke-Write 'git' @('tag'")
    for reason in ("not committed", "on GitHub is not this commit", "exists already", "not success"):
        assert reason in part, reason


def test_the_notes_carry_both_required_notice_lines():
    assert "$notices.Count -ne 2" in TEXT and "$notices[0]" in TEXT and "$notices[1]" in TEXT


def test_the_menu_starts_both_steps():
    menu = (ROOT / "build.ps1").read_text(encoding="utf-8")
    assert "tools\\release.ps1') $(if ($answer -eq '8') { 'push' } else { 'release' })" in menu


def test_the_commit_message_is_never_typed():
    part = TEXT[TEXT.index("if ($Action -eq 'push')"):TEXT.index("# release\n")]
    assert "$message = 'see changelog'" in part
    assert "Invoke-Write 'git' @('commit', '-m', $message)" in part
    assert part.count("Read-Host") == 0


def test_the_wikis_address_is_the_one_mkdocs_names_and_goes_into_about_website():
    assert "'gh' @('repo', 'edit', $repo, '--homepage', $wiki)" in TEXT
    assert r"'(?m)^site_url:\s*(\S+)'" in TEXT
    config = (ROOT / "mkdocs.yml").read_text(encoding="utf-8")
    assert "site_url: https://robertotorino.github.io/bc250-windows-driver/" in config
