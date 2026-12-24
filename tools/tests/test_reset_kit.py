# SPDX-License-Identifier: GPL-3.0-or-later
"""The board's reset kit: a save is a checked copy with a list, a damaged copy is found, and the SSH part puts the saved
server back. No command of the SSH part reaches this computer: each one is replaced, and writes its name down."""
import hashlib
import json
import os
import re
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
# The script gives the private key to the administrators and Windows only. This test may run without administrator
# rights, and could then not read the key it checks. So the rights go back to the folder's own before the run ends.
SSH = LOAD + STUBS + ("try { try { Invoke-Ssh $env:KIT_SAVED } catch { 'STOPPED: ' + $_.Exception.Message }; 'CALLS: [' + ($Calls -join ', ') + ']'; "
                      "'SHELL: ' + (Get-ItemProperty -LiteralPath $SshKey -ErrorAction SilentlyContinue).DefaultShell; "
                      "$k = Join-Path $SshDir 'ssh_host_ed25519_key'; if (Test-Path $k) { $a = Get-Acl $k; 'ACL: ' + @($a.Access).Count + ' ' + $a.AreAccessRulesProtected } } "
                      "finally { Remove-Item -LiteralPath $SshKey -Recurse -Force -ErrorAction SilentlyContinue; "
                      "if (Test-Path -LiteralPath $SshDir) { Get-ChildItem -LiteralPath $SshDir -File | ForEach-Object { & icacls $_.FullName /reset | Out-Null } } }; exit 0")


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
    assert done.returncode == 1 and "reset-kit.ps1 save" in done.stdout and "reset-kit.ps1 test-signing on|off" in done.stdout
    assert "reset-kit.ps1 reset [-Force]" in done.stdout and "reset-kit.ps1 after-reset" in done.stdout and "Windows PowerShell 5.1." in done.stdout
    assert "param(" not in done.stdout


# ---- the five points and their switches ---------------------------------------------------------------------------
# The readings and the system commands of a switch are replaced: nothing here changes this computer but one test key
# in the user's own registry, which is removed again.
SWITCH_STUBS = r"""
$Calls = New-Object System.Collections.Generic.List[string]
function Test-Admin { $true }
function Read-BackupDrives { if ($env:KIT_DRIVE) { [pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 } } }
function Invoke-Exe([string]$File, [string[]]$Arguments) {
  $Calls.Add((Split-Path -Leaf $File) + ' ' + ($Arguments -join ' '))
  if ($Arguments -contains 'testsigning') { $env:KIT_NEXT = $Arguments[-1] }
  if ($Arguments[0] -eq '/enable') { $env:KIT_RE = 'on' }
  if ($Arguments[0] -eq '/disable') { $env:KIT_RE = 'off' }
  [pscustomobject]@{ code = 0; text = 'done' }
}
function Read-TestSigning { Get-TestSigning ($env:KIT_NOW -eq 'on') ($env:KIT_NEXT -eq 'on') }
function Read-RepairScreen { Get-RepairScreen ('<InstallState state="' + $(if ($env:KIT_RE -eq 'on') { 1 } else { 0 }) + '"/>') }
function Read-SecureBoot { $env:KIT_SB -eq 'on' }
function Read-WindowsFit { Get-WindowsFit $(if ($env:KIT_EDITION) { $env:KIT_EDITION } else { 'Professional' }) 26300 1 '26H2' 'AMD64' $null }
function Read-CiPolicies { if ($env:KIT_POLICY) { [pscustomobject]@{ PolicyID = 'x'; FriendlyName = 'BC-250 driver trust'; IsSignedPolicy = $true; IsEnforced = $true; IsAuthorized = ($env:KIT_POLICY -eq 'good') } } }
function Get-BitLockerVolume { [pscustomobject]@{ MountPoint = 'C:'; VolumeStatus = $(if ($env:KIT_ENC -and -not $Calls.Contains('decrypt C:')) { 'FullyEncrypted' } else { 'FullyDecrypted' }) } }
function Disable-BitLocker { $Calls.Add('decrypt ' + $args[1]) }
$HvciKey = $env:KIT_KEY
"""


def switch(call, **env):
    key = "HKCU:\\Software\\bc250-reset-kit-test-" + uuid.uuid4().hex
    code = (LOAD + SWITCH_STUBS + "try { try { " + call + " } catch { 'STOPPED: ' + $_.Exception.Message }; 'CALLS: [' + ($Calls -join ', ') + ']'; "
            "'KEY: ' + (Get-ItemProperty -LiteralPath $HvciKey -ErrorAction SilentlyContinue).Enabled } "
            "finally { Remove-Item -LiteralPath $HvciKey -Recurse -Force -ErrorAction SilentlyContinue }; exit 0")
    done = run(code, KIT_KEY=key, **env)
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout


def readings(code, **env):
    done = run(LOAD + code, **env)
    assert done.returncode == 0, done.stdout + done.stderr
    return json.loads(done.stdout)


def test_each_reading_says_on_off_or_unknown():
    r = readings(r"""$r = [ordered]@{}
$r.mi_on = Get-MemoryIntegrity @(1, 2) 1; $r.mi_off = Get-MemoryIntegrity @(0) $null; $r.mi_unknown = Get-MemoryIntegrity $null 0
$r.re_on = Get-RepairScreen '<WindowsRE version="2.0"><InstallState state="1"/></WindowsRE>'; $r.re_off = Get-RepairScreen '<InstallState state="0"/>'; $r.re_unknown = Get-RepairScreen ''
$r.enc_off = Get-DriveEncryption @([pscustomobject]@{ MountPoint = 'C:'; VolumeStatus = 'FullyDecrypted' })
$r.enc_on = Get-DriveEncryption @([pscustomobject]@{ MountPoint = 'C:'; VolumeStatus = 'EncryptionInProgress' }, [pscustomobject]@{ MountPoint = 'D:'; VolumeStatus = 'FullyDecrypted' })
$r.enc_unknown = Get-DriveEncryption $null
$r.ts = Get-TestSigning $true $false; $r.ts_unknown = Get-TestSigning $false $null
$r | ConvertTo-Json -Depth 4""")
    state = {k: (v["now"], v["next"]) for k, v in r.items()}
    assert state == {"mi_on": ("on", "on"), "mi_off": ("off", "off"), "mi_unknown": ("unknown", "off"),
                     "re_on": ("on", "on"), "re_off": ("off", "off"), "re_unknown": ("unknown", "unknown"),
                     "enc_off": ("off", "off"), "enc_on": ("on", "on"), "enc_unknown": ("unknown", "unknown"),
                     "ts": ("on", "off"), "ts_unknown": ("off", "unknown")}
    assert r["enc_on"]["note"] == "C: EncryptionInProgress"
    assert (r["mi_on"]["needed"], r["enc_off"]["needed"], r["re_on"]["needed"], r["ts"]["needed"]) == ("off", "off", "on", "")


def test_a_backup_drive_is_another_disk_or_stick_with_a_file_system():
    r = readings(r"""$v = @(
  [pscustomobject]@{ DriveLetter = 'C'; FileSystemLabel = ''; FileSystem = 'NTFS'; DriveType = 'Fixed'; Size = 1000GB; SizeRemaining = 600GB },
  [pscustomobject]@{ DriveLetter = 'E'; FileSystemLabel = 'BACKUP'; FileSystem = 'exFAT'; DriveType = 'Removable'; Size = 64GB; SizeRemaining = 57.2GB },
  [pscustomobject]@{ DriveLetter = [char]0; FileSystemLabel = ''; FileSystem = 'FAT32'; DriveType = 'Fixed'; Size = 200MB; SizeRemaining = 100MB },
  [pscustomobject]@{ DriveLetter = 'D'; FileSystemLabel = 'GAME'; FileSystem = 'UDF'; DriveType = 'CD-ROM'; Size = 4GB; SizeRemaining = 0 },
  [pscustomobject]@{ DriveLetter = 'F'; FileSystemLabel = ''; FileSystem = ''; DriveType = 'Removable'; Size = 0; SizeRemaining = 0 })
[pscustomobject]@{ with = @(Get-BackupDrives $v 'C:'); alone = @(Get-BackupDrives @($v[0], $v[2]) 'C:') } | ConvertTo-Json -Depth 4""")
    assert r["with"] == [{"letter": "E", "label": "BACKUP", "free_gb": 57.2}] and r["alone"] == []


def test_without_a_backup_drive_the_list_is_gray_under_the_red_line():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="0"/>'), (Get-TestSigning $true $true))
$d = @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 })
[pscustomobject]@{ none = @(Get-CheckLines $p @()); one = @(Get-CheckLines $p $d) } | ConvertTo-Json -Depth 4""")
    none, one = r["none"], r["one"]
    assert none[0] == {"text": "No drive connected, tool not available.", "color": "Red"}
    settings = [line for line in none if line["text"][:1] in "1234" and line["text"]]
    assert len(settings) == 4 and all(line["color"] == "DarkGray" for line in settings)
    drive = {tag: [line for line in lines if line["text"].startswith("5")][0] for tag, lines in (("none", none), ("one", one))}
    assert drive["none"]["color"] == "Red" and " off " in drive["none"]["text"] and "on by itself when a drive is connected" in drive["none"]["text"]
    assert not any(line["color"] == "Red" for line in one)
    assert drive["one"]["color"] == "Green" and " on " in drive["one"]["text"] and "E: BACKUP, 57.2 GB free" in drive["one"]["text"]
    colors = {line["text"][0]: line["color"] for line in one if line["text"][:1] in "1234" and line["text"]}
    assert colors == {"1": "Green", "2": "Green", "3": "Yellow", "4": "Gray"}       # the repair screen is off, and on is needed
    assert "needed: on" in [line["text"] for line in one if line["text"].startswith("3")][0]


def test_no_switch_works_without_a_backup_drive():
    for call in ("Set-MemoryIntegrity 'on'", "Set-DriveEncryption 'off'", "Set-RepairScreen 'off'", "Set-TestSigning 'on' $false"):
        said = switch(call, KIT_NOW="off", KIT_NEXT="off", KIT_RE="on", KIT_ENC="1")
        assert "STOPPED: No drive connected, tool not available. Nothing changed." in said and "CALLS: []" in said and "KEY: \n" in said + "\n", call + said


def test_a_switch_takes_on_or_off_only():
    said = switch("Set-TestSigning 'maybe' $false", KIT_DRIVE="1")
    assert "STOPPED: say on or off. Nothing changed." in said and "CALLS: []" in said


def test_test_signing_goes_off_only_when_windows_can_still_load_the_driver():
    off = "Set-TestSigning 'off' $false"
    for env in ({}, {"KIT_SB": "on"}, {"KIT_POLICY": "good"}, {"KIT_SB": "on", "KIT_POLICY": "listed"}):
        said = switch(off, KIT_DRIVE="1", KIT_NOW="on", KIT_NEXT="on", **env)
        assert "STOPPED: with test signing off, Windows would not load the GPU driver" in said and "CALLS: []" in said, said
    said = switch(off, KIT_DRIVE="1", KIT_NOW="on", KIT_NEXT="on", KIT_SB="on", KIT_POLICY="good")
    assert "CALLS: [bcdedit.exe /set {current} testsigning off]" in said and "STOPPED" not in said and "forced past" not in said, said
    assert "after: test signing is set off for the next start. Restart the board for it." in said and "To undo: reset-kit.ps1 test-signing on." in said
    forced = switch("Set-TestSigning 'off' $true", KIT_DRIVE="1", KIT_NOW="on", KIT_NEXT="on")
    assert "CALLS: [bcdedit.exe /set {current} testsigning off]" in forced and "forced past: Secure Boot is not on." in forced


def test_test_signing_goes_on_without_a_condition_and_not_twice():
    said = switch("Set-TestSigning 'on' $false", KIT_DRIVE="1", KIT_NOW="off", KIT_NEXT="off")
    assert "CALLS: [bcdedit.exe /set {current} testsigning on]" in said and "To undo: reset-kit.ps1 test-signing off." in said, said
    again = switch("Set-TestSigning 'on' $false", KIT_DRIVE="1", KIT_NOW="off", KIT_NEXT="on")
    assert "already. Nothing changed." in again and "CALLS: []" in again


def test_memory_integrity_is_set_for_the_next_start():
    on = switch("Set-MemoryIntegrity 'on'", KIT_DRIVE="1")
    assert "KEY: 1" in on and "Windows may refuse the GPU driver" in on and "To undo: reset-kit.ps1 memory-integrity off." in on, on
    off = switch("Set-MemoryIntegrity 'on'; Set-MemoryIntegrity 'off'", KIT_DRIVE="1")
    assert "KEY: 0" in off and "after: memory integrity is set off for the next start." in off
    assert "already. Nothing changed." in switch("Set-MemoryIntegrity 'off'", KIT_DRIVE="1")


def test_the_repair_screen_switch_uses_windows_own_tool():
    said = switch("Set-RepairScreen 'off'", KIT_DRIVE="1", KIT_RE="on")
    assert "CALLS: [reagentc.exe /disable]" in said and "needs a Windows 11 USB stick" in said and "To undo: reset-kit.ps1 repair-screen on." in said, said
    assert "CALLS: [reagentc.exe /enable]" in switch("Set-RepairScreen 'on'", KIT_DRIVE="1", KIT_RE="off")
    assert "CALLS: []" in switch("Set-RepairScreen 'on'", KIT_DRIVE="1", KIT_RE="on")


def test_drive_encryption_only_goes_off():
    said = switch("Set-DriveEncryption 'on'", KIT_DRIVE="1")
    assert "STOPPED: Drive encryption cannot be turned on here." in said and "Nothing changed." in said and "CALLS: []" in said
    said = switch("Set-DriveEncryption 'off'", KIT_DRIVE="1", KIT_ENC="1")
    assert "CALLS: [decrypt C:]" in said and "before: C: FullyEncrypted" in said, said
    assert "off already. Nothing changed." in switch("Set-DriveEncryption 'off'", KIT_DRIVE="1")


def test_the_policy_has_the_name_the_install_looks_for():
    line = "$TrustPolicyName = 'BC-250 driver trust'"
    assert line in SCRIPT.read_text(encoding="utf-8") and line in (ROOT / "install.ps1").read_text(encoding="utf-8")


def test_checks_reads_this_computer_and_names_the_five_points():
    done = kit("checks")
    assert done.returncode in (0, 1), done.stdout + done.stderr
    for name in ("Memory integrity", "Drive encryption", "Windows repair screen", "Test signing"):
        assert name in done.stdout, name
    assert "   Windows                 " in done.stdout
    assert "Backup drive            on " in done.stdout or "Backup drive            off " in done.stdout
    if "Backup drive            off " in done.stdout:
        assert done.returncode == 1
    assert ("No drive connected, tool not available." in done.stdout) == ("Backup drive            off " in done.stdout)


def test_a_choice_of_the_menu_asks_runs_or_only_explains():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true))
$enc = @($p[0], (Get-DriveEncryption @([pscustomobject]@{ MountPoint = 'C:'; VolumeStatus = 'FullyEncrypted' })), $p[2], (Get-TestSigning $true $null))
$d = @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 })
$r = [ordered]@{}
foreach ($a in '1', '2', '3', '4', '5', 's', 'w', 'r', '', 'q', 'x', 'z', 't') { $r["drive_$a"] = Get-MenuAction $a $p $d; $r["none_$a"] = Get-MenuAction $a $p @() }
$r.enc_2 = Get-MenuAction '2' $enc $d; $r.unknown_4 = Get-MenuAction '4' $enc $d
$r | ConvertTo-Json -Depth 4""")
    run_ = {k: (v["question"], v["arguments"]) for k, v in r.items() if v["kind"] == "run"}
    assert run_ == {"drive_1": ("Memory integrity: switch it ON? This changes the board.", ["memory-integrity", "on"]),
                    "drive_3": ("Windows repair screen: switch it OFF? This changes the board.", ["repair-screen", "off"]),
                    "drive_4": ("Test signing: switch it OFF? This changes the board.", ["test-signing", "off"]),
                    "drive_s": ("Save the board to E:\\bc250-reset? It changes nothing on the board.", ["save", "E:\\bc250-reset"]),
                    "drive_x": ("Reset Windows now, with Keep my files? Every installed program and game goes. There is no undo.", ["reset", "yes"]),
                    "enc_2": ("Drive encryption: switch it OFF? This changes the board.", ["drive-encryption", "off"])}
    # Drive encryption does not go on, and the backup drive is not turned by hand: both only explain themselves.
    assert r["drive_2"]["kind"] == "message" and r["drive_2"]["text"].startswith("Drive encryption cannot be turned on here.")
    assert r["drive_5"]["kind"] == "message" and "on by itself, because a drive is connected" in r["drive_5"]["text"]
    assert r["none_5"]["kind"] == "message" and "cannot be turned by hand" in r["none_5"]["text"]
    # Without a backup drive every switch and the save answer with the red line.
    for key in ("none_1", "none_2", "none_3", "none_4", "none_s", "none_x"):
        assert (r[key]["kind"], r[key]["text"], r[key]["color"]) == ("message", "No drive connected, tool not available.", "Red"), key
    assert r["unknown_4"]["kind"] == "message" and "could not be read" in r["unknown_4"]["text"]
    assert {k: v["kind"] for k, v in r.items() if k[-1] in "wrq" or k.endswith("_")} == {
        "drive_w": "way-back", "none_w": "way-back", "drive_r": "read", "none_r": "read", "drive_": "read", "none_": "read", "drive_q": "quit", "none_q": "quit"}
    assert r["drive_z"]["text"] == "'Z' is not in the list" and r["none_z"]["text"] == "'Z' is not in the list"
    assert r["drive_t"]["kind"] == "steps" and r["none_t"]["kind"] == "steps"           # the checklist only reads, so it needs no drive


# ---- the checklist ------------------------------------------------------------------------------------------------
STEPS = r"""$now = [datetime]'2026-12-24T12:00:00'
function Board($Change) {
  $r = @{ now = $now; windows = (Get-WindowsFit 'Professional' 26300 10253 '26H2' 'AMD64' $null); drives = @(); saved = $null; restore = $null; bundle = $null; esp = $true; sbl_line = ''; sbl_knows = $false; keys = @(); secure_line = ''; secure_boot = $null
          secure_on = $false; policy_files = @(); policies = @(); installed = [datetime]'2026-12-01T10:00:00'; sshd = 'Running'; gpu = 'BC-250 GPU (bc250-windows-driver) 40.7.216.122'; gpu_service = 'Running'
          points = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true)) }
  foreach ($e in $Change.GetEnumerator()) { $r[$e.Key] = $e.Value }        # not .Keys: one of the readings is named keys
  [pscustomobject]$r
}
function Merge($A, $B) { $m = @{}; foreach ($e in $A.GetEnumerator()) { $m[$e.Key] = $e.Value }; foreach ($e in $B.GetEnumerator()) { $m[$e.Key] = $e.Value }; $m }
$ready = @{ drives = @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 }); bundle = [pscustomobject]@{ version = '0.7.216.122-bc250.4'; files = 91; wrong = 0 }
            saved = [pscustomobject]@{ folder = 'E:\bc250-reset\20261224-110000-before-reset'; time = [datetime]'2026-12-24T11:00:00'; files = 300; not_copied = 0 }
            restore = [pscustomobject]@{ time = [datetime]'2026-12-24T10:30:00'; text = 'before the keys' } }
$one = $ready + @{ sbl_line = 'bc250=1 err=0x0'; sbl_knows = $true }
$two = $one + @{ keys = @('pk.esl', 'kek.esl', 'db.esl'); secure_line = 'state=on once=1'; secure_boot = $true }
$good = [pscustomobject]@{ PolicyID = 'x'; FriendlyName = 'BC-250 driver trust'; IsSignedPolicy = $true; IsEnforced = $true; IsAuthorized = $true }
$three = $two + @{ policy_files = @('{B43F4373}'); secure_on = $true; policies = @($good) }
$four = $three + @{ installed = [datetime]'2026-12-24T11:40:00' }
$five = $four + @{ points = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $false $false)) }
$cases = [ordered]@{ bare = @{}; ready = $ready; one = $one; two = $two; three = $three; four = $four; five = $five
  old_restore = (Merge $ready @{ restore = [pscustomobject]@{ time = [datetime]'2026-12-22T10:00:00'; text = 'old' } })
  broken_bundle = (Merge $ready @{ bundle = [pscustomobject]@{ version = 'x'; files = 91; wrong = 2 } })
  no_esp = (Merge $one @{ esp = $false })
  basic_display = (Merge $five @{ gpu = 'Microsoft Basic Display Adapter 10.0'; gpu_service = 'Stopped' })
  home = (Merge $ready @{ windows = (Get-WindowsFit 'Core' 26300 1 '26H2' 'AMD64' $null) })
  enterprise = (Merge $ready @{ windows = (Get-WindowsFit 'Enterprise' 26300 1 '26H2' 'AMD64' $null) }) }
$out = [ordered]@{}
foreach ($name in $cases.Keys) {
  $s = Get-Steps (Board $cases[$name])
  $out[$name] = [pscustomobject]@{ next = $s.next; marks = @($s.sections | ForEach-Object { (@($_.checks | ForEach-Object { if ($null -eq $_.done) { '?' } elseif ($_.done) { 'x' } else { '.' } }) -join '') }) }
}
$out.lines = @(Get-StepLines (Get-Steps (Board $two)) | ForEach-Object { $_.text })
$out | ConvertTo-Json -Depth 5"""


def test_the_checklist_ticks_each_step_by_its_proof_and_names_the_next():
    r = readings(STEPS)
    marks = {k: " ".join(v["marks"]) for k, v in r.items() if k != "lines"}
    assert marks == {"bare": "x...xxx? .. ... ... ? x..x",         # no drive, no saved copy, no restore point, outside a bundle
                     "ready": "xxxxxxxx .. ... ... . x..x",
                     "one": "xxxxxxxx xx ... ... . x..x",
                     "two": "xxxxxxxx xx xxx ... . x..x",
                     "three": "xxxxxxxx xx xxx xxx . x..x",
                     "four": "xxxxxxxx xx xxx xxx x x..x",
                     "five": "xxxxxxxx xx xxx xxx x xxxx",
                     "old_restore": "xxx.xxxx .. ... ... . x..x",
                     "broken_bundle": "xxxxxxx. .. ... ... . x..x",
                     "no_esp": "xxxxxxxx x? ?.. ??. . x..x",        # the EFI partition was not found: its lines are not read, not open
                     "basic_display": "xxxxxxxx xx xxx xxx x xxx.",
                     "home": ".xxxxxxx .. ... ... . x..x",          # Windows 11 Home: the first line stays open
                     "enterprise": "?xxxxxxx .. ... ... . x..x"}     # an edition we did not try: not known
    assert {k: v["next"] for k, v in r.items() if k != "lines"} == {
        "bare": "Step 1: the new bc250-sbl.efi", "ready": "Step 1: the new bc250-sbl.efi", "one": "Step 2: the keys, and one start with the answer",
        "two": "Step 3: the policy, and the answer at every start", "three": "Step 4: Reset this PC", "four": "Step 5: after the reset", "five": "",
        "old_restore": "Step 1: the new bc250-sbl.efi", "broken_bundle": "Step 1: the new bc250-sbl.efi", "no_esp": "Step 1: the new bc250-sbl.efi",
        "basic_display": "Step 5: after the reset", "home": "Step 1: the new bc250-sbl.efi", "enterprise": "Step 1: the new bc250-sbl.efi"}
    lines = r["lines"]
    assert "  [x] bc250-sbl.efi gave the Secure Boot answer in this start" in lines and "        state=on once=1" in lines
    assert "  [ ] secure.on is on the EFI partition" in lines and lines[-1] == "Next: Step 3: the policy, and the answer at every start"
    assert "Step 6: the three game series. Not read here: Win Game Benchmark has the reports." in lines


def test_steps_reads_this_computer_and_changes_nothing():
    done = kit("steps")
    assert done.returncode == 0, done.stdout + done.stderr
    for title in ("Before a step", "Step 1: the new bc250-sbl.efi", "Step 5: after the reset"):
        assert title in done.stdout, title
    assert "Next: " in done.stdout or "Every step that can be read here is done." in done.stdout


def test_windows_fits_only_as_windows_11_24h2_or_later_and_not_home():
    r = readings(r"""$may = [datetime]'2026-06-10'; $old = [datetime]'2026-03-12'
$c = [ordered]@{
  pro = Get-WindowsFit 'Professional' 26300 10253 '26H2' 'AMD64' $null
  pro_24h2_updated = Get-WindowsFit 'Professional' 26100 9000 '24H2' 'AMD64' $may
  pro_24h2_old_update = Get-WindowsFit 'Professional' 26100 3000 '24H2' 'AMD64' $old
  pro_24h2_no_update = Get-WindowsFit 'Professional' 26200 1 '25H2' 'AMD64' $null
  home = Get-WindowsFit 'Core' 26300 1 '26H2' 'AMD64' $null
  home_one_language = Get-WindowsFit 'CoreSingleLanguage' 26300 1 '26H2' 'AMD64' $null
  pro_23h2 = Get-WindowsFit 'Professional' 22631 5000 '23H2' 'AMD64' $may
  windows_10 = Get-WindowsFit 'Professional' 19045 6000 '22H2' 'AMD64' $may
  enterprise = Get-WindowsFit 'Enterprise' 26300 1 '26H2' 'AMD64' $null
  ltsc = Get-WindowsFit 'EnterpriseS' 26100 9000 '24H2' 'AMD64' $may
  iot = Get-WindowsFit 'IoTEnterprise' 26300 1 '26H2' 'AMD64' $null
  education = Get-WindowsFit 'Education' 26300 1 '26H2' 'AMD64' $null
  workstation = Get-WindowsFit 'ProfessionalWorkstation' 26300 1 '26H2' 'AMD64' $null
  se = Get-WindowsFit 'CloudEdition' 26300 1 '26H2' 'AMD64' $null
  arm = Get-WindowsFit 'Professional' 26300 1 '26H2' 'ARM64' $null
  pro_26h1_no_update = Get-WindowsFit 'Professional' 28020 1 '26H1' 'AMD64' $null
  pro_26h1_updated = Get-WindowsFit 'Professional' 28020 3805 '26H1' 'AMD64' $may }
$c | ConvertTo-Json -Depth 3""")
    done = {k: v["done"] for k, v in r.items()}
    assert done == {"pro": True, "pro_24h2_updated": True, "pro_24h2_old_update": None, "pro_24h2_no_update": None,
                    "home": False, "home_one_language": False, "pro_23h2": False, "windows_10": False,
                    "enterprise": None, "ltsc": None, "iot": None, "education": None, "workstation": None, "se": None, "arm": None,
                    "pro_26h1_no_update": None, "pro_26h1_updated": True}
    assert r["pro"]["detail"] == "Windows 11 Pro 26H2, build 26300.10253" and r["ltsc"]["detail"].startswith("Windows 11 Enterprise LTSC 24H2")
    assert r["home"]["detail"] == "Windows 11 Home 26H2, build 26300.1 does not take our policy. It needs another edition."
    assert r["windows_10"]["detail"] == "Windows Pro 22H2, build 19045.6000 is older than Windows 11. It cannot work."
    assert "older than Windows 11, version 24H2" in r["pro_23h2"]["detail"] and "We tried Pro only." in r["enterprise"]["detail"]
    assert "The newest update here is of 12-03-2026." in r["pro_24h2_old_update"]["detail"] and "not listed" in r["pro_24h2_no_update"]["detail"]


def test_the_list_says_whether_this_windows_fits():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true))
$d = @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 })
[pscustomobject]@{ pro = @(Get-CheckLines $p $d (Get-WindowsFit 'Professional' 26300 10253 '26H2' 'AMD64' $null))[0]
  home = @(Get-CheckLines $p $d (Get-WindowsFit 'Core' 26300 1 '26H2' 'AMD64' $null))[0]
  other = @(Get-CheckLines $p $d (Get-WindowsFit 'Education' 26300 1 '26H2' 'AMD64' $null))[0] } | ConvertTo-Json -Depth 3""")
    assert r["pro"] == {"text": "   Windows                 Windows 11 Pro 26H2, build 26300.10253, fits", "color": "Green"}
    assert r["home"]["color"] == "Red" and "Windows 11 Home 26H2, build 26300.1 does not take our policy" in r["home"]["text"]
    assert r["other"]["color"] == "Yellow" and "We tried Pro only." in r["other"]["text"]


def test_test_signing_stays_on_when_this_windows_cannot_take_the_policy():
    said = switch("Set-TestSigning 'off' $false", KIT_DRIVE="1", KIT_NOW="on", KIT_NEXT="on", KIT_SB="on", KIT_POLICY="good", KIT_EDITION="Core")
    assert "STOPPED: with test signing off, Windows would not load the GPU driver" in said and "Windows 11 Home 26H2, build 26300.1 does not take our policy" in said and "CALLS: []" in said, said


# ---- the reset itself ---------------------------------------------------------------------------------------------
# Windows' reset method is never called here. Start-WindowsReset is replaced wherever a test goes that far, and the
# real one refuses on any computer but a BC-250.
BOARDS = STEPS.split("$cases = ")[0]
RESET_STUBS = r"""
$Calls = New-Object System.Collections.Generic.List[string]
function Test-Admin { $env:KIT_ADMIN -ne 'no' }
function Read-Board {
  $b = Merge $(if ($env:KIT_STEPS -eq 'open') { $ready } else { $three }) @{ board = $env:KIT_BOARD }
  Board (Merge $b @{ saved = [pscustomobject]@{ folder = $env:KIT_SAVED; time = [datetime]'2026-12-24T11:00:00'; files = 300; not_copied = 0 } })
}
function Read-Host { $Calls.Add('asked'); $env:KIT_TYPED }
function Invoke-Capture([string[]]$Arguments) { $Calls.Add('capture ' + ($Arguments -join ' ')); 'captured: stand-in' }
function Start-WindowsReset([string]$AnswerFile) { $Calls.Add('windows reset'); $env:KIT_WINDOWS }
function Invoke-Ssh([string]$Dir) { $Calls.Add('ssh'); 'the SSH server runs' }
$LogDir = $env:KIT_LOGS
"""


def reset(tmp_path, call="Invoke-Reset $env:KIT_ANSWER ($env:KIT_FORCE -eq 'yes')", **env):
    folder = tmp_path / "backup drive" / "20261224-110000-before-reset"
    folder.mkdir(parents=True, exist_ok=True)
    code = (LOAD + BOARDS + RESET_STUBS + "try { " + call + " } catch { 'STOPPED: ' + $_.Exception.Message }; 'CALLS: [' + ($Calls -join ', ') + ']'; "
            "'FAILED: ' + [bool]$Failed; exit 0")
    done = run(code, **{"KIT_SAVED": folder, "KIT_LOGS": tmp_path / "logs", "KIT_BOARD": "ASRock AMD BC-250", "KIT_WINDOWS": "returned 0", **env})
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout, folder


def test_the_reset_starts_only_from_a_ready_board():
    r = readings(BOARDS + r"""$bc = Merge $three @{ board = 'ASRock AMD BC-250' }
$copy = { param($time, $holes) [pscustomobject]@{ folder = 'E:\x'; time = [datetime]$time; files = 300; not_copied = $holes } }
$points = { param($repair, $volumes) @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption $volumes), (Get-RepairScreen ('<InstallState state="' + $repair + '"/>')), (Get-TestSigning $true $true)) }
$cases = [ordered]@{ ready = $bc; laptop = (Merge $three @{ board = 'LENOVO 21KC' }); no_name = $three
  no_drive = (Merge $bc @{ drives = @() }); no_copy = (Merge $bc @{ saved = $null })
  old_copy = (Merge $bc @{ saved = (& $copy '2026-12-24T05:59:00' 0) }); new_copy = (Merge $bc @{ saved = (& $copy '2026-12-24T06:01:00' 0) })
  holes = (Merge $bc @{ saved = (& $copy '2026-12-24T11:00:00' 2) })
  no_repair = (Merge $bc @{ points = (& $points 0 @()) })
  encrypted = (Merge $bc @{ points = (& $points 1 @([pscustomobject]@{ MountPoint = 'C:'; VolumeStatus = 'FullyEncrypted' })) })
  home = (Merge $bc @{ windows = (Get-WindowsFit 'Core' 26300 1 '26H2' 'AMD64' $null) })
  no_steps = (Merge $ready @{ board = 'ASRock AMD BC-250' }); two_steps = (Merge $two @{ board = 'ASRock AMD BC-250' }) }
$out = [ordered]@{}
foreach ($name in $cases.Keys) { $out[$name] = (@(Get-ResetProblems (Board $cases[$name]) | ForEach-Object { $(if ($_.steps) { 'steps: ' } else { 'stop: ' }) + $_.text }) -join ' | ') }
$out | ConvertTo-Json""")
    assert r["ready"] == "" and r["new_copy"] == ""
    assert r["laptop"] == "stop: This computer is not a BC-250: 'LENOVO 21KC'." and r["no_name"] == "stop: This computer is not a BC-250: ''."
    assert r["no_drive"] == "stop: No backup drive is connected."
    assert r["no_copy"] == "stop: No saved copy of the board is on the backup drive. Make it with 'save'."
    assert r["old_copy"] == "stop: The saved copy is of 24-12-2026 05:59, older than 6 hours. Make a new one with 'save'."
    assert r["holes"] == "stop: The saved copy misses 2 files. Make a new one with 'save'."
    assert r["no_repair"] == "stop: Windows' repair screen is not on. The reset runs in it: reset-kit.ps1 repair-screen on."
    assert r["encrypted"] == "stop: Drive encryption is not off: reset-kit.ps1 drive-encryption off."
    assert r["home"].startswith("stop: Windows 11 Home 26H2, build 26300.1 does not take our policy.")
    # The three steps before the reset are the only lines that -Force passes.
    assert r["no_steps"].count("steps: ") == 3 and "stop: " not in r["no_steps"] and "'Step 1: the new bc250-sbl.efi' is not done." in r["no_steps"]
    assert r["two_steps"] == "steps: 'Step 3: the policy, and the answer at every start' is not done. Without it the reset does not make Windows trust our policy."


def test_the_reset_asks_for_a_yes_and_then_calls_windows_once(tmp_path):
    out, folder = reset(tmp_path, KIT_TYPED="no")
    assert "CALLS: [asked]" in out and "No yes was given. Nothing changed." in out and "FAILED: False" in out
    assert "What goes: every installed program and game" in out and "There is no undo." in out
    assert not (folder.parent / "AFTER-THE-RESET.cmd").exists() and not (folder / "reset-kit.ps1").exists()

    out, folder = reset(tmp_path, KIT_TYPED="yes")
    capture = f"capture before-reset -Folder {folder}\\capture"
    assert f"CALLS: [asked, {capture}, windows reset]" in out and "FAILED: False" in out
    assert "Windows' answer: returned 0" in out and "Windows took the reset. It restarts by itself" in out
    # What the step after the reset needs is on the backup drive before Windows is asked.
    assert (folder.parent / "AFTER-THE-RESET.cmd").read_text(encoding="ascii").count("20261224-110000-before-reset\\reset-kit.ps1") == 1
    assert (folder / "reset-kit.ps1").read_bytes() == SCRIPT.read_bytes() and (folder / "capture.ps1").is_file()
    log = (folder / "reset-log.txt").read_text(encoding="utf-8")
    assert "asking Windows for the reset" in log and "Windows took the reset." in log and "No yes was given." in log    # both runs are in it
    assert f"double-click AFTER-THE-RESET.cmd" in log and str(folder.parent) in log

    out, _ = reset(tmp_path, KIT_ANSWER="yes")                    # the menu asked already
    assert f"CALLS: [{capture}, windows reset]" in out


def test_the_reset_says_so_when_windows_does_not_take_it(tmp_path):
    out, _ = reset(tmp_path, KIT_ANSWER="yes", KIT_WINDOWS="failed: Access denied")
    assert "Windows' answer: failed: Access denied" in out and "Windows did not confirm the reset." in out and "FAILED: True" in out
    assert "Windows took the reset" not in out and "is still there" not in out
    out, _ = reset(tmp_path, KIT_ANSWER="yes", KIT_WINDOWS="no answer within 2 minutes")
    assert "FAILED: True" in out and "The task bc250-reset-kit-reset is still there. It has no trigger and starts only by hand." in out


def test_the_reset_refuses_and_force_passes_the_steps_only(tmp_path):
    out, folder = reset(tmp_path, KIT_ANSWER="yes", KIT_STEPS="open")
    assert "STOPPED: the reset does not start." in out and "Nothing changed. -Force starts it all the same." in out and "CALLS: []" in out
    assert not (folder / "reset-log.txt").exists()
    out, _ = reset(tmp_path, KIT_ANSWER="yes", KIT_STEPS="open", KIT_FORCE="yes")
    assert out.count("forced past: ") == 3 and "windows reset]" in out
    for force in ("", "yes"):
        out, _ = reset(tmp_path, KIT_ANSWER="yes", KIT_BOARD="LENOVO 21KC", KIT_FORCE=force)
        assert "STOPPED: the reset does not start. This computer is not a BC-250: 'LENOVO 21KC'. Nothing changed." in out and "CALLS: []" in out
        assert "-Force starts it" not in out
    out, _ = reset(tmp_path, KIT_ANSWER="yes", KIT_ADMIN="no")
    assert "STOPPED: run this in an administrator PowerShell. Nothing changed." in out and "CALLS: []" in out


def test_the_reset_is_windows_own_method_that_keeps_the_users_files(tmp_path):
    text = SCRIPT.read_text(encoding="utf-8")
    assert "$ResetMethod = 'doWipePersistUserDataMethod'" in text and "MDM_RemoteWipe" in text
    for other in ("doWipeMethod", "doWipeProtected", "doWipeCloud", "doWipePersistProvisionedData"):
        assert other not in text, other                           # those remove the user's files too
    r = readings("[ordered]@{ code = $ResetCode.Replace('RESET-METHOD', $ResetMethod).Replace('RESET-ANSWER', 'C:\\x\\answer.txt') } | ConvertTo-Json")
    assert "'doWipePersistUserDataMethod'" in r["code"] and "RESET-" not in r["code"] and r["code"].count("C:\\x\\answer.txt") == 2
    # The real call refuses on this computer, before it makes its task. The task commands are replaced all the same.
    done = run(LOAD + "function Register-ScheduledTask { 'REGISTERED' }; function Start-ScheduledTask { 'STARTED' }; function Start-Sleep { }; "
               "try { Start-WindowsReset $env:KIT_ANSWER_FILE } catch { 'STOPPED: ' + $_.Exception.Message }", KIT_ANSWER_FILE=tmp_path / "answer.txt")
    assert "STOPPED: this computer is not a BC-250. Nothing changed." in done.stdout and "REGISTERED" not in done.stdout and "STARTED" not in done.stdout


def test_the_starter_for_after_the_reset_finds_its_folder_from_any_place(tmp_path):
    r = readings("[ordered]@{ lines = @(Get-AfterCmd '20261224-110000-before-reset') } | ConvertTo-Json")
    lines = r["lines"]
    assert lines[0] == "@echo off" and "Start-Process powershell -Verb RunAs -ArgumentList" in lines[-1]
    # The same line with the start replaced by a print: the arguments as the new window would get them.
    place = tmp_path / "backup drive"
    place.mkdir()
    (place / "print.cmd").write_text("\r\n".join(lines).replace("Start-Process powershell -Verb RunAs -ArgumentList", "Write-Output") + "\r\n", encoding="ascii")
    done = subprocess.run(["cmd", "/c", str(place / "print.cmd")], capture_output=True, text=True, timeout=120, cwd=str(tmp_path))
    assert done.stdout.split() != [] and done.stdout.strip().splitlines() == [
        "-NoProfile", "-ExecutionPolicy", "Bypass", "-NoExit", "-File", f'"{place}\\20261224-110000-before-reset\\reset-kit.ps1"', "after-reset"], done.stdout + done.stderr


def test_after_the_reset_one_step_puts_ssh_back_saves_the_logs_and_shows_the_checklist(tmp_path):
    out, folder = reset(tmp_path, call="Invoke-AfterReset $env:KIT_SAVED")
    assert "CALLS: [ssh, capture after-reset -Reset -Hours 48]" in out
    for line in ("the SSH server runs", "captured: stand-in", "Step 5: after the reset", "Next: Step 4: Reset this PC"):
        assert line in out, line
    log = (folder / "reset-log.txt").read_text(encoding="utf-8")
    assert "reset-kit.ps1 after-reset, " in log and "the SSH server runs" in log and "Next: Step 4: Reset this PC" in log
    out, _ = reset(tmp_path, call="Invoke-AfterReset ($env:KIT_SAVED + '-gone')")
    assert "STOPPED: the saved folder" in out and "CALLS: []" in out


# ---- does the board still hold ------------------------------------------------------------------------------------
# Every line is judged from readings made up here. One reading changes per case, so each line is shown to open by
# its own reading and by no other.
HOLDS = r"""$line = 'version=0.3.0 bc250=1 already=0 pm=1 stub=1 dropped=1 pstates=8 cpus=16 c2=0x414 err=0x0 cores=already mask=0xFF>0x100 smu=0x100 guard=0 found=0 vram=off uma=8192'
$entries = @([pscustomobject]@{ path = '\EFI\BC250\BC250-SBL.EFI'; there = $true }, [pscustomobject]@{ path = '\EFI\MICROSOFT\BOOT\BOOTMGFW.EFI'; there = $true })
function Board($Change) {
  $r = @{ sbl_line = $line; bundle_facts = [pscustomobject]@{ sys_hash = 'cc'; thumbprint = 'CD9A'; sbl_hash = 'bb'; sbl_version = '0.3.0' }; installed = [pscustomobject]@{ version = '0.7.216.122-bc250.5'; sys_hash = 'cc' }
          esp = $true; esp_files = @('bc250-sbl.efi', 'bc250-sbl-previous.efi', 'cores.on', 'keys\pk.esl', 'policy.txt'); sbl_hash = 'BB'; boot_entries = $entries; threads = 16
          gpu = 'BC-250 GPU (bc250-windows-driver) 40.7.216.122'; gpu_status = 'OK'; gpu_service = 'Running'; gpu_hash = 'CC'; cus = 38; gpu_limit = 1800
          picture = [pscustomobject]@{ width = 1920; height = 1080; hertz = 60 }; sound = [pscustomobject]@{ device = 'OK'; outputs = @('Digital Output (High Definition Audio Device)'); driver = $true }
          problems = @('Standard PS/2 Keyboard', 'Microsoft PS/2 Mouse', 'PCI Encryption/Decryption Controller'); gpu_packages = @('bc250kmd.inf 40.7.216.122'); certificates = @('CD9A', 'CD9A')
          dead_services = @(); dead_programs = @(); dead_startup = @(); dead_rules = @(); pending = '' }
  foreach ($e in $Change.GetEnumerator()) { $r[$e.Key] = $e.Value }
  [pscustomobject]$r
}
$snd = { param($device, $outputs, $driver) [pscustomobject]@{ device = $device; outputs = $outputs; driver = $driver } }
$cases = [ordered]@{ good = @{}
  sbl_error = @{ sbl_line = $line.Replace('err=0x0', 'err=0x3') }; no_sbl = @{ sbl_line = '' }; older_sbl = @{ sbl_line = $line.Replace('0.3.0', '0.2.2') }; other_sbl_file = @{ sbl_hash = 'ZZ' }
  twelve_threads = @{ threads = 12 }; no_tables = @{ sbl_line = $line.Replace('stub=1', 'stub=0') }
  device_error = @{ gpu_status = 'Error' }; service_stopped = @{ gpu_service = 'Stopped' }; other_driver_file = @{ gpu_hash = 'DD' }; no_record = @{ installed = $null }
  bundle_newer = @{ bundle_facts = [pscustomobject]@{ sys_hash = 'ee'; thumbprint = 'CD9A'; sbl_hash = 'bb'; sbl_version = '0.3.0' } }
  thirty_cus = @{ cus = 30 }; cus_unread = @{ cus = $null }; limit_2000 = @{ gpu_limit = 2000 }; limit_unread = @{ gpu_limit = $null }; memory_4096 = @{ sbl_line = $line.Replace('uma=8192', 'uma=4096') }
  picture_720 = @{ picture = [pscustomobject]@{ width = 1280; height = 720; hertz = 60 } }; picture_30hz = @{ picture = [pscustomobject]@{ width = 1920; height = 1080; hertz = 30 } }; picture_unread = @{ picture = $null }
  no_output = @{ sound = (& $snd 'OK' @() $true) }; no_sound_device = @{ sound = (& $snd '' @('x') $true) }; sound_driver_off = @{ sound = (& $snd 'OK' @('x') $false) }; sound_log_unread = @{ sound = (& $snd 'OK' @('x') $null) }
  new_problem = @{ problems = @('Standard PS/2 Keyboard', 'USB Composite Device') }; no_problem = @{ problems = @() }; problems_unread = @{ problems = $null }
  old_efi_file = @{ esp_files = @('bc250-sbl.efi', 'bc250acpi.efi', 'bc250acpi-previous.efi') }; no_esp = @{ esp = $false; esp_files = $null; boot_entries = $null }
  test_entry = @{ boot_entries = @($entries) + @([pscustomobject]@{ path = '\EFI\bc250\bc250-sbl-test.efi'; there = $true }) }; entry_file_gone = @{ boot_entries = @($entries[0], [pscustomobject]@{ path = '\EFI\old\old.efi'; there = $false }) }
  no_entry_of_ours = @{ boot_entries = @($entries[1]) }
  two_gpu_drivers = @{ gpu_packages = @('bc250kmd.inf 40.7.216.122', 'u0409671.inf 31.0.21921.1000') }; no_gpu_driver = @{ gpu_packages = @() }; amd_gpu_driver = @{ gpu_packages = @('u0409671.inf 31.0.21921.1000') }
  older_certificate = @{ certificates = @('CD9A', 'BEEF') }; no_certificate = @{ certificates = @() }
  dead_service = @{ dead_services = @('Rockstar Service') }; dead_program = @{ dead_programs = @('AMD_Chipset_Drivers') }; dead_startup = @{ dead_startup = @('GalaxyClient (starts with Windows)') }
  dead_rule = @{ dead_rules = @('rottr.exe') }; restart_waits = @{ pending = '2 file change(s)' }; outside_a_bundle = @{ bundle_facts = $null } }
$out = [ordered]@{}
foreach ($name in $cases.Keys) {
  $h = Get-Holds (Board $cases[$name])
  $out[$name] = [pscustomobject]@{ open = $h.open; unread = $h.unread; total = $h.total; marks = (@($h.sections | ForEach-Object { (@($_.checks | ForEach-Object { if ($null -eq $_.done) { '?' } elseif ($_.done) { 'x' } else { '.' } }) -join '') }) -join ' ') }
}
$out.good_lines = @(Get-HoldLines (Get-Holds (Board @{})) | ForEach-Object { $_.text })
$out.old_lines = @(Get-HoldLines (Get-Holds (Board $cases.old_efi_file)) | ForEach-Object { $_.text })
$out.unread_lines = @(Get-HoldLines (Get-Holds (Board $cases.cus_unread)) | ForEach-Object { $_.text })
$out.newer_lines = @(Get-HoldLines (Get-Holds (Board $cases.bundle_newer)) | ForEach-Object { $_.text })
$out | ConvertTo-Json -Depth 5"""
# The lines in their order: ten of the board at work, nine of what an older install leaves.
WORKS = ("sbl ran", "sbl of the bundle", "threads", "gpu", "cus", "limit", "memory", "picture", "sound", "problems")
LEFT = ("efi files", "boot entries", "driver store", "certificate", "services", "programs", "startup", "rules", "restart")


def marks(**other):
    """All lines done, but the named ones: 'gpu': '.' opens that line, '?' leaves it unread."""
    assert set(other) <= set(WORKS + LEFT), other
    return "".join(other.get(n, "x") for n in WORKS) + " " + "".join(other.get(n, "x") for n in LEFT)


def test_each_line_of_the_board_opens_by_its_own_reading_only():
    r = readings(HOLDS)
    want = {"good": {}, "sbl_error": {"sbl ran": "."}, "older_sbl": {"sbl of the bundle": "."}, "other_sbl_file": {"sbl of the bundle": "."},
            "no_sbl": {"sbl ran": ".", "sbl of the bundle": ".", "threads": ".", "memory": "?"},
            "twelve_threads": {"threads": "."}, "no_tables": {"threads": "."},
            "device_error": {"gpu": "."}, "service_stopped": {"gpu": "."}, "other_driver_file": {"gpu": "."}, "no_record": {"gpu": "?"}, "bundle_newer": {},
            "thirty_cus": {"cus": "."}, "cus_unread": {"cus": "?"}, "limit_2000": {"limit": "."}, "limit_unread": {"limit": "?"}, "memory_4096": {"memory": "."},
            "picture_720": {"picture": "."}, "picture_30hz": {"picture": "."}, "picture_unread": {"picture": "?"},
            "no_output": {"sound": "."}, "no_sound_device": {"sound": "."}, "sound_driver_off": {"sound": "."}, "sound_log_unread": {"sound": "?"},
            "new_problem": {"problems": "."}, "no_problem": {}, "problems_unread": {"problems": "?"},
            "old_efi_file": {"efi files": "."}, "no_esp": {"sbl of the bundle": "?", "efi files": "?", "boot entries": "?"},
            "test_entry": {"boot entries": "."}, "entry_file_gone": {"boot entries": "."}, "no_entry_of_ours": {"boot entries": "."},
            "two_gpu_drivers": {"driver store": "."}, "no_gpu_driver": {"driver store": "."}, "amd_gpu_driver": {"driver store": "."},
            "older_certificate": {"certificate": "."}, "no_certificate": {"certificate": "."},
            "dead_service": {"services": "."}, "dead_program": {"programs": "."}, "dead_startup": {"startup": "."}, "dead_rule": {"rules": "."}, "restart_waits": {"restart": "."},
            "outside_a_bundle": {"sbl of the bundle": "?", "certificate": "?"}}
    cases = {k: v for k, v in r.items() if not k.endswith("_lines")}
    assert {k: v["marks"] for k, v in cases.items()} == {k: marks(**v) for k, v in want.items()}
    for name, case in cases.items():
        assert (case["total"], case["open"], case["unread"]) == (19, case["marks"].count("."), case["marks"].count("?")), name


def test_the_board_holds_only_when_no_line_is_open_and_none_is_unread():
    r = readings(HOLDS)
    assert r["good_lines"][0] == "The board works as before" and "Nothing is left of an older install" in r["good_lines"]
    assert r["good_lines"][-1] == "The board holds: 19 of 19 lines."
    assert "  [x] The driver counted 38 CUs" in r["good_lines"] and "        38 counted" in r["good_lines"]
    assert "        device OK, output: Digital Output (High Definition Audio Device), the driver's part ready. Whether you hear it is not read here." in r["good_lines"]
    assert "  [ ] The EFI partition holds no file of an older install" in r["old_lines"] and "        bc250acpi.efi, bc250acpi-previous.efi" in r["old_lines"]
    assert r["old_lines"][-1] == "The board does NOT hold: 1 of 19 lines are open, 0 could not be read."
    # A line that was not read is no pass.
    assert "  [?] The driver counted 38 CUs" in r["unread_lines"] and r["unread_lines"][-1] == "The board does NOT hold: 0 of 19 lines are open, 1 could not be read."
    # A bundle with a newer build of the driver than the installed one: the board holds, and the line says so.
    assert any(line.endswith("build 0.7.216.122-bc250.5. This bundle holds another build of the driver: not installed.") for line in r["newer_lines"])
    assert r["newer_lines"][-1] == "The board holds: 19 of 19 lines."


def test_the_readers_of_the_drivers_own_lines_and_of_a_command():
    r = readings(r"""$log = @('  226      2.154 cumode: applied 40 CUs (36 counted), reason 0', 'x', '  301      9.100 cumode: applied 40 CUs (38 counted), reason 0, consistent 1')
$dpm = @('idle: 500 MHz', '13:21:16.616 dpm  500 MHz  820 mV  want 1000 cap 1500 max 1800 throttle', '13:21:17.616 dpm  500 MHz  820 mV  want 1000 cap 1800 max 1800 throttle')
$efi = [byte[]](@(1, 2, 0) + [Text.Encoding]::ASCII.GetBytes('0.3.0') + @(0, 7) + [Text.Encoding]::ASCII.GetBytes('10.0.0.1') + @(0))
$bcd = @('identifier              {fwbootmgr}', 'displayorder            {7db04bcc-f3c1-11f1-a6da-de87615674ab}', '                        {bootmgr}',
         'Bezeichner              {7db04bcc-f3c1-11f1-a6da-de87615674ab}', 'device                  partition=\Device\HarddiskVolume1', 'Pfad                    \EFI\BC250\BC250-SBL.EFI', 'description             BC-250 ACPI fix',
         'path                    \EFI\MICROSOFT\BOOT\BOOTMGFW.EFI', 'description             a text with \EFI\in it')
$gone = Join-Path $env:SystemRoot 'no-such-folder\gone.exe'
[ordered]@{ cus = (Get-CuCount $log); no_cus = ($null -eq (Get-CuCount @('nothing'))); no_log = ($null -eq (Get-CuCount $null))
  limit = (Get-GpuLimit $dpm); no_limit = ($null -eq (Get-GpuLimit @('idle')))
  version = (Get-ProgramVersion $efi); no_version = (Get-ProgramVersion ([byte[]](1, 2, 3)))
  paths = @(Get-BootPaths $bcd); no_paths = @(Get-BootPaths @()).Count
  field = (Get-StatusField 'version=0.3.0 bc250=1 pstates=8 err=0x0 uma=8192' 'err'); short = (Get-StatusField 'pstates=8 states=2' 'states'); none = (Get-StatusField 'a=1' 'b')
  quoted = (Get-Target '"C:\Program Files\A B\run.exe" --quiet'); bare = (Get-Target 'C:\Program Files\A B\run.exe /x'); plain = (Get-Target 'winget uninstall --id x')
  driver = (Get-DriverFile '\SystemRoot\System32\drivers\x.sys'); short_driver = (Get-DriverFile 'System32\drivers\x.sys'); nt_driver = (Get-DriverFile '\??\C:\x\y.sys')
  gone = (Test-Gone $gone); there = (Test-Gone $env:SystemRoot); no_path = (Test-Gone 'winget uninstall --id x'); empty = (Test-Gone '') } | ConvertTo-Json -Depth 4""")
    windows = os.environ["SystemRoot"]
    assert r == {"cus": 38, "no_cus": True, "no_log": True, "limit": 1800, "no_limit": True, "version": "0.3.0", "no_version": "",
                 "paths": ["\\EFI\\BC250\\BC250-SBL.EFI", "\\EFI\\MICROSOFT\\BOOT\\BOOTMGFW.EFI"], "no_paths": 0,
                 "field": "0x0", "short": "2", "none": "",
                 "quoted": "C:\\Program Files\\A B\\run.exe", "bare": "C:\\Program Files\\A B\\run.exe", "plain": "winget uninstall --id x",
                 "driver": windows + "\\System32\\drivers\\x.sys", "short_driver": windows + "\\System32\\drivers\\x.sys", "nt_driver": "C:\\x\\y.sys",
                 "gone": True, "there": False, "no_path": False, "empty": False}


def test_the_known_files_of_the_efi_partition_are_the_installers_own():
    """reset-kit.ps1 counts every other file in bc250's folder on the EFI partition as a leftover. So its list is the
    installer's: its own files, the keys and the list of policies. The former names are in neither."""
    sbl = (ROOT / "bc250-sbl" / "board" / "install.ps1").read_text(encoding="utf-8")

    def listed(name, text):
        return set(re.findall(r"'([^']+)'", re.search(r"^\$" + name + r" = @\(([^)]*)\)", text, re.M | re.S).group(1)))

    own, former = listed("Own", sbl), listed("Former", sbl)
    keys = {"keys\\" + n for n in re.findall(r"'([^']+)'", re.search(r"\$KeyNames = @\(([^)]*)\)", sbl).group(1))}
    assert "$PolicyList = '\\EFI\\bc250\\policy.txt'" in sbl and former == {"bc250acpi.efi", "bc250acpi-test.efi", "bc250acpi-previous.efi"}
    assert listed("EspKnown", SCRIPT.read_text(encoding="utf-8")) == own | keys | {"policy.txt"}


def test_the_menu_shows_whether_the_board_holds_without_a_drive():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true))
[ordered]@{ none = (Get-MenuAction 'h' $p @()).kind; drive = (Get-MenuAction 'H' $p @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 })).kind } | ConvertTo-Json""")
    assert r == {"none": "holds", "drive": "holds"}


def test_the_board_check_reads_this_computer_and_changes_nothing():
    """The readers on a computer that is no BC-250: every line gets a mark, and none of them stops the run."""
    r = readings("$h = Get-Holds (Read-Holds); [ordered]@{ total = $h.total; lines = @(Get-HoldLines $h | ForEach-Object { $_.text }) } | ConvertTo-Json -Depth 4")
    assert r["total"] == 19 and r["lines"][0] == "The board works as before" and r["lines"][-1].startswith("The board ")
    assert sum(line.startswith(("  [x] ", "  [ ] ", "  [?] ")) for line in r["lines"]) == 19


# ---- the sound test -----------------------------------------------------------------------------------------------
# The tone and the verdict are judged here. Nothing plays: the part that plays and measures runs on a board only.
SOUND = r"""$wav = New-ToneWav $ToneParts
$s = { param($Change) $r = @{ name = 'Digital Output (High Definition Audio Device)'; adapter = 'High Definition Audio Device'; volume = 1.0; mute = $false; quiet = 0.0; loud = 0.27 }
       foreach ($e in $Change.GetEnumerator()) { $r[$e.Key] = $e.Value }; [pscustomobject]$r }
$cases = [ordered]@{ good = (& $s @{}); muted = (& $s @{ mute = $true }); volume_zero = (& $s @{ volume = 0.0 }); no_signal = (& $s @{ loud = 0.0 }); faint = (& $s @{ loud = 0.004 })
  other_output = (& $s @{ name = 'Speakers (DualSense Edge Wireless Controller)' }); no_gpu_audio = (& $s @{ adapter = '' }); something_plays = (& $s @{ quiet = 0.4; loud = 0.5 }); no_output = $null }
$out = [ordered]@{ length = $wav.Length; head = [Text.Encoding]::ASCII.GetString($wav, 0, 4) + [Text.Encoding]::ASCII.GetString($wav, 8, 8); rate = [BitConverter]::ToInt32($wav, 24); channels = [BitConverter]::ToInt16($wav, 22)
  data = [BitConverter]::ToInt32($wav, 40); silent = (@($wav[44..(44 + 3 * 48000 * 4 - 1)] | Where-Object { $_ -ne 0 }).Count)
  loudest = (@(0..2000 | ForEach-Object { [Math]::Abs([BitConverter]::ToInt16($wav, 44 + (3 * 48000 + $_) * 4)) } | Measure-Object -Maximum).Maximum) }
foreach ($name in $cases.Keys) { $t = Get-SoundTest $cases[$name]; $out[$name] = [pscustomobject]@{ open = $t.open; marks = (@($t.sections[0].checks | ForEach-Object { if ($null -eq $_.done) { '?' } elseif ($_.done) { 'x' } else { '.' } }) -join ''); last = @(Get-SoundLines $t)[-1].text } }
$out.good_lines = @(Get-SoundLines (Get-SoundTest $cases.good) | ForEach-Object { $_.text })
$out | ConvertTo-Json -Depth 5"""


def test_the_tone_is_three_seconds_of_silence_and_then_three_beeps():
    r = readings(SOUND)
    samples = int(48000 * (3.0 + 3 * 0.7 + 3 * 0.5))
    assert (r["length"], r["data"], r["head"], r["rate"], r["channels"]) == (44 + samples * 4, samples * 4, "RIFFWAVEfmt ", 48000, 2)
    assert r["silent"] == 0 and 8900 <= r["loudest"] <= 9000


def test_the_sound_test_passes_only_with_the_tone_on_the_gpus_own_output():
    r = readings(SOUND)
    assert {k: (v["marks"], v["open"]) for k, v in r.items() if isinstance(v, dict)} == {
        "good": ("xxxx", 0), "muted": ("xx.x", 1), "volume_zero": ("xx.x", 1), "no_signal": ("xxx.", 1), "faint": ("xxx.", 1),
        "other_output": ("x.xx", 1), "no_gpu_audio": ("x.xx", 1), "something_plays": ("xxx?", 1), "no_output": (".", 1)}
    assert r["good"]["last"] == "The signal was there. Now your part: did three beeps come out of the display? This program cannot hear."
    assert {r[k]["last"] for k in ("muted", "no_signal", "other_output", "something_plays", "no_output")} == {"The sound test did NOT pass."}
    assert "        peak 0.27 in the beeps, 0.00 in the silence; the tone is 0.27" in r["good_lines"] and "        volume 100%" in r["good_lines"]


def test_the_menu_plays_the_tone_with_p():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true))
[ordered]@{ kind = (Get-MenuAction 'p' $p @()).kind } | ConvertTo-Json""")
    assert r == {"kind": "sound"}


# ---- the record of starts -----------------------------------------------------------------------------------------
# The events are plain lists here. A day in the record: a good restart, a slow one, a power off, a frozen restart, an
# end without a close, and two starts that stopped in or after bc250-sbl.efi.
STARTS = r"""function T($s) { [datetime]('2026-12-24T' + $s) }
function Rec($n, $step, $flags, $s) { [pscustomobject]@{ n = $n; step = $step; flags = $flags; time = (T $s).AddMinutes($Shift) } }
$Shift = 0
function Day {
  [pscustomobject]@{
    ups = @((T '08:00:00'), (T '09:00:16'), (T '09:30:00'), (T '11:00:00'), (T '12:10:00'), (T '13:00:00'), (T '15:00:00'))
    downs = @((T '09:00:00'), (T '09:23:20'), (T '10:00:00'), (T '12:00:00'), (T '14:00:00'))
    reasons = @([pscustomobject]@{ time = (T '08:59:50'); kind = 'restart'; by = 'shutdown.exe' }, [pscustomobject]@{ time = (T '09:23:10'); kind = 'restart'; by = 'a.exe' },
                [pscustomobject]@{ time = (T '09:59:55'); kind = 'power off'; by = 'b.exe' }, [pscustomobject]@{ time = (T '11:59:50'); kind = 'restart'; by = 'c.exe' },
                [pscustomobject]@{ time = (T '08:10:00'); kind = 'power off'; by = 'too early' })
    close = @([pscustomobject]@{ time = (T '09:02:00'); ms = '9000' }, [pscustomobject]@{ time = (T '12:12:00'); ms = '12000' })
    usb = @([pscustomobject]@{ time = (T '08:00:03'); model = 'STICK' }, [pscustomobject]@{ time = (T '08:30:00'); model = 'DISK' }, [pscustomobject]@{ time = (T '08:31:00'); model = 'DISK' },
            [pscustomobject]@{ time = (T '09:10:00'); model = 'LATE' })
    ours = @([pscustomobject]@{ time = (T '11:20:00'); name = 'install-tidy' }, [pscustomobject]@{ time = (T '11:10:00'); name = 'install-persist' },
             [pscustomobject]@{ time = (T '11:30:00'); name = 'install-tidy' }, [pscustomobject]@{ time = (T '12:05:00'); name = 'after-the-close' })
    sbl = @((Rec 1 4 4 '08:59:58'), (Rec 2 4 4 '09:00:14'), (Rec 3 3 0x0E '10:59:45'), (Rec 4 4 5 '10:59:58'), (Rec 5 3 0x0E '12:09:45'), (Rec 6 4 5 '12:09:58'),
            (Rec 7 1 4 '12:30:00'), (Rec 8 4 4 '12:40:00'), (Rec 9 3 0x14 '12:59:40'), (Rec 10 4 4 '12:59:58'), (Rec 11 4 0 '14:59:58'))
  }
}
function Short($rows) { @($rows | Sort-Object started | ForEach-Object { '{0}|{1}|{2}|up {3}|away {4}|ms {5}|usb {6}|ours {7}|lost {8}|sbl {9}|{10}' -f $_.started.Substring(11), $_.how, $_.by, $_.up_min, $_.away_s, $_.close_ms, $_.usb_disk, $_.ours, $_.power_lost, $_.sbl_start, $_.verdict }) }
"""


def test_each_end_of_windows_is_a_row_with_the_start_after_it():
    r = readings(STARTS + r"""$rows = @(Get-StartRows (Day)); $Shift = 60; $moved = @(Get-StartRows (Day)); $Shift = 7; $odd = @(Get-StartRows (Day))
$none = Day; $none.sbl = @(); $bare = @(Get-StartRows $none)
[ordered]@{ rows = @(Short $rows); moved = ((Short $moved) -join '/') -eq ((Short $rows) -join '/'); odd = @(Short $odd)[3]; bare = @(Short $bare)[3]; bare_count = $bare.Count
  one = @(Get-StartRows ([pscustomobject]@{ ups = @((T '08:00:00')); downs = @(); reasons = @(); close = @(); usb = @(); ours = @(); sbl = @() })).Count
  columns = (@($rows[0].PSObject.Properties.Name) -join ',') -eq ($StartColumns -join ',') } | ConvertTo-Json -Depth 4""")
    assert r["rows"] == [
        "08:00:00|restart|shutdown.exe|up 60|away 16|ms 9000|usb DISK + STICK|ours |lost no|sbl 2|good",          # back in 16 s
        "09:00:16|restart|a.exe|up 23|away 400|ms |usb LATE|ours |lost |sbl |slow",                               # later than 60 s, and no record of that start
        "09:30:00|power off|b.exe|up 30|away 3600|ms |usb |ours |lost yes|sbl 4|",                                 # a power off has no verdict
        "11:00:00|restart|c.exe|up 60|away 600|ms 12000|usb |ours install-persist, install-tidy|lost yes|sbl 6|frozen",  # the core unlock ran again
        "12:10:00|no close||up |away |ms |usb |ours |lost no|sbl 10|",                                           # a VRAM restart is no lost power
        "12:30:00|stopped in sbl||up |away |ms |usb |ours |lost |sbl 7|hung",
        "12:40:00|stopped after sbl||up |away |ms |usb |ours |lost |sbl 8|hung",
        "13:00:00|close||up 60|away 3600|ms |usb |ours |lost |sbl 11|"]                                            # no reason logged, and no cores.on: not known
    # the BIOS clock in another time zone gives the same rows. A clock that is off by minutes is not trusted.
    # what our programs did between a close and the next start belongs to no row
    assert r["moved"] is True and r["odd"] == "11:00:00|restart|c.exe|up 60|away 600|ms 12000|usb |ours install-persist, install-tidy|lost |sbl |slow"
    assert r["bare"] == r["odd"] and r["bare_count"] == 6 and r["one"] == 0 and r["columns"] is True


def test_our_own_actions_are_read_from_the_names_of_their_logs():
    """The name of a log holds the action and its time. status and holds only read, so they are no action. A copy of the
    boot entries is made before each change of them."""
    r = readings(r"""$a = @(Get-OurActions @('install-persist-20261224-132629.log', 'install-status-20261224-132616.log', 'reset-kit-holds-20261224-134817.log', 'reset-kit-sound-20261224-140026.log',
  'install-tidy-20261224-143040.log', 'starts.csv', 'notes.log', 'install-test-20261399-000000.log') @('bcd-20261224-132630.bcd', 'bcd-20261224-132630-firmware.txt', 'former-20261224-143040'))
[ordered]@{ found = @($a | ForEach-Object { $_.name + ' ' + $_.time.ToString('HH:mm:ss') }); none = @(Get-OurActions @() $null).Count } | ConvertTo-Json""")
    assert r == {"found": ["install-persist 13:26:29", "reset-kit-sound 14:00:26", "install-tidy 14:30:40", "boot-entries 13:26:30"], "none": 0}


def test_the_start_log_is_read_as_bc250_sbl_writes_it():
    r = readings(r"""function Bytes($count, $next, $records) {
  $b = New-Object byte[] 392; [Text.Encoding]::ASCII.GetBytes('B25L').CopyTo($b, 0); $b[4] = 1; $b[5] = $count; $b[6] = $next
  foreach ($x in $records) { $o = 8 + 24 * $x[0]; [BitConverter]::GetBytes([uint32]$x[1]).CopyTo($b, $o); $b[$o + 4] = $x[2]; $b[$o + 13] = $x[3]
    [BitConverter]::GetBytes([uint16]2026).CopyTo($b, $o + 14); $b[$o + 16] = 12; $b[$o + 17] = 24; $b[$o + 18] = $x[4]; $b[$o + 19] = 5; $b[$o + 20] = 9 }
  ,$b
}
$two = Bytes 2 2 @(@(0, 187, 3, 0x0E, 14), @(1, 188, 4, 5, 15))
$full = Bytes 16 3 @(@(3, 300, 4, 4, 1), @(2, 315, 4, 4, 23)); $bad = Bytes 1 1 @(, @(0, 1, 4, 4, 1)); $bad[0] = 0x58; $old = Bytes 1 1 @(, @(0, 1, 4, 4, 1)); $old[4] = 2
$wrong = Bytes 1 1 @(, @(0, 1, 4, 4, 1)); $wrong[16 + 8] = 13
[ordered]@{ two = @(Get-StartLog $two | ForEach-Object { '{0} {1} {2} {3}' -f $_.n, $_.step, $_.flags, $_.time.ToString('yyyy-MM-dd HH:mm:ss') })
  oldest = @(Get-StartLog $full)[0].n; newest = @(Get-StartLog $full)[-1].n; count = @(Get-StartLog $full).Count
  bad = @(Get-StartLog $bad).Count; layout = @(Get-StartLog $old).Count; short = @(Get-StartLog ([byte[]](1, 2, 3))).Count; none = @(Get-StartLog $null).Count; month = @(Get-StartLog $wrong).Count } | ConvertTo-Json -Depth 4""")
    # the oldest record is the one after the newest. A record without a date is left out.
    assert r == {"two": ["187 3 14 2026-12-24 14:05:09", "188 4 5 2026-12-24 15:05:09"], "oldest": 300, "newest": 315, "count": 2,
                 "bad": 0, "layout": 0, "short": 0, "none": 0, "month": 0}


def test_the_record_keeps_the_rows_that_the_logs_no_longer_hold(tmp_path):
    """Windows' log rolls over and the start log holds 16 starts: the file is what lasts. A row that is in the file and
    in the logs keeps what it has and takes what it lacked, and its verdict follows."""
    file = tmp_path / "logs" / "starts.csv"
    r = readings(STARTS + r"""$StartsFile = $env:KIT_STARTS
$script:events = Day; function Read-StartEvents { $script:events }
$first = @(Update-Starts); $text = [IO.File]::ReadAllText($StartsFile)
$later = Day; $later.ups = @($later.ups | Select-Object -Last 2) + (T '16:00:16'); $later.downs = @((T '14:00:00'), (T '16:00:00')); $later.sbl = @()
$later.reasons = @([pscustomobject]@{ time = (T '15:59:50'); kind = 'restart'; by = 'd.exe' }); $script:events = $later
$second = @(Update-Starts)
$known = [pscustomobject]@{ started = '2026-12-24 09:00:16'; power_lost = 'yes'; by = 'not this' }
$merged = @(Merge-StartRows $first @($known, $null, [pscustomobject]@{ started = '' }))
[ordered]@{ first = $first.Count; header = ($text -split "\r?\n")[0]; second = @(Short $second | Select-Object -Last 2); count = $second.Count; again = @(Update-Starts).Count
  filled = @(Short $merged)[1]; merged = $merged.Count; file_rows = @(Import-Csv -LiteralPath $StartsFile).Count } | ConvertTo-Json -Depth 4""", KIT_STARTS=file)
    assert r["first"] == 8 and r["header"] == '"started","ended","how","by","up_min","close_ms","usb_disk","ours","next_start","away_s","power_lost","sbl_start","verdict"'
    assert r["second"] == ["13:00:00|close||up 60|away 3600|ms |usb |ours |lost |sbl 11|", "15:00:00|restart|d.exe|up 60|away 16|ms |usb |ours |lost |sbl |good"]
    assert r["count"] == 9 and r["again"] == 9 and r["file_rows"] == 9
    assert r["merged"] == 8 and r["filled"] == "09:00:16|restart|a.exe|up 23|away 400|ms |usb LATE|ours |lost yes|sbl |frozen"


def test_the_list_counts_the_restarts_and_names_the_ones_that_were_not_good():
    r = readings(STARTS + r"""$rows = @(Get-StartRows (Day)); $l = @(Get-StartLines $rows 3)
[ordered]@{ lines = @($l | ForEach-Object { $_.text }); colors = @($l | ForEach-Object { $_.color }); summary = (Get-StartSummary $rows)
  empty = @(Get-StartLines @() | ForEach-Object { $_.text }); good = @(Get-StartLines @($rows[0]) | ForEach-Object { $_.color })[1]; none = (Get-StartSummary @()) } | ConvertTo-Json -Depth 4""")
    assert r["lines"][:7] == ["Ends and starts of Windows on record: 8, from 2026-12-24 08:00:00",
                              "  restarts: 3. Good 1, slow 1, frozen 1. A good one was back in 16 to 16 seconds.",
                              "  power offs: 1",
                              "  ends without a close: 1. A hard reset, a power cut or a crash while Windows ran.",
                              "  starts that stopped in or after bc250-sbl.efi: 2",
                              "  restarts with a USB disk connected: 2, not good 1. Without one: 1, not good 1.",
                              "  restarts after an action of ours in that session: 1, not good 1. Without one: 2, not good 1."]
    assert r["lines"][7:11] == ["", "Every restart that was not good:",
                                "  2026-12-24 09:23:20  restart           SLOW    up 23 min, next start after 400 s, USB disk connected, by a.exe",
                                "  2026-12-24 12:00:00  restart           FROZEN  up 60 min, next start after 600 s, the power was lost, by c.exe, our actions before it: install-persist, install-tidy"]
    assert r["lines"][11:13] == ["", "The last 3:"] and r["lines"][13] == "  2026-12-24 12:30:00  stopped in sbl    HUNG"
    assert r["lines"][15] == "  2026-12-24 14:00:00  close                     up 60 min, next start after 3600 s" and r["lines"][-1].startswith("All rows: ")
    assert r["colors"][1] == "Yellow" and r["colors"][4] == "Red" and r["colors"][9:11] == ["Yellow", "Red"] and r["good"] == "Green"
    assert r["summary"] == "Starts on record: 8. Restarts 3: 1 good, 1 slow, 1 frozen. The action starts lists them."
    assert r["empty"] == ["No end or start of Windows is on record yet."] and r["none"].startswith("Starts on record: 0.")


def test_the_menu_lists_the_starts_with_l():
    r = readings(r"""$p = @((Get-MemoryIntegrity @(0) $null), (Get-DriveEncryption @()), (Get-RepairScreen '<InstallState state="1"/>'), (Get-TestSigning $true $true))
[ordered]@{ none = (Get-MenuAction 'l' $p @()).kind; drive = (Get-MenuAction 'L' $p @([pscustomobject]@{ letter = 'E'; label = 'BACKUP'; free_gb = 57.2 })).kind } | ConvertTo-Json""")
    assert r == {"none": "starts", "drive": "starts"}


def test_the_record_reads_this_computer_and_writes_its_own_file_only(tmp_path):
    """The readers on a computer that is no BC-250: Windows' own logs give rows or none, and nothing stops the run."""
    file = tmp_path / "starts.csv"
    r = readings(r"""$StartsFile = $env:KIT_STARTS; $e = Read-StartEvents; $rows = @(Update-Starts)
[ordered]@{ lists = (@($e.PSObject.Properties.Name) -join ','); rows = $rows.Count; first = @(Get-StartLines $rows | ForEach-Object { $_.text })[0]; file = [IO.File]::Exists($StartsFile)
  reads = ($StartReads -join ',') } | ConvertTo-Json""", KIT_STARTS=file)
    assert r["lists"] == "ups,downs,reasons,close,usb,ours,sbl" and r["reads"] == "install-status,reset-kit-holds"
    assert r["first"].startswith("Ends and starts of Windows on record: " if r["rows"] else "No end or start") and r["file"] is bool(r["rows"])
