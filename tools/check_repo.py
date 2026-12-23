# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks the repository against its own rules (CLAUDE.md). It reads files and changes nothing:
    python tools/check_repo.py
- every text file opens with the SPDX line of its license (rules 17 and 18): PolyForm for the driver's build and its
  bundle, GPL-3.0-or-later for the rest. CHANGELOG and the two license texts are excepted
- every text file is LF (rule 25); a patch is excepted, since it carries the line endings of the file it changes
- upstream's two Required Notice lines are in each file that must carry them (rule 19)
- CHANGELOG has the form of rule 24
- no signing key and no AMD firmware file is among the files (rules 20 and 21)
The files are the ones git knows or would add: tracked, and untracked but not ignored.
Exit code 0 when nothing is wrong, 1 with one line per problem otherwise.
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPDX = "SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0"     # upstream's license
GPL = "SPDX-License-Identifier: GPL-3.0-or-later"                  # our own files
# The driver's build and the files its bundle carries: under upstream's license. The patches are too.
POLYFORM = ("build.ps1", "build.cmd", "install.ps1", "install.cmd", "tools/board/cu-unlock.ps1",
            "tools/board/footprint.ps1",
            "tools/board/refresh-test.ps1", "tools/board/restart-log.ps1")
NOTICES = (
    "Required Notice: Copyright (c) 2026 D-Ogi. Licensed under the PolyForm Noncommercial License 1.0.0 "
    "(https://polyformproject.org/licenses/noncommercial/1.0.0).",
    "Required Notice: Unofficial community project, not affiliated with or endorsed by AMD, ASRock or Microsoft. "
    "Genuine releases are published only by D-Ogi, as source code with signed checksums (see SECURITY.md). Tester "
    "pre-releases are binary zips published by D-Ogi on the GitHub releases page of D-Ogi/amdgpu-wddm, with their "
    "SHA256 in the release notes and in manifest.json. A binary obtained anywhere else does not come from this "
    "project.",
)
# The files that hold or describe a part of upstream's software, so the notices travel with them.
NOTICE_FILES = ("README.md", "install.ps1", "docs/index.md")
NO_SPDX = ("CHANGELOG", "LICENSE.md", "LICENSE")     # the license texts are their authors', unchanged
# A development app in dev/ has its own CHANGELOG and a copy of the GPL's text, as the root has them.
APP_FILES = re.compile(r"dev/[^/]+/(CHANGELOG|LICENSE)\Z")
FORBIDDEN = (".pfx", ".p12", ".pvk", ".key", ".snk", ".sys", ".cat")
FIRMWARE = re.compile(r"cyan_skillfish2_\w+\.bin\Z")
ENTRY = re.compile(r"Changelog: (\d\d)-(\d\d)-(\d{4}) (\d\d):(\d\d):(\d\d)\Z")
KINDS = ("Breaking. ", "Added. ", "Fixed. ")


def files():
    out = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT, check=True,
                         capture_output=True).stdout
    return sorted(p for p in out.decode("utf-8").split("\0") if p and (ROOT / p).is_file())


def spdx_of(name):
    """The SPDX line a file opens with: PolyForm for the driver's build, its bundle and the patches, else the GPL."""
    return SPDX if name in POLYFORM or name.lower().endswith(".patch") else GPL


def check_changelog(text):
    problems, lines, stamps = [], text.split("\n"), []
    i = 0
    while i < len(lines):
        line = lines[i]
        m = ENTRY.match(line)
        if m:
            d, mo, y, h, mi, s = m.groups()
            stamps.append((y, mo, d, h, mi, s))
            if i + 1 >= len(lines) or lines[i + 1] != "":
                problems.append(f"CHANGELOG:{i + 1}: no blank line after the Changelog line")
        elif line.startswith("Changelog:"):
            problems.append(f"CHANGELOG:{i + 1}: not 'Changelog: DD-MM-YYYY HH:MM:SS'")
        elif line and not line.startswith(KINDS):
            problems.append(f"CHANGELOG:{i + 1}: the sentence does not start with Breaking., Added. or Fixed.")
        i += 1
    if not stamps:
        problems.append("CHANGELOG: no entry")
    if stamps != sorted(stamps, reverse=True):
        problems.append("CHANGELOG: the entries are not newest first")
    return problems


def main():
    problems = []
    names = files()
    for name in names:
        low = name.lower()
        if low.endswith(FORBIDDEN) or FIRMWARE.search(low):
            problems.append(f"{name}: a key, a driver binary or a firmware file is never in the repository")
            continue
        data = (ROOT / name).read_bytes()
        if b"\0" in data:
            continue                                    # not a text file
        text = data.decode("utf-8", errors="replace")
        patch = low.endswith(".patch")
        if b"\r" in data and not patch:
            problems.append(f"{name}: {data.count(bytes([13]))} CR bytes, every text file is LF")
        if name not in NO_SPDX and not APP_FILES.match(name):
            head = text.split("\n", 2)[:2]
            first = head[1] if head and head[0].startswith("#!") and len(head) > 1 else (head[0] if head else "")
            if spdx_of(name) not in first:
                problems.append(f"{name}: does not open with '{spdx_of(name)}'")
        if patch or name in NOTICE_FILES:
            for notice in NOTICES:
                if notice not in text.replace("\r", ""):
                    problems.append(f"{name}: misses the line '{notice[:60]}...'")
    for name in POLYFORM + NO_SPDX[1:]:
        if name not in names:
            problems.append(f"{name}: the file is gone, and the license check names it")
    for name in NOTICE_FILES:
        if name not in names:
            problems.append(f"{name}: the file is gone, and it carries upstream's Required Notice lines")
    if "CHANGELOG" in names:
        problems += check_changelog((ROOT / "CHANGELOG").read_text(encoding="utf-8"))
    else:
        problems.append("CHANGELOG: the file is gone")
    for name in names:
        if name.endswith("/CHANGELOG") and APP_FILES.match(name):
            problems += [f"{name.removesuffix('CHANGELOG')}{problem}"
                         for problem in check_changelog((ROOT / name).read_text(encoding="utf-8"))]
    for p in problems:
        print(p)
    print(f"{len(names)} files, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
