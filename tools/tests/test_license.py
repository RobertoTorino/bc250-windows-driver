# SPDX-License-Identifier: GPL-3.0-or-later
"""The two licenses: PolyForm Noncommercial for upstream's files and the patches, GPL-3.0-or-later for our own files.
Both texts are in the repository, every text file opens with the SPDX line of its own license, upstream's two Required
Notice lines travel with the files that must carry them, and no third license is named."""
import importlib.util
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("check_repo", ROOT / "tools" / "check_repo.py")
check_repo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_repo)
NAME = "PolyForm Noncommercial License 1.0.0"
GPL_NAME = "GPL-3.0-or-later"
ADDRESS = "https://polyformproject.org/licenses/noncommercial/1.0.0"


def test_the_license_text_is_in_the_repository():
    text = (ROOT / "LICENSE.md").read_text(encoding="utf-8")
    assert text.startswith(f"# {NAME}\n")
    assert f"<{ADDRESS}>" in text
    for heading in ("Acceptance", "Copyright License", "Distribution License", "Notices", "Noncommercial Purposes",
                    "No Liability"):
        assert f"## {heading}\n" in text, heading


def test_the_gpls_text_is_in_the_repository():
    text = (ROOT / "LICENSE").read_text(encoding="utf-8")
    assert "GNU GENERAL PUBLIC LICENSE" in text.splitlines()[0] and "Version 3, 29 June 2007" in text
    assert "TERMS AND CONDITIONS" in text and "END OF TERMS AND CONDITIONS" in text


def test_a_development_apps_license_is_the_gpls_text():
    """An app in dev/ carries its own copy of LICENSE, as the bc250-windows suite's development apps do."""
    copies = sorted((ROOT / "dev").glob("*/LICENSE"))
    assert copies
    for copy in copies:
        assert copy.read_bytes() == (ROOT / "LICENSE").read_bytes(), copy
    assert check_repo.APP_FILES.match("dev/dash/CHANGELOG") and not check_repo.APP_FILES.match("dev/dash/x/CHANGELOG")


def test_the_rules_check_finds_nothing(capsys):
    """tools/check_repo.py: the SPDX line, the line endings, the notices and no key or firmware among the files."""
    assert check_repo.main() == 0, capsys.readouterr().out


def test_every_file_names_its_own_license():
    """A file names only its own license: the GPL's files never PolyForm, PolyForm's files never the GPL. The two
    checks name both, and CLAUDE.md and the CHANGELOG describe both."""
    named = re.compile(r"SPDX-License-Identifier:\s*(\S+)")
    both = ("tools/tests/test_license.py", "tools/check_repo.py", "CLAUDE.md", "CHANGELOG")
    for name in check_repo.files():
        data = (ROOT / name).read_bytes()
        if b"\0" in data or name in both:
            continue
        own = check_repo.spdx_of(name).split(": ")[1]
        for found in named.findall(data.decode("utf-8", "replace")):
            assert found.rstrip("`'\",.") == own, f"{name}: {found}"


def test_only_the_patches_are_polyforms():
    """A patch holds lines of upstream's source: upstream's license. The build, the install, the board tools and sbl are
    our own, also when the bundle carries them: the GPL. The bundle carries the GPL's text for them."""
    assert check_repo.spdx_of("patches/0001-no-safeguards.patch") == check_repo.SPDX
    assert check_repo.spdx_of("build.ps1") == check_repo.GPL == check_repo.spdx_of("install.ps1")
    assert check_repo.spdx_of("build.cmd") == check_repo.GPL == check_repo.spdx_of("install.cmd")
    build = (ROOT / "build.ps1").read_text(encoding="utf-8")
    for tool in ("capture.ps1", "cu-unlock.ps1", "footprint.ps1", "refresh-test.ps1", "reset-kit.ps1", "restart-log.ps1"):
        assert f"'{tool}'" in build                                                    # the bundle carries it
        assert check_repo.spdx_of(f"tools/board/{tool}") == check_repo.GPL
    assert check_repo.spdx_of("tools/board/freeze-watch.ps1") == check_repo.GPL
    assert check_repo.spdx_of("bc250-sbl/src/main.c") == check_repo.GPL
    assert "Copy-Item (Join-Path $PSScriptRoot 'LICENSE') $Bundle" in build


def test_the_readme_and_the_home_page_name_both_licenses_and_carry_the_notices():
    for name in ("README.md", "docs/index.md"):
        text = (ROOT / name).read_text(encoding="utf-8")
        assert NAME in text and GPL_NAME in text, name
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

