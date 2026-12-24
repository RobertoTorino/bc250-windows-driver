# SPDX-License-Identifier: GPL-3.0-or-later
"""How Windows can load the driver: by test signing, or with test signing off by Secure Boot and the code integrity
policy 'BC-250 driver trust'. The install stops only when neither way is open."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
INSTALL = (ROOT / "install.ps1").read_text(encoding="utf-8")
BLOCK = INSTALL[INSTALL.index("# ---- how Windows loads the driver"):INSTALL.index("# ---- reading Windows for it")]
SHELL = shutil.which("powershell")
needs_shell = pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")

OURS = "d332a828-849a-45e8-b54c-695cccc5d136"
TRUST = "BC-250 driver trust"


def policy(name, signed=True, enforced=True, authorized=True, ident="0283ac0f-fff1-49ae-ada1-8a933130cad6"):
    """One policy as CiTool lists it, with the fields of Windows 11 26300."""
    return {"PolicyID": ident, "BasePolicyID": ident, "FriendlyName": name, "Version": 0, "VersionString": "0.0.0.0",
            "IsSystemPolicy": name.startswith("Microsoft"), "IsSignedPolicy": signed, "IsOnDisk": True,
            "IsEnforced": enforced, "IsAuthorized": authorized, "PolicyOptions": ["Enabled:Advanced Boot Options Menu"]}


WINDOWS_OWN = [policy("VerifiedAndReputableDesktop", enforced=False, authorized=False),
               policy("Microsoft Windows Driver Policy", ident="d2bda982-ccf6-4344-ac5b-0b44427b6816"),
               policy("Microsoft Windows Virtualization Based Security Policy", ident="784c4414-79f4-4c32-a6a5-f0fb42a51d0d")]


def shell(tmp_path, body):
    script = tmp_path / "run.ps1"
    script.write_text("$ErrorActionPreference = 'Stop'\n" + BLOCK + body, encoding="utf-8-sig")
    done = subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script)],
                          capture_output=True, text=True, timeout=60)
    assert done.returncode == 0, done.stdout + done.stderr
    return next(line for line in done.stdout.splitlines() if line.startswith("ANSWER "))[7:]


def way(tmp_path, test_signing, secure_boot, policies):
    """Get-LoadWay's answer for one board. secure_boot: True, False, or None when Windows cannot read it."""
    listing = tmp_path / "citool.json"
    listing.write_text(json.dumps({"OperationResult": 0, "Policies": policies}), encoding="utf-8")
    word = {True: "$true", False: "$false", None: "$null"}
    return json.loads(shell(tmp_path,
                            f"$p = @(Read-CiPolicies (Get-Content -LiteralPath '{listing}' -Raw))\n"
                            + f"$w = Get-LoadWay {word[test_signing]} {word[secure_boot]} $p\n"
                            + "'ANSWER ' + ([pscustomobject]@{ way = $w.way; problems = @($w.problems); line = $w.line; read = $p.Count }"
                            + " | ConvertTo-Json -Compress)\n"))


@needs_shell
def test_test_signing_is_enough(tmp_path):
    got = way(tmp_path, True, None, WINDOWS_OWN)
    assert got["way"] == "test signing" and not got["problems"]
    assert got["read"] == 3


@needs_shell
def test_test_signing_wins_when_both_ways_are_open(tmp_path):
    assert way(tmp_path, True, True, WINDOWS_OWN + [policy(TRUST, ident=OURS)])["way"] == "test signing"


@needs_shell
def test_without_test_signing_the_policy_with_secure_boot_is_enough(tmp_path):
    got = way(tmp_path, False, True, WINDOWS_OWN + [policy(TRUST, ident=OURS)])
    assert got["way"] == "policy" and not got["problems"]
    assert OURS in got["line"] and "test signing off" in got["line"]


@needs_shell
def test_a_board_without_either_way_gets_every_reason(tmp_path):
    got = way(tmp_path, False, False, WINDOWS_OWN)
    assert got["way"] == "none"
    assert got["problems"] == ["Secure Boot is off.", "No code integrity policy named 'BC-250 driver trust' is listed."]
    assert got["line"].startswith("not at all: test signing is off.")


@needs_shell
def test_a_bios_without_secure_boot_is_named_as_such(tmp_path):
    got = way(tmp_path, False, None, WINDOWS_OWN + [policy(TRUST, ident=OURS)])
    assert got["way"] == "none" and got["problems"] == ["Windows cannot read Secure Boot."]


@needs_shell
def test_the_policy_without_secure_boot_is_not_enough(tmp_path):
    got = way(tmp_path, False, False, [policy(TRUST, ident=OURS)])
    assert got["way"] == "none" and got["problems"] == ["Secure Boot is off."]


@needs_shell
@pytest.mark.parametrize("lack, word", [({"signed": False}, "not signed"), ({"enforced": False}, "not enforced"),
                                        ({"authorized": False}, "not authorized")])
def test_a_policy_that_is_not_signed_enforced_and_authorized_does_not_count(tmp_path, lack, word):
    got = way(tmp_path, False, True, WINDOWS_OWN + [policy(TRUST, ident=OURS, **lack)])
    assert got["way"] == "none"
    assert got["problems"] == [f"The policy 'BC-250 driver trust' ({OURS}) is {word}."]


@needs_shell
def test_every_lack_of_the_policy_is_named(tmp_path):
    got = way(tmp_path, False, True, [policy(TRUST, ident=OURS, enforced=False, authorized=False)])
    assert got["problems"] == [f"The policy 'BC-250 driver trust' ({OURS}) is not enforced, not authorized."]


@needs_shell
def test_an_enforced_policy_of_another_name_does_not_count(tmp_path):
    got = way(tmp_path, False, True, WINDOWS_OWN + [policy(TRUST + " 2", ident=OURS)])
    assert got["way"] == "none" and "No code integrity policy named" in got["problems"][0]


@needs_shell
def test_a_listing_that_cannot_be_read_holds_no_policy(tmp_path):
    got = shell(tmp_path, "'ANSWER ' + @(Read-CiPolicies 'CiTool.exe is not on this Windows').Count + ' '"
                + " + @(Read-CiPolicies '').Count + ' ' + @(Read-CiPolicies '{\"OperationResult\":0,\"Policies\":[]}').Count\n")
    assert got == "0 0 0"


def test_the_install_stops_only_when_neither_way_is_open():
    body = INSTALL[INSTALL.index("function Invoke-Install {"):INSTALL.index("# ---- finish: after the restart")]
    assert "$way = Get-BoardLoadWay" in body
    assert "if ($way.way -eq 'none') { $problems +=" in body
    assert "if (-not (Test-TestSigning)) { $problems" not in INSTALL


def test_status_and_finish_say_which_way_is_open():
    status = INSTALL[INSTALL.index("function Show-Status {"):INSTALL.index("# ---- remove")]
    finish = INSTALL[INSTALL.index("function Invoke-Finish {"):INSTALL.index("# ---- repair")]
    assert "Windows can load the driver in this start:" in status
    assert "Windows can load the driver in this start:" in finish
