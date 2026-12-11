# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""The license: its text is in the repository, every text file opens with its SPDX line, upstream's two Required
Notice lines travel with the files that must carry them, and nothing names another license for the project."""
import importlib.util
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("check_repo", ROOT / "tools" / "check_repo.py")
check_repo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_repo)
NAME = "PolyForm Noncommercial License 1.0.0"
ADDRESS = "https://polyformproject.org/licenses/noncommercial/1.0.0"


def test_the_license_text_is_in_the_repository():
    text = (ROOT / "LICENSE.md").read_text(encoding="utf-8")
    assert text.startswith(f"# {NAME}\n")
    assert f"<{ADDRESS}>" in text
    for heading in ("Acceptance", "Copyright License", "Distribution License", "Notices", "Noncommercial Purposes",
                    "No Liability"):
        assert f"## {heading}\n" in text, heading


def test_the_rules_check_finds_nothing(capsys):
    """tools/check_repo.py: the SPDX line, the line endings, the notices and no key or firmware among the files."""
    assert check_repo.main() == 0, capsys.readouterr().out


def test_every_file_names_the_same_license():
    other = re.compile(r"SPDX-License-Identifier:\s*(\S+)")
    for name in check_repo.files():
        data = (ROOT / name).read_bytes()
        if b"\0" in data or name == "tools/tests/test_license.py":
            continue
        for found in other.findall(data.decode("utf-8", "replace")):
            assert found.rstrip("`'\",.") == "PolyForm-Noncommercial-1.0.0", f"{name}: {found}"


def test_the_readme_and_the_home_page_name_the_license_and_carry_the_notices():
    for name in ("README.md", "docs/index.md"):
        text = (ROOT / name).read_text(encoding="utf-8")
        assert NAME in text, name
        for notice in check_repo.NOTICES:
            assert notice in text, name


def test_the_notices_are_upstreams_own_words():
    first, second = check_repo.NOTICES
    assert first.startswith("Required Notice: Copyright (c) 2026 D-Ogi.") and ADDRESS in first
    assert second.startswith("Required Notice: Unofficial community project")
    assert second.endswith("A binary obtained anywhere else does not come from this project.")


def test_a_patch_carries_the_spdx_line_and_both_notices():
    patches = sorted((ROOT / "patches").glob("*.patch"))
    assert patches
    for patch in patches:
        text = patch.read_bytes().decode("utf-8").replace("\r", "")
        assert text.startswith(check_repo.SPDX + "\n"), patch.name
        for notice in check_repo.NOTICES:
            assert notice in text, patch.name

