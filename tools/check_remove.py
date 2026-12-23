# SPDX-License-Identifier: GPL-3.0-or-later
"""Does install.ps1's remove know every place that a release writes to?
    python tools/check_remove.py BUNDLE       # the bundle folder that build.ps1 makes
build.ps1 runs it on each bundle. A new release of upstream's can write to a new folder or registry key. The remove
would not know it, and it would stay on the board. This check reads the package's INF, the Vulkan loader's version
and the paths inside the driver's programs. Each place must have a rule here, and what the rule names must be in
install.ps1. A new file in a known folder needs no rule, because the remove takes whole folders.
It finds the places that a file names as text. It cannot see a path that a program puts together from short parts.
Exit code 0 when every place is known, 1 otherwise.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONTROL = r"SYSTEM\\CurrentControlSet\\Control\\"
MACHINE = r"\\Registry\\Machine\\System\\CurrentControlSet\\"

# (the text in a program, what install.ps1 must hold for it). None: the program only reads there, or it is no place.
RULES = [
    (r"(?i)(.*\\)?software\\amdgpu-wddm(\\.*)?", r"Software\amdgpu-wddm"),
    (r"(%lc)?:\\ProgramData\\amdgpu-wddm(\\.*)?", "$env:ProgramData 'amdgpu-wddm'"),
    (r"\\?amdgpu-wddm(\\(dxvk|logs\\games))?", r"AppData\Local\amdgpu-wddm"),
    (r"mesa_shader_cache", r"'AppData\Local\mesa_shader_cache'"),
    (r"mesa_shader_cache_db", r"'AppData\Local\mesa_shader_cache_db'"),
    (r"mesa_shader_cache_sf", r"'AppData\Local\mesa_shader_cache_sf'"),
    (r"C:\\BC250\\e26\\umdlogs\\.*", r"'C:\BC250\e26\umdlogs'"),
    (CONTROL + "amdgpu-wddm-board-memory", r"Control\amdgpu-wddm-board-memory'"),
    (r"SYSTEM\\CurrentControlSet\\Services\\bc250kmd(\\.*)?", "$ServiceKey"),
    (r"\\DriverData", "$DriverData 'amdgpu-wddm'"),
    (r"(?i)%?(local)?appdata%?", None),                          # the variable, without a folder
    (r"(Local|Global)\\(amdgpu-wddm|bc250)-.*", None),           # a name in memory, not a file
    (r"\.\.\\[a-z0-9]+\\[A-Za-z0-9_]+\.dll", None),              # a file of the package itself
    (r"\\bc250kmd\.sys", None),                                  # the same
    (r"\\src\\.*", None),                                        # the name of a source file
    (r"mesa_shader_stage_.*", None),                             # a line of program text
    (CONTROL + r"Session Manager\\Memory Management\\PrefetchParameters", None),
    # The two programs that name these have no function that writes to the registry.
    (r"SOFTWARE\\Microsoft\\Windows\\Windows Error Reporting\\LocalDumps", None),
    (r"Software\\Wine\\VR", None),
    (MACHINE + r"Control\\Class\\", None),
    (MACHINE + r"Services\\DXGKrnl", None),
]
# Registry keys of the INF, under the adapter, the service or the device.
INF_KEYS = {"CopyToVmWhenNewer": "CopyToVmWhenNewer", "CopyToVmWhenNewerWow64": "CopyToVmWhenNewerWow64",
            r"Parameters\DefaultsV2": r"Parameters\DefaultsV2",
            "Interrupt Management": None,        # Windows' own key for the device's interrupts
            r"Interrupt Management\MessageSignaledInterruptProperties": None}
# The Vulkan Runtime whose file names install.ps1 has in $LoaderAll. Another version can have other names.
LOADERS = {"1.4.363.0"}
PLACE = re.compile(r"(?i)amdgpu[-_]wddm|bc250|mesa_shader|appdata|programdata|servicestate|driverdata|"
                   r"software\\|currentcontrolset|\\temp\\")
TEXT8 = re.compile(rb"[\x20-\x7e]{5,300}")
TEXT16 = re.compile(rb"(?:[\x20-\x7e]\x00){5,300}")


def places(data):
    """The paths and keys that a program's bytes name as text."""
    found = {m.group().decode("latin1") for m in TEXT8.finditer(data)}
    found |= {m.group().decode("utf-16le") for m in TEXT16.finditer(data)}
    return {t for t in found if PLACE.search(t) and ("\\" in t or "mesa_shader" in t or "appdata" in t.lower())}


def check_places(named, install):
    """*named* is {text: file}. One line for each place without a rule, and for each rule install.ps1 lost."""
    problems = []
    for text, file in sorted(named.items()):
        rule = next((r for r in RULES if re.fullmatch(r[0], text)), None)
        if rule is None:
            problems.append(f"{file} names a new place: {text}")
        elif rule[1] and rule[1].lower() not in install.lower():
            problems.append(f"install.ps1 no longer removes {rule[1]}, which {file} names")
    return problems


def check_inf(inf, install):
    problems, section = [], ""
    for line in (raw.strip() for raw in inf.splitlines()):
        if not line or line.startswith(";"):
            continue
        if line.startswith("["):
            section = line.strip("[]")
        elif section == "DestinationDirs":
            if not re.search(r"=\s*13\s*(,|$)", line):       # 13 is the package's own folder in the driver store
                problems.append(f"the INF copies files outside its package folder: {line}")
        elif re.match(r"(HKLM|HKCU|HKCR|HKU)\s*,", line, re.I):
            problems.append(f"the INF writes outside its own keys: {line}")
        elif re.match(r"HKR\s*,", line, re.I):
            parts = [p.strip().strip('"') for p in line.split(",")]
            key, name = parts[1], parts[2] if len(parts) > 2 else ""
            if key:
                if key not in INF_KEYS:
                    problems.append(f"the INF writes to a new key: {key}")
                elif INF_KEYS[key] and INF_KEYS[key] not in install:
                    problems.append(f"install.ps1 no longer removes the INF's key {key}")
            elif f"'{name}'" not in install:
                problems.append(f"the INF writes a new value: {name}")
    return problems


def check_loader(names):
    found = [re.fullmatch(r"VulkanRT-X64-([0-9.]+)-Installer\.exe", n) for n in names]
    return [f"the Vulkan Runtime {m.group(1)} is new: look which files it installs, then name them in $LoaderAll"
            for m in found if m and m.group(1) not in LOADERS]


def check(bundle, install):
    named = {}
    for file in sorted(bundle.rglob("*")):
        if file.suffix.lower() in (".dll", ".sys", ".exe") and "redist" not in file.relative_to(bundle).parts:
            for text in places(file.read_bytes()):
                named.setdefault(text, file.name)
    infs = sorted((bundle / "package").glob("*.inf"))
    problems = [] if infs and named else ["the bundle has no INF or no programs"]
    for inf in infs:
        problems += check_inf(inf.read_text(encoding="utf-8-sig", errors="replace"), install)
    return len(named), problems + check_loader(p.name for p in (bundle / "redist").glob("*")) + check_places(named, install)


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 1
    count, problems = check(Path(sys.argv[1]), (ROOT / "install.ps1").read_text(encoding="utf-8"))
    for line in problems:
        print(f"  {line}")
    print(f"remove: {count} places named in the programs, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
