# SPDX-License-Identifier: GPL-3.0-or-later
"""The owner's own driver settings stay through a remove and an install. A stand-in plays the driver's tool."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
INSTALL = (ROOT / "install.ps1").read_text(encoding="utf-8")
BLOCK = INSTALL[INSTALL.index("# ---- the owner's own driver settings"):INSTALL.index("# ---- the guards every action")]
SHELL = shutil.which("powershell")

# The driver's store as a table: name to value. Settings the driver has at its factory value are not in it.
STAND_IN = r"""
$ErrorActionPreference = 'Stop'
$Cli = $PSCommandPath; $ServiceKey = 'HKCU:\Software\no-such-key-of-this-test'
function Say([string]$Text) { Write-Output $Text | Out-Host }
function Read-Values([string]$Key) { return [ordered]@{} }
function Invoke-Native([string]$File, [string[]]$Arguments = @()) {
  if ($Arguments[1] -eq 'snapshot') {
    if ($script:Broken) { return @{ code = 1; text = '' } }
    $items = @(@{ kind = 'setting'; path = ''; name = 'KeepLog'; override = @{ status = 'absent'; type = 0; value = $null } })
    foreach ($k in $script:Store.Keys) { $items += @{ kind = 'setting'; path = ''; name = $k; override = @{ status = 'ok'; type = 4; value = $script:Store[$k] } } }
    return @{ code = 0; text = (@{ error = 0; items = $items } | ConvertTo-Json -Depth 6) }
  }
  if ($script:Refuse -contains $Arguments[2]) { return @{ code = 1; text = 'refused' } }
  $script:Order += $Arguments[2]; $script:Store[$Arguments[2]] = [int]$Arguments[3]
  return @{ code = 0; text = '' }
}
$Store = [ordered]@{}; $Order = @(); $Refuse = @(); $Broken = $false
"""
OWN = "$Store = [ordered]@{ CuMode = 40; CuDisableWgp = 16384; DpmMaxMHz = 1800; FanMode = 0 }\n"
EMPTY = "$Store = [ordered]@{}\n"


def run(tmp_path, body):
    kept = tmp_path / "kept" / "settings.json"
    script = tmp_path / "run.ps1"
    script.write_text(STAND_IN + f"$KeptPath = '{kept}'\n" + BLOCK + body
                      + "\n'ANSWER ' + (@{ store = $Store; order = @($Order); back = @($back) } | ConvertTo-Json -Compress)",
                      encoding="utf-8-sig")
    done = subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script)],
                          capture_output=True, text=True, timeout=60)
    assert done.returncode == 0, done.stdout + done.stderr
    answer = next(line for line in done.stdout.splitlines() if line.startswith("ANSWER "))
    return json.loads(answer[7:]), json.loads(kept.read_text(encoding="utf-8")), done.stdout


@pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")
def test_the_unlock_and_the_clock_come_back(tmp_path):
    answer, kept, _ = run(tmp_path, OWN + "Save-OwnSettings\n" + EMPTY + "$back = Restore-OwnSettings")
    assert answer["store"] == {"CuMode": 40, "CuDisableWgp": 16384, "DpmMaxMHz": 1800, "FanMode": 0}
    assert answer["order"][-1] == "CuMode" and "|FanMode" in answer["back"]
    assert kept["restored"] is True


@pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")
def test_a_second_remove_before_the_finish_loses_nothing(tmp_path):
    answer, _, _ = run(tmp_path, OWN + "Save-OwnSettings\n" + EMPTY + "$Broken = $true; Save-OwnSettings\n"
                       "$Broken = $false; Save-OwnSettings\n$back = Restore-OwnSettings")
    assert answer["store"]["CuMode"] == 40 and answer["store"]["DpmMaxMHz"] == 1800


@pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")
def test_a_setting_the_driver_refuses_is_named_and_stays_kept(tmp_path):
    answer, kept, text = run(tmp_path, OWN + "Save-OwnSettings\n" + EMPTY
                             + "$Refuse = @('DpmMaxMHz'); $back = Restore-OwnSettings")
    assert "NOT put back: DpmMaxMHz = 1800" in text and "DpmMaxMHz" not in answer["store"]
    assert kept["restored"] is False and [s["name"] for s in kept["settings"]] == ["DpmMaxMHz"]


@pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")
def test_a_setting_put_back_to_factory_does_not_return(tmp_path):
    answer, _, _ = run(tmp_path, OWN + "Save-OwnSettings\n$back = Restore-OwnSettings\n"
                       "$Store = [ordered]@{ DpmMaxMHz = 1500 }\nSave-OwnSettings\n" + EMPTY
                       + "$back = Restore-OwnSettings")
    assert answer["store"] == {"DpmMaxMHz": 1500}


def test_the_remove_reads_them_before_it_changes_anything():
    remove = INSTALL[INSTALL.index("function Invoke-Remove"):INSTALL.index("# ---- install: before the restart")]
    assert remove.index("Save-OwnSettings") < remove.index("Unregister-ScheduledTask")
    finish = INSTALL[INSTALL.index("function Invoke-Finish"):INSTALL.index("# ---- repair:")]
    assert finish.index("Restore-OwnSettings") < finish.index("'fan', 'auto', 'store'")
