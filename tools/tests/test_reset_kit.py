# SPDX-License-Identifier: GPL-3.0-or-later
"""The board's reset kit: a save is a checked copy with a list, a damaged copy is found, and the SSH part puts the saved
server back. No command of the SSH part reaches this computer: each one is replaced, and writes its name down."""
import hashlib
import json
import os
import shutil
import subprocess
import uuid
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "tools" / "board" / "reset-kit.ps1"
SHELL = shutil.which("powershell")
pytestmark = pytest.mark.skipif(not SHELL, reason="needs Windows PowerShell")

LOAD = f". '{SCRIPT}' selftest-load; "
# The save reads this computer but writes only its own folder. The drive of Windows gets another letter, so a folder
# on this drive counts as another drive.
SAVE = LOAD + ("$env:SystemDrive = 'Q:'; $Sources = @(@('ssh-server', $env:KIT_SERVER), @('ssh-user', $env:KIT_USER), "
               "@('gone', ($env:KIT_SERVER + '-not-there'))); Invoke-Save $env:KIT_OUT; if ($Failed) { exit 1 }")
STUBS = r"""
$Calls = New-Object System.Collections.Generic.List[string]
function Test-Admin { $true }
function Test-Port22 { $true }
function Get-Service { if ($env:KIT_NO_SERVICE -and -not $Calls.Contains('install')) { return $null }; [pscustomobject]@{ Status = 'Running'; StartType = 'Manual' } }
function Stop-Service { $Calls.Add('stop') }
function Set-Service { $Calls.Add("set $($args -join ' ')") }
function Start-Service { $Calls.Add('start') }
function Get-WindowsCapability { [pscustomobject]@{ Name = 'OpenSSH.Server~~~~0.0.1.0'; State = $(if ($Calls.Contains('install')) { 'Installed' } else { $env:KIT_CAPABILITY }) } }
function Add-WindowsCapability { $Calls.Add('install') }
function Get-NetFirewallRule { $null }
function New-NetFirewallRule { $Calls.Add('rule') }
function Enable-NetFirewallRule { $Calls.Add('rule on') }
function Get-NetIPAddress { }
$SshDir = $env:KIT_SSH; $BackupRoot = $env:KIT_BACKUP; $env:USERPROFILE = $env:KIT_HOME; $SshKey = $env:KIT_KEY
"""
SSH = LOAD + STUBS + ("try { try { Invoke-Ssh $env:KIT_SAVED } catch { 'STOPPED: ' + $_.Exception.Message }; 'CALLS: [' + ($Calls -join ', ') + ']'; "
                      "'SHELL: ' + (Get-ItemProperty -LiteralPath $SshKey -ErrorAction SilentlyContinue).DefaultShell; "
                      "$k = Join-Path $SshDir 'ssh_host_ed25519_key'; if (Test-Path $k) { $a = Get-Acl $k; 'ACL: ' + @($a.Access).Count + ' ' + $a.AreAccessRulesProtected } } "
                      "finally { Remove-Item -LiteralPath $SshKey -Recurse -Force -ErrorAction SilentlyContinue }; exit 0")


def run(code, **env):
    return subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", code], env={**os.environ, **{k: str(v) for k, v in env.items()}},
                          capture_output=True, text=True, timeout=300)


def kit(*arguments):
    return subprocess.run([SHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(SCRIPT), *[str(a) for a in arguments]], capture_output=True, text=True, timeout=300)


def saved(tmp_path):
    """A saved folder made by the script itself, from a stand-in for the SSH server's folder and the user's own."""
    server, user = tmp_path / "server", tmp_path / "user"
    (server / "logs").mkdir(parents=True)
    user.mkdir()
    (server / "sshd_config").write_text("Port 22\nPubkeyAuthentication yes\n", encoding="utf-8")
    (server / "ssh_host_ed25519_key").write_bytes(bytes(range(256)) * 40)
    (server / "ssh_host_ed25519_key.pub").write_text("ssh-ed25519 AAAA board\n", encoding="utf-8")
    (server / "administrators_authorized_keys").write_text("ssh-ed25519 BBBB laptop\n", encoding="utf-8")
    (server / "sshd.pid").write_text("1234", encoding="utf-8")
    (server / "logs" / "sshd.log").write_bytes(b"")
    (user / "authorized_keys").write_text("ssh-ed25519 CCCC me\n", encoding="utf-8")
    (user / "config").write_text("saved\n", encoding="utf-8")
    done = run(SAVE, KIT_SERVER=server, KIT_USER=user, KIT_OUT=tmp_path / "out")
    assert done.returncode == 0, done.stdout + done.stderr
    folders = list((tmp_path / "out").iterdir())
    assert len(folders) == 1 and folders[0].name.endswith("-before-reset")
    return folders[0], done.stdout


def ssh(tmp_path, folder, **more):
    key = "HKCU:\\Software\\bc250-reset-kit-test-" + uuid.uuid4().hex
    done = run(SSH, KIT_SAVED=folder, KIT_SSH=tmp_path / "now", KIT_BACKUP=tmp_path / "backup", KIT_HOME=tmp_path / "home", KIT_KEY=key,
               **{"KIT_CAPABILITY": "Installed", **more})
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout


def test_a_save_is_a_checked_copy_with_a_list(tmp_path):
    folder, said = saved(tmp_path)
    record = json.loads((folder / "manifest.json").read_text(encoding="utf-8-sig"))
    listed = {f["file"].replace("\\", "/"): f for f in record["files"]}
    assert set(listed) == {"ssh-server/sshd_config", "ssh-server/ssh_host_ed25519_key", "ssh-server/ssh_host_ed25519_key.pub", "ssh-server/administrators_authorized_keys",
                           "ssh-server/sshd.pid", "ssh-server/logs/sshd.log", "ssh-user/authorized_keys", "ssh-user/config"}
    for name, entry in listed.items():
        data = (folder / name).read_bytes()
        assert entry["bytes"] == len(data) and entry["sha256"].lower() == hashlib.sha256(data).hexdigest(), name
    assert (folder / "ssh-server" / "ssh_host_ed25519_key").read_bytes() == bytes(range(256)) * 40
    assert {s["name"]: s["there"] for s in record["sources"]} == {"ssh-server": True, "ssh-user": True, "gone": False}
    assert record["not_copied"] == []
    for name in ("programs.txt", "ssh-state.json", "bitlocker.txt", "way-back.txt", "reset-kit.ps1"):
        assert (folder / name).is_file(), name
    assert (folder / "reset-kit.ps1").read_bytes() == SCRIPT.read_bytes()            # the script travels with its copies
    assert "saved: 8 files" in said and "Not copied: 0. Wrong: 0." in said and "is not there" in said


def test_check_finds_a_changed_and_a_missing_file(tmp_path):
    folder, _ = saved(tmp_path)
    whole = kit("check", folder)
    assert whole.returncode == 0 and "8 files in the list, 0 wrong" in whole.stdout, whole.stdout + whole.stderr
    (folder / "ssh-server" / "sshd_config").write_text("Port 2222\n", encoding="utf-8")
    (folder / "ssh-user" / "config").unlink()
    damaged = kit("check", folder)
    assert damaged.returncode == 1
    assert "differs from its checksum: ssh-server\\sshd_config" in damaged.stdout and "missing: ssh-user\\config" in damaged.stdout
    assert "2 wrong" in damaged.stdout


def test_save_refuses_the_drive_of_windows(tmp_path):
    if tmp_path.drive.upper() != os.environ.get("SystemDrive", "C:").upper():
        pytest.skip("the test folder is not on the drive of Windows")
    done = kit("save", tmp_path / "out")
    assert done.returncode != 0 and "Nothing changed" in done.stdout + done.stderr
    assert not (tmp_path / "out").exists()
    assert kit("save").returncode != 0


def test_ssh_puts_the_saved_server_back(tmp_path):
    folder, _ = saved(tmp_path)
    state = {"capability": "OpenSSH.Server~~~~0.0.1.0", "capability_state": "Installed", "service": "Running", "start_type": "Automatic",
             "default_shell": "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", "default_shell_option": "", "firewall_rule": "True"}
    (folder / "ssh-state.json").write_text(json.dumps(state), encoding="utf-8")
    now, home = tmp_path / "now", tmp_path / "home" / ".ssh"
    now.mkdir()
    home.mkdir(parents=True)
    (now / "sshd_config").write_text("the one the reset left\n", encoding="utf-8")
    (now / "ssh_host_ed25519_key.pub").write_text("ssh-ed25519 AAAA board\n", encoding="utf-8")
    (home / "config").write_text("mine\n", encoding="utf-8")
    said = ssh(tmp_path, folder)
    assert "STOPPED" not in said, said
    assert (now / "sshd_config").read_text(encoding="utf-8") == "Port 22\nPubkeyAuthentication yes\n"
    kept = list((tmp_path / "backup").glob("ssh-*/sshd_config"))
    assert len(kept) == 1 and kept[0].read_text(encoding="utf-8") == "the one the reset left\n"
    assert (now / "ssh_host_ed25519_key").read_bytes() == bytes(range(256)) * 40
    assert (now / "administrators_authorized_keys").is_file()
    assert "ssh_host_ed25519_key.pub: the same already" in said
    assert not (now / "sshd.pid").exists() and not (now / "logs").exists()            # what belongs to one run stays out
    assert (home / "authorized_keys").read_text(encoding="utf-8") == "ssh-ed25519 CCCC me\n"
    assert (home / "config").read_text(encoding="utf-8") == "mine\n"                    # a file of the user is not replaced
    assert "CALLS: [stop, set -Name sshd -StartupType Automatic, start, rule]" in said
    assert "SHELL: C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" in said
    assert "ACL: 2 True" in said                                                       # the private key: two groups, nothing inherited
    assert "port 22 on this board: answers" in said and "To undo: reset-kit.ps1 ssh-off." in said


def test_ssh_installs_the_server_when_the_reset_took_it(tmp_path):
    folder, _ = saved(tmp_path)
    said = ssh(tmp_path, folder, KIT_NO_SERVICE="1", KIT_CAPABILITY="NotPresent")
    assert "CALLS: [install, stop, set -Name sshd -StartupType Automatic, start, rule]" in said, said
    assert "installing OpenSSH.Server~~~~0.0.1.0" in said and "OpenSSH Server is installed" in said


def test_ssh_changes_nothing_for_a_folder_that_is_not_whole(tmp_path):
    folder, _ = saved(tmp_path)
    (folder / "ssh-server" / "ssh_host_ed25519_key").write_bytes(b"other")
    said = ssh(tmp_path, folder)
    assert "STOPPED: the saved folder is not whole" in said and "Nothing changed." in said and "CALLS: []" in said, said
    assert not (tmp_path / "now").exists()


def test_ssh_changes_nothing_without_saved_server_settings(tmp_path):
    folder, _ = saved(tmp_path)
    record = json.loads((folder / "manifest.json").read_text(encoding="utf-8-sig"))
    record["files"] = [f for f in record["files"] if not f["file"].endswith("sshd_config")]
    (folder / "manifest.json").write_text(json.dumps(record), encoding="utf-8")
    (folder / "ssh-server" / "sshd_config").unlink()
    said = ssh(tmp_path, folder)
    assert "STOPPED: the saved folder holds no ssh-server\\sshd_config. Nothing changed." in said and "CALLS: []" in said, said


def test_the_way_back_is_the_same_in_the_script_and_in_the_wiki(tmp_path):
    done = kit("way-back")
    assert done.returncode == 0, done.stdout + done.stderr
    wiki = (ROOT / "docs" / "board-tests.md").read_text(encoding="utf-8")
    for line in ("mountvol S: /s", "del S:\\EFI\\bc250\\secure.on", "del S:\\EFI\\bc250\\secure.once", "dir S:\\EFI\\bc250", "assign letter=S",
                 "sudo mount /dev/nvme0n1p1 /mnt", "sudo rm -f /mnt/EFI/bc250/secure.on /mnt/EFI/bc250/secure.once", "sudo umount /mnt"):
        assert line in done.stdout and line in wiki, line
    assert "has not been tried on a board yet" in done.stdout


def test_no_action_prints_the_help_and_changes_nothing():
    done = kit()
    assert done.returncode == 1 and "reset-kit.ps1 save" in done.stdout and "reset-kit.ps1 way-back" in done.stdout
    assert "param(" not in done.stdout
