# SPDX-License-Identifier: GPL-3.0-or-later
"""The board's capture script: a run writes one folder, goes on past a reading that fails, and changes nothing else."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "tools" / "board" / "capture.ps1"
SHELL = shutil.which("powershell")
pytestmark = pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")


def capture(tmp_path, *arguments):
    return subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(SCRIPT), *arguments, "-Folder", str(tmp_path / "out")],
                          capture_output=True, text=True, timeout=300)


def test_a_capture_is_one_folder_with_a_summary_and_a_list_of_its_files(tmp_path):
    done = capture(tmp_path, "unit-test", "-Hours", "1")
    assert done.returncode == 0, done.stdout + done.stderr
    folders = list((tmp_path / "out").iterdir())
    assert len(folders) == 1 and folders[0].name.endswith("-unit-test")
    record = json.loads((folders[0] / "capture.json").read_text(encoding="utf-8-sig"))
    assert record["name"] == "unit-test" and record["hours"] == 1
    listed = {f["file"] for f in record["files"]}
    # This computer is no BC-250 and the test may run without administrator rights: each reading still has its file.
    for name in ("summary.txt", "firmware-variables.txt", "start-log.txt", "bcdedit-current.txt", "citool-policies.txt",
                 "policy-and-efi-files.txt", "events-codeintegrity.txt", "display.txt", "programs.txt"):
        assert name in listed, name
    summary = (folders[0] / "summary.txt").read_text(encoding="utf-8")
    assert "test signing in this start:" in summary and "Secure Boot, as Windows says:" in summary
    assert ("every reading was read" in summary) == (record["not_read"] == [])


def test_a_name_with_other_characters_is_refused_before_anything_is_written(tmp_path):
    done = capture(tmp_path, "a name")
    assert done.returncode != 0
    assert not (tmp_path / "out").exists()


def test_the_script_only_reads(tmp_path):
    text = SCRIPT.read_text(encoding="utf-8")
    for word in ("Set-ItemProperty", "New-ItemProperty", "Remove-Item", "bcdedit /set", "mountvol", "Restart-Computer", "shutdown", "SetFirmwareEnvironmentVariable",
                 "Stop-Service", "Set-Service", "reg.exe", "Unregister-", "Register-"):
        assert word not in text, word
