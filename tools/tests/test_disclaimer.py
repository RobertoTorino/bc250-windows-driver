# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""The disclaimer: one text, in tools/mkdocs/disclaimer.py. The wiki shows it through the hook, the README holds
it word for word, and nothing else carries a disclaimer of its own."""
import importlib.util
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("disclaimer", ROOT / "tools" / "mkdocs" / "disclaimer.py")
hook = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hook)


def section(text, heading):
    """The lines under a '## heading', up to the next heading."""
    found = re.search(rf"^## {re.escape(heading)}\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    return found.group(1).strip() if found else None


def test_the_hook_fills_the_marker_and_leaves_other_lines():
    page = f"## Disclaimer\n\n{hook.MARKER}\n\nAfter."
    assert hook.on_page_markdown(page, page=None, config=None, files=None) == f"## Disclaimer\n\n{hook.DISCLAIMER}\n\nAfter."
    assert hook.on_page_markdown("No marker.", page=None, config=None, files=None) == "No marker."


def test_the_wiki_uses_the_hook():
    config = (ROOT / "mkdocs.yml").read_text(encoding="utf-8")
    assert re.search(r"^hooks:\n(\s+- .*\n)*\s+- tools/mkdocs/disclaimer\.py", config, re.M)


def test_the_home_page_shows_it_through_the_marker():
    assert section((ROOT / "docs" / "index.md").read_text(encoding="utf-8"), "Disclaimer") == hook.MARKER


def test_the_readme_holds_the_same_text():
    assert section((ROOT / "README.md").read_text(encoding="utf-8"), "Disclaimer") == hook.DISCLAIMER


def test_no_other_page_has_a_disclaimer_of_its_own():
    for page in sorted((ROOT / "docs").rglob("*.md")):
        text = page.read_text(encoding="utf-8")
        if page.name != "index.md":
            assert "## Disclaimer" not in text and hook.MARKER not in text, page.name
        assert "not affiliated with or endorsed by AMD, ASRock, Microsoft or D-Ogi" not in text, page.name


def test_it_names_who_the_project_is_not():
    for name in ("AMD", "ASRock", "Microsoft", "D-Ogi"):
        assert name in hook.DISCLAIMER
    assert "not affiliated with or endorsed by" in hook.DISCLAIMER
