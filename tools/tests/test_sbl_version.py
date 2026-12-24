# SPDX-License-Identifier: GPL-3.0-or-later
"""bc250-sbl.efi in the repository against its source. The program says the version of main.c, its checksum file
matches it, and a program that has the Secure Boot answer is version 0.3.0 or later. On 24-12-2026 the program with
the answer still said 0.2.2 on the board, so its status line could not tell it from the one before."""
import hashlib
import re
from pathlib import Path

SBL = Path(__file__).resolve().parents[2] / "bc250-sbl"
PROGRAM = (SBL / "board" / "bc250-sbl.efi").read_bytes()


def version():
    source = (SBL / "src" / "main.c").read_text(encoding="utf-8")
    return re.search(r'^#define BC250ACPI_VERSION "(\d+\.\d+\.\d+)"$', source, re.M).group(1)


def says(text):
    """Whether the program holds *text* as a text of its own, ended by a zero byte."""
    return (text.encode("ascii") + b"\0") in PROGRAM


def test_the_program_says_the_version_of_its_source():
    assert says(version()), f"board/bc250-sbl.efi was not built from main.c {version()}: run make board"
    others = {found.decode() for found in re.findall(rb"\0(\d\.\d\.\d)\0", PROGRAM)} - {version()}
    assert not others, f"the program also says {sorted(others)}"


def test_the_checksum_file_is_the_one_of_the_program():
    lines = [line for line in (SBL / "board" / "bc250-sbl.efi.sha256").read_text(encoding="utf-8").splitlines()
             if line and not line.startswith("#")]
    assert lines == [hashlib.sha256(PROGRAM).hexdigest() + "  bc250-sbl.efi"]


def test_a_program_with_the_secure_boot_answer_is_0_3_0_or_later():
    for name in ("secure.on", "secure.once", "Bc250Secure"):
        assert name.encode("utf-16-le") in PROGRAM, name
    assert tuple(int(part) for part in version().split(".")) >= (0, 3, 0)


def test_the_emulator_test_names_this_version():
    assert f'"bc250-sbl {version()}: ' in (SBL / "test" / "qemu.sh").read_text(encoding="utf-8")
