# SPDX-License-Identifier: GPL-3.0-or-later
"""The check that the remove knows every place a release writes to."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import check_remove  # noqa: E402

INSTALL = (ROOT / "install.ps1").read_text(encoding="utf-8")
INF = r"""[DestinationDirs]
Files = 13,desktop
[Reg]
HKR,,VulkanDriverName,0x00010000,"%13%\a.json"
HKR,"CopyToVmWhenNewer",AmdgpuAdl,0x00010000,"a","b"
HKR,Parameters\DefaultsV2,CuMode,0x00010001,24
"""


def test_every_rule_names_something_install_ps1_holds():
    for _, handled in check_remove.RULES:
        assert handled is None or handled.lower() in INSTALL.lower(), handled


def test_a_known_release_passes():
    assert check_remove.check_inf(INF, INSTALL) == []
    known = {r"amdgpu-wddm\logs\games": "a.dll", "mesa_shader_cache_sf": "b.dll"}
    assert check_remove.check_places(known, INSTALL) == []


def test_a_new_place_in_a_program_is_found():
    text = r"C:\ProgramData\amdgpu-new\logs"
    data = b"\x00\x01" + text.encode("utf-16le") + b"\x00\x00"
    assert check_remove.places(data) == {text}
    assert "new place" in check_remove.check_places({text: "a.dll"}, INSTALL)[0]


def test_a_new_place_in_the_inf_is_found():
    for line in ("[DestinationDirs]\nFiles = 11", "[Reg]\nHKLM,Software\\New,A,0,1", "[Reg]\nHKR,NewKey,A,0,1",
                 "[Reg]\nHKR,,NewValue,0,1"):
        assert len(check_remove.check_inf(line, INSTALL)) == 1, line


def test_a_place_the_remove_lost_is_found():
    assert "no longer" in check_remove.check_places({"mesa_shader_cache_sf": "a.dll"}, "")[0]


def test_another_vulkan_runtime_is_found():
    assert check_remove.check_loader(["VulkanRT-X64-1.4.363.0-Installer.exe"]) == []
    assert check_remove.check_loader(["VulkanRT-X64-9.9.9.9-Installer.exe"])


def test_the_build_runs_it_before_the_zip():
    build = (ROOT / "build.ps1").read_text(encoding="utf-8")
    assert build.index("tools\\check_remove.py") < build.index("Compress-Archive -Path $Bundle")


def test_the_install_takes_windows_own_module_folders_before_it_does_anything():
    reset = "$env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')"
    assert INSTALL.index(reset) < INSTALL.index("Cert:")


def test_a_file_that_goes_at_the_restart_needs_no_second_remove():
    end = INSTALL[INSTALL.index("$later = @($left"):INSTALL.index("# ---- install: before the restart")]
    assert "elseif ($stays.Count) { Say" in end                  # only then the data folder stays
    in_use = end[end.index("elseif ($later.Count)"):]
    assert "You do not have to run remove again" in in_use
