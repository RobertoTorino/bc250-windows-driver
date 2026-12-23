# SPDX-License-Identifier: GPL-3.0-or-later
"""The install menu's driver library and its safeguards: remove and install wait for a restore point that is newer
than the last driver change. A full backup is optional."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
INSTALL = (ROOT / "install.ps1").read_text(encoding="utf-8")
BLOCK = INSTALL[INSTALL.index("# ---- the driver library and the safeguards"):INSTALL.index("# ---- the guards every action")]
SHELL = shutil.which("powershell")
pytestmark = pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")

STAND_IN = r"""
$ErrorActionPreference = 'Stop'
# As install.ps1 does: under PowerShell 7 the folders of its modules hide Windows PowerShell's own, such as Get-FileHash.
$env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
function Say([string]$Text) { Write-Output $Text | Out-Host }
function Step([string]$Text) { Say "== $Text" }
function Stop-Here([string]$Text) { Write-Output "STOPPED: $Text"; exit 2 }
function Get-Sha256([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Invoke-Native([string]$File, [string[]]$Arguments = @()) { return @{ code = 0; text = $script:Wb } }
$Wb = ''
"""

WBADMIN = """wbadmin 1.0 - Backup command-line tool

Backup time: 19/12/2026 22:59
Backup target: 1394/USB Disk labeled (E:)
Version identifier: 12/19/2026-21:59
Can recover: Volume(s), File(s), Application(s), Bare Metal Recovery, System State
Snapshot ID: {73a82137-8b75-496f-ac18-619077d1e3d8}

Backup time: 21/12/2026 19:17
Backup target: 1394/USB Disk labeled (D:)
Version identifier: 12/21/2026-18:17
Can recover: Volume(s), File(s), Application(s), Bare Metal Recovery, System State
Snapshot ID: {12da336e-1557-4e5f-ae55-cba66c6188fb}

Backup time: 22/12/2026 10:00
Backup target: 1394/USB Disk labeled (F:)
Version identifier: 12/22/2026-09:00
Can recover: File(s)
Snapshot ID: {00000000-0000-0000-0000-000000000000}
"""


def run(tmp_path, body, wb=WBADMIN):
    script = tmp_path / "run.ps1"
    (tmp_path / "wb.txt").write_text(wb, encoding="utf-8")
    script.write_text(STAND_IN + f"$Wb = Get-Content -LiteralPath '{tmp_path / 'wb.txt'}' -Raw\n" + BLOCK
                      + f"$LibraryDir = '{tmp_path / 'library'}'; $LibraryFile = Join-Path $LibraryDir 'library.json'\n"
                      + body, encoding="utf-8-sig")
    return subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script)],
                          capture_output=True, text=True, timeout=60)


def answer(done):
    assert done.returncode == 0, done.stdout + done.stderr
    return json.loads(next(line for line in done.stdout.splitlines() if line.startswith("ANSWER "))[7:])


def test_the_newest_full_backup_counts_and_its_time_is_local(tmp_path):
    a = answer(run(tmp_path, "$b = Get-NewestBackup; 'ANSWER ' + (@{ utc = $b.time.ToUniversalTime().ToString('yyyy-MM-dd HH:mm'); target = $b.target } | ConvertTo-Json -Compress)"))
    # The backup of the 22nd can restore files only, so the one of the 21st is the newest full one.
    assert a == {"utc": "2026-12-21 18:17", "target": "D:"}


def test_no_backup_at_all(tmp_path):
    a = answer(run(tmp_path, "'ANSWER ' + (@{ none = ($null -eq (Get-NewestBackup)) } | ConvertTo-Json -Compress)", wb="No backup was found.\n"))
    assert a == {"none": True}


def test_the_tester_name_comes_from_upstreams_tag(tmp_path):
    a = answer(run(tmp_path, "'ANSWER ' + (@(" "(Get-TesterName ([pscustomobject]@{ upstream_tag = 'v0.7.216.120-tester.39v8'; product_version = '0.7.216.120' }))," "(Get-TesterName ([pscustomobject]@{ upstream_tag = 'v0.7.216.115'; product_version = '0.7.216.115' }))) | ConvertTo-Json -Compress)"))
    assert a == ["39v8", "0.7.216.115"]


def bundle(folder, version, tag, body=b"driver"):
    folder.mkdir(parents=True)
    (folder / "file.bin").write_bytes(body)
    import hashlib
    files = [{"path": "file.bin", "sha256": hashlib.sha256(b"driver").hexdigest().upper(), "size": 6}]
    (folder / "bundle.json").write_text(json.dumps({"version": version, "upstream_tag": tag, "files": files}), encoding="utf-8")


def test_the_library_lists_oldest_first_with_letters_and_finds_a_bad_file(tmp_path):
    lib = tmp_path / "library"
    bundle(lib / "0.7.216.121-bc250.1", "0.7.216.121-bc250.1", "v0.7.216.121-tester.39v9")
    bundle(lib / "0.7.216.120-bc250.1", "0.7.216.120-bc250.1", "v0.7.216.120-tester.39v8", body=b"changed")
    (lib / "0.7.216.121-bc250.1" / "approved").write_text("", encoding="utf-8")
    (lib / "logs").mkdir()
    a = answer(run(tmp_path, "$e = @(Get-LibraryEntries); $one = @(Get-LibraryEntries | Where-Object { $_.version -eq '0.7.216.121-bc250.1' }); if ($one.Count -ne 1) { throw 'a filter must see one entry at a time' }; 'ANSWER ' + (@($e | ForEach-Object { @{ l = $_.letter; n = $_.name; ok = $_.approved; bad = (Get-BundleFaults $_.folder $_.bundle).Count } }) | ConvertTo-Json -Compress)"))
    assert a == [{"l": "A", "n": "39v8", "ok": False, "bad": 1}, {"l": "B", "n": "39v9", "ok": True, "bad": 0}]


def test_a_restore_points_name_ends_with_its_date_and_time(tmp_path):
    # Owner, 23-12-2026: two restore points of one day had the same name. The date and time make each name its own.
    lib = tmp_path / "library"
    bundle(lib / "0.7.216.122-bc250.1", "0.7.216.122-bc250.1", "v0.7.216.122-tester.39v10")
    a = answer(run(tmp_path, "$a = Get-RestorePointText ([datetime]'2026-12-23 18:56:45')\n"
                             "Set-LibraryValue 'chosen' '0.7.216.122-bc250.1'\n"
                             "$b = Get-RestorePointText ([datetime]'2026-12-23 18:56:45'); $c = Get-RestorePointText ([datetime]'2026-12-23 18:56:46')\n"
                             "'ANSWER ' + (@($a, $b, $c) | ConvertTo-Json -Compress)"))
    assert a == ["before driver change, 23-12-2026 18:56:45", "before driver change to 39v10, 23-12-2026 18:56:45",
                 "before driver change to 39v10, 23-12-2026 18:56:46"]


def test_the_restore_point_is_made_under_that_name(tmp_path):
    done = run(tmp_path, "$Made = ''; $Points = 0\n"
                         "function Checkpoint-Computer($Description, $RestorePointType, $WarningAction) { $script:Made = $Description; $script:Points = 1 }\n"
                         "function Get-NewestRestorePoint { return [pscustomobject]@{ time = ([datetime]'2026-12-23 08:21').AddHours(10 * $script:Points); text = $script:Made } }\n"
                         "New-RestorePoint\n'ANSWER ' + (@{ made = $Made } | ConvertTo-Json -Compress)")
    import re
    made = answer(done)["made"]
    assert re.fullmatch(r"before driver change, \d\d-\d\d-\d{4} \d\d:\d\d:\d\d", made), made
    assert f"  made: {made}" in done.stdout


def test_every_restart_of_the_install_has_a_line_of_its_own_in_the_menu():
    # Owner, 23-12-2026: the menu is followed from top to bottom, so the restart after finish needs its line too.
    import re
    menu = INSTALL[INSTALL.index("function Show-Menu"):]
    lines = re.findall(r"^    '(\w+)' = @\('([^']+)', (\$null|@\('([a-z-]+)')", menu, re.M)
    steps = [(key, action or "restart") for key, _, _, action in lines if key.isdigit()]
    assert steps[:7] == [("1", "status"), ("2", "remove"), ("3", "restart"), ("4", "install"), ("5", "restart"),
                         ("6", "finish"), ("7", "restart")]
    assert [key for key, _ in steps] == [str(n) for n in range(1, len(steps) + 1)]
    assert "choice 7 of the menu" in INSTALL


SAFE = """
function Get-LastChange { return [datetime]'2026-12-21 20:55' }
function Get-NewestRestorePoint { return [pscustomobject]@{ time = [datetime]$script:Rp; text = 'test' } }
function Get-NewestBackup { return [pscustomobject]@{ time = [datetime]$script:Bk; target = 'D:' } }
"""


def test_an_older_backup_does_not_lock_the_way(tmp_path):
    # The backup is optional (owner, 22-12-2026): a new restore point is enough.
    done = run(tmp_path, SAFE + "$Rp = '2026-12-21 22:56'; $Bk = '2026-12-21 19:17'\nAssert-Safeguards\n'ANSWER ' + (@{ ok = $true } | ConvertTo-Json -Compress)")
    assert answer(done) == {"ok": True}
    assert "no full backup newer than 21-12-2026 20:55 (optional)" in done.stdout


def test_remove_and_install_wait_for_a_newer_restore_point(tmp_path):
    done = run(tmp_path, SAFE + "$Rp = '2026-12-20 10:00'; $Bk = '2026-12-22 10:00'\nAssert-Safeguards\n'ANSWER {}'")
    assert done.returncode == 2
    assert "STOPPED: a restore point newer than the last driver change (21-12-2026 20:55) is missing" in done.stdout


def test_both_newer_opens_the_way(tmp_path):
    a = answer(run(tmp_path, SAFE + "$Rp = '2026-12-21 22:56'; $Bk = '2026-12-21 23:30'\nAssert-Safeguards\n'ANSWER ' + (@{ ok = $true } | ConvertTo-Json -Compress)"))
    assert a == {"ok": True}


def test_the_last_change_is_the_last_finish_written_down(tmp_path):
    a = answer(run(tmp_path, "Set-LibraryValue 'last_change' '2026-12-21T20:55:31.0000000+01:00'\n" "'ANSWER ' + (@{ at = (Get-LastChange).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') } | ConvertTo-Json -Compress)"))
    assert a == {"at": "2026-12-21 19:55"}
