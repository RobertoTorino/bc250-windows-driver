# SPDX-License-Identifier: GPL-3.0-or-later
"""The project's dependencies: the overview and its checks. The list is tools/deps.toml.
    python tools/check_deps.py                # the list: every pin in it is the one its file holds
    python tools/check_deps.py --available    # is everything there: on this computer, and at its download address
    python tools/check_deps.py --newer        # is a newer version out
    python tools/check_deps.py --upstream     # what a new release of upstream's changed: the driver, our patches
    python tools/check_deps.py --cve          # is a known vulnerability reported for a version in use
    python tools/check_deps.py --all          # the five checks above
    python tools/check_deps.py --write        # writes the list as the table of the wiki's Dependencies page
The first form reads files and goes nowhere, so CI runs it. The others go over the network:
    --available   asks each download address in the list whether it answers
    --newer       asks api.github.com for a repository's newest release or tag, and pypi.org for a package's
    --upstream    asks api.github.com what changed between the pinned commit and upstream's newest release, and
                  tries our patches on that release (build.ps1 -PatchesOnly -TryCommit). --report FILE writes a
                  notice when upstream moved, which the workflow upstream.yml opens as an issue
    --cve         sends package names and versions to api.osv.dev, the OSV.dev vulnerability database
They send the names and versions of the list and of the venv's packages, and nothing else.
A newer version is a lead, not a task: the pin of upstream's driver moves only when a release changes the driver.
Exit code 0 when nothing is wrong, 1 otherwise. Wrong is: a pin that differs, something that is not there, a
download address that does not answer, and a reported vulnerability. A newer version changes no exit code.
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
import tomllib
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIST = ROOT / "tools" / "deps.toml"
PAGE = ROOT / "docs" / "dependencies.md"
BEGIN, END = "<!-- dependencies: begin -->", "<!-- dependencies: end -->"
WATCH = {"checker": "`check_deps.py --newer`", "Dependabot": "Dependabot", "by hand": "by hand"}
VENVS = (".venv-windows/Scripts/python.exe", ".venv-linux/bin/python")
_VERSION = re.compile(r"\d+(?:\.\d+)*")


def load():
    return tomllib.loads(LIST.read_text(encoding="utf-8"))["dep"]


# The list against the files. This part goes nowhere.

def check(deps):
    """One line for each pin that its file does not hold, and for each entry that is not whole."""
    problems, names = [], set()
    for dep in deps:
        name = dep.get("name", "?")
        for key in ("name", "use", "pin", "watch"):
            if not dep.get(key):
                problems.append(f"{name}: the list gives no {key}")
        if name in names:
            problems.append(f"{name}: listed twice")
        names.add(name)
        if dep.get("watch") not in WATCH:
            problems.append(f"{name}: watch is not one of {', '.join(WATCH)}")
        if dep.get("watch") == "checker" and not dep.get("newer"):
            problems.append(f"{name}: the checker watches it, but the list says not where")
        if bool(dep.get("files")) != bool(dep.get("pattern")):
            problems.append(f"{name}: files and pattern go together")
        wanted = "" if dep.get("pin") == "any" else dep.get("pin")
        for path in dep.get("files", []):
            target = ROOT / path
            if not target.is_file():
                problems.append(f"{name}: {path} is gone")
                continue
            found = re.findall(dep["pattern"], target.read_text(encoding="utf-8"), re.M)
            if not found:
                problems.append(f"{name}: {path} does not name it anymore")
            for value in sorted(set(found) - {wanted}):
                problems.append(f"{name}: {path} holds '{value}', the list says '{dep['pin']}'")
    return problems


def table(deps):
    rows = ["| Dependency | Used for | Pin | Pinned in | Newer versions |", "| --- | --- | --- | --- | --- |"]
    for dep in deps:
        where = "<br>".join(f"`{path}`" for path in dep.get("files", [])) or "not in this repository"
        pin = "any" if dep["pin"] == "any" else f"`{dep['pin']}`"
        rows.append(f"| {dep['name']} | {dep['use']} | {pin} | {where} | {WATCH[dep['watch']]} |")
    return "\n".join(rows)


def page_with(deps, text):
    if BEGIN not in text or END not in text:
        raise SystemExit(f"{PAGE.name}: the two marker lines are gone")
    return text[:text.index(BEGIN) + len(BEGIN)] + "\n" + table(deps) + "\n" + text[text.index(END):]


# The network: one function asks, so a test can answer in its place.

def fetch(address, body=None, method=None, accept="application/json"):
    """The answer as JSON, or for a HEAD request whether the address answers."""
    data = None if body is None else json.dumps(body).encode("utf-8")
    headers = {"User-Agent": "deps-check", "Accept": accept}
    if data:
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(address, data=data, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=30) as answer:
        return True if method == "HEAD" else json.load(answer)


def numbers(version):
    found = _VERSION.search(version)
    return tuple(int(part) for part in found.group(0).split(".")) if found else ()


# --available: on this computer, and at its download address.

def run(command):
    try:
        return subprocess.run(command, capture_output=True, text=True, check=False, cwd=ROOT)
    except OSError:
        return None


def venv_packages(runner=run):
    """{name: version} of the project's venv, or None when there is none."""
    for python in VENVS:
        if (ROOT / python).is_file():
            listed = runner([str(ROOT / python), "-m", "pip", "list", "--format", "json"])
            if listed and listed.returncode == 0:
                return {p["name"].lower().replace("_", "-"): p["version"] for p in json.loads(listed.stdout)}
    return None


def have(kind, packages, build, which=shutil.which, runner=run):
    """(there, words) for one 'have' of the list."""
    what, _, name = kind.partition(":")
    if what == "command":
        path = which(name)
        return bool(path), "on this computer" if path else "not on this computer"
    if what == "podman":
        if which("podman"):
            return True, "on this computer"
        inside = runner(["wsl", "--", "sh", "-c", "command -v podman"]) if which("wsl") else None
        return (True, "in WSL") if inside and inside.returncode == 0 else (False, "not on this computer, and not in WSL")
    if what == "venv":
        if packages is None:
            return False, "the project has no venv: see requirements-dev.txt"
        return (True, f"{packages[name]} in the venv") if name in packages else (False, "not in the venv")
    if what == "build":
        return build
    raise SystemExit(f"{kind}: the checker does not know this kind of 'have'")


def build_needs(which=shutil.which, runner=run):
    """What build.ps1 -Check says: the compiler, the kits and the certificate."""
    if not which("pwsh"):
        return False, "PowerShell 7 is not there, so build.ps1 -Check cannot say"
    said = runner(["pwsh", "-NoProfile", "-File", str(ROOT / "build.ps1"), "-Check"])
    if said is None:
        return False, "build.ps1 -Check did not start"
    missing = [line.split(None, 1)[1].strip() for line in said.stdout.splitlines() if line.strip().startswith("MISSING")]
    return (True, "build.ps1 -Check finds it") if said.returncode == 0 else (False, "build.ps1 -Check: " + "; ".join(missing))


def available(deps, get=fetch, packages=None, build=None, which=shutil.which, runner=run):
    """(lines, problems): each dependency the checker can find, here and at its address."""
    lines, problems = [], 0
    for dep in deps:
        parts = []
        if dep.get("have"):
            there, words = have(dep["have"], packages, build, which, runner)
            parts.append(words if there else f"MISSING: {words}")
            problems += not there
        if dep.get("address"):
            address = dep["address"].replace("{pin}", dep["pin"])
            try:
                get(address, method="HEAD", accept="*/*")
                parts.append("its download address answers")
            except OSError as error:
                parts.append(f"NO ANSWER from {address} ({error})")
                problems += 1
        if parts:
            lines.append(f"  {dep['name']}: {', '.join(parts)}")
    return lines, problems


# --newer

def newest(source, get=fetch, address=None):
    """The newest version *source* names. For "downloads", *address* is the download address with {pin}."""
    kind, _, name = source.partition(":")
    if kind == "releases":              # the newest release, a pre-release too: upstream's testers are pre-releases
        releases = get(f"https://api.github.com/repos/{name}/releases?per_page=1")
        return releases[0]["tag_name"] if releases else None
    if kind == "tags":                  # the highest version among the newest tags
        tags = [t["name"] for t in get(f"https://api.github.com/repos/{name}/tags?per_page=50")]
        plain = [t for t in tags if re.fullmatch(r"v?\d+(\.\d+)*", t)]
        return max(plain, key=numbers) if plain else None
    if kind == "downloads":             # the highest tag whose download answers: a tag can come without one
        tags = [t["name"] for t in get(f"https://api.github.com/repos/{name}/tags?per_page=50")]
        for tag in sorted((t for t in tags if re.fullmatch(r"v?\d+(\.\d+)*", t)), key=numbers, reverse=True)[:10]:
            try:
                if get(address.replace("{pin}", tag.lstrip("v")), method="HEAD"):
                    return tag
            except urllib.error.HTTPError:          # 404: that version has no download
                continue
        return None
    if kind == "pypi":
        return get(f"https://pypi.org/pypi/{name}/json")["info"]["version"]
    raise SystemExit(f"{source}: the checker does not know this kind of source")


def major_pin(pin):
    return pin.startswith("v") and pin[1:].isdigit()        # an action's major version, such as v7


def verdict(pin, found):
    """What a newest version means for a pin."""
    if found is None:
        return "nothing found"
    if pin == "any":
        return f"newest is {found}, and the project takes it"
    if pin.startswith((">", "<", "=")):
        below = re.search(r"<(\d+)", pin)
        if below and numbers(found)[:1] >= (int(below.group(1)),):
            return f"newest is {found}, which the pin {pin} keeps out"
        return f"newest is {found}, inside the pin {pin}"
    if major_pin(pin):
        return "at the pin" if numbers(found)[:1] == numbers(pin) else f"MOVED PAST THE PIN: newest is {found}"
    return "at the pin" if found.lstrip("v") == pin.lstrip("v") else f"MOVED PAST THE PIN: newest is {found}"


def newer(deps, get=fetch):
    lines = []
    for dep in deps:
        if not dep.get("newer"):
            continue
        try:
            lines.append(f"  {dep['name']}: {verdict(dep['pin'], newest(dep['newer'], get, dep.get('address')))}")
        except OSError as error:
            lines.append(f"  {dep['name']}: no answer ({error})")
    return lines


# --upstream: what a new release of upstream's changed, measured against the pin of build.ps1.

UPSTREAM = "amdgpu-wddm"                # the entry of the list that is upstream's driver
DRIVER = "driver/"                      # upstream's folder with the driver's source
KERNEL = "driver/kmd/"                  # in it, the folder of the kernel driver, which we build
FIRMWARE = "tools/firmware/"            # upstream's folder with the firmware's list


def build_value(name):
    """A value build.ps1 names, such as Commit."""
    found = re.search(rf"^\${name} = '([^']+)'", (ROOT / "build.ps1").read_text(encoding="utf-8"), re.M)
    if not found:
        raise SystemExit(f"build.ps1 names no ${name}")
    return found.group(1)


def patched_files():
    """The files of upstream's that the patches change."""
    found = set()
    for patch in sorted((ROOT / "patches").glob("*.patch")):
        found |= set(re.findall(r"^\+\+\+ b/(\S+)", patch.read_bytes().decode("utf-8", "replace"), re.M))
    return found


def try_patches(commit, runner=run):
    """(apply, words): build.ps1 -PatchesOnly against another commit of upstream's. apply is False only when a patch
    does not apply, and None when the check itself failed, such as on the download or on unpacking."""
    if not shutil.which("pwsh"):
        return None, "not tried: PowerShell 7 is not there"
    said = runner(["pwsh", "-NoProfile", "-File", str(ROOT / "build.ps1"), "-PatchesOnly", "-TryCommit", commit])
    if said is None:
        return None, "not tried: build.ps1 did not start"
    if said.returncode == 0:
        return True, "every patch still applies"
    said_plain = re.sub(r"\x1b\[[0-9;]*m", "", said.stdout + said.stderr)     # PowerShell colors its errors
    failed = re.search(r"([\w.-]+\.patch) does not apply", said_plain)
    if failed:
        return False, f"{failed.group(1)} does not apply anymore"
    return None, "not known: build.ps1 stopped before it could tell"


def upstream(deps, get=fetch, patches=try_patches):
    """(lines, report): what changed between the pin and upstream's newest release. report is the text of a notice
    in Markdown, with its title as the first line, or None when upstream is at the pin."""
    dep = next(d for d in deps if d["name"] == UPSTREAM)
    repo, pin, commit = dep["newer"].partition(":")[2], dep["pin"], build_value("Commit")
    try:
        releases = get(f"https://api.github.com/repos/{repo}/releases?per_page=1")
        if not releases or releases[0]["tag_name"] == pin:
            return [f"  {UPSTREAM}: at the pin {pin}, nothing changed"], None
        tag = releases[0]["tag_name"]
        if not re.fullmatch(r"[A-Za-z0-9._+-]{1,80}", tag):         # the tag goes into addresses and a title
            return [f"  {UPSTREAM}: the newest release has a tag this check does not take"], None
        head = get(f"https://api.github.com/repos/{repo}/commits/{tag}")["sha"]
        files, commits, whole = [], 0, True
        for page in range(1, 31):
            part = get(f"https://api.github.com/repos/{repo}/compare/{commit}...{head}?per_page=100&page={page}")
            commits = part.get("total_commits", commits)
            files += [f["filename"] for f in part.get("files", [])]
            if len(part.get("files", [])) < 100:
                break
        else:
            whole = False
    except OSError as error:
        return [f"  {UPSTREAM}: no answer ({error})"], None
    if not re.fullmatch(r"[0-9a-f]{40}", head):
        return [f"  {UPSTREAM}: the newest release names no commit this check takes"], None
    files = sorted(set(files))
    driver = [f for f in files if f.startswith(DRIVER)]
    ours = sorted(patched_files() & set(files))
    firmware = [f for f in files if f.startswith(FIRMWARE)]
    apply, words = patches(head)
    count = f"{len(files)}" if whole else f"at least {len(files)}"
    facts = [f"upstream moved from {pin} to {tag}, published {str(releases[0].get('published_at', '?'))[:10]}",
             f"{commits} commits, {count} files changed",
             f"{len(driver)} changed files in upstream's {DRIVER}, the driver's source, "
             f"{len([f for f in driver if f.startswith(KERNEL)])} of them in {KERNEL}, the kernel driver",
             f"{len(ours)} changed files that our patches change too" + (": " + ", ".join(ours) if ours else ""),
             f"the firmware's list: {'changed' if firmware else 'not changed'}",
             f"our patches on the new release: {words}"]
    if not driver:
        verdict_ = "The driver's source did not change. By the project's rule the pin stays."
    elif apply is False:
        verdict_ = "The driver's source changed, and our patches need work before the pin can move."
    else:
        verdict_ = "The driver's source changed. The pin can move after a look at what changed."
    lines = [f"  {UPSTREAM}: UPSTREAM MOVED"] + [f"    {fact}" for fact in facts] + [f"    {verdict_}"]
    report = "\n".join([f"Upstream moved to {tag}", "", *[f"- {fact}" for fact in facts], "", verdict_, "",
                        f"The release: https://github.com/{repo}/releases/tag/{tag}",
                        f"The changes: https://github.com/{repo}/compare/{commit}...{head}", "",
                        "This notice is a lead. `python tools/check_deps.py --upstream` gives the same facts.", ""])
    return lines, report

# --cve: OSV.dev, which gathers the CVE and GitHub advisories of open-source packages.

def versions_in_use(deps, packages, get=fetch):
    """(label, ecosystem, package, version) for everything OSV.dev can be asked about, and what it cannot."""
    asked, skipped = [], []
    listed = set()
    for dep in deps:
        if not dep.get("cve"):
            continue
        ecosystem, _, package = dep["cve"].partition(":")
        if ecosystem == "PyPI":
            listed.add(package)
            if packages and package in packages:
                asked.append((dep["name"], ecosystem, package, packages[package]))
            else:
                skipped.append(f"{dep['name']}: not in the venv, so no version to ask about")
        elif major_pin(dep["pin"]):                          # an action: the version its major tag gives now
            try:
                found = newest(dep["newer"], get)
            except OSError as error:
                skipped.append(f"{dep['name']}: no answer ({error})")
                continue
            if found and numbers(found)[:1] == numbers(dep["pin"]):
                asked.append((dep["name"], ecosystem, package, found.lstrip("v")))
            else:
                skipped.append(f"{dep['name']}: the newest release is past the pin, so its version is not known")
        else:
            asked.append((dep["name"], ecosystem, package, dep["pin"]))
    for package, version in sorted((packages or {}).items()):   # what the listed packages brought into the venv
        if package not in listed:
            asked.append((f"{package} (in the venv)", "PyPI", package, version))
    return asked, skipped


def cve(deps, packages, get=fetch):
    """(lines, found): each reported vulnerability of a version in use."""
    asked, lines = versions_in_use(deps, packages, get)
    lines = [f"  {line}" for line in lines]
    queries = [{"package": {"name": package, "ecosystem": ecosystem}, "version": version}
               for _label, ecosystem, package, version in asked]
    try:
        results = get("https://api.osv.dev/v1/querybatch", body={"queries": queries})["results"] if queries else []
    except OSError as error:
        return lines + [f"  no answer from OSV.dev ({error})"], 1
    found = 0
    for (label, _ecosystem, _package, version), result in zip(asked, results):
        for vuln in result.get("vulns", []):
            found += 1
            try:
                detail = get(f"https://api.osv.dev/v1/vulns/{vuln['id']}")
            except OSError:
                detail = {}
            names = ", ".join([vuln["id"], *[a for a in detail.get("aliases", []) if a.startswith("CVE-")]])
            lines.append(f"  FOUND in {label} {version}: {names}: {detail.get('summary', 'no summary')}")
    lines.append(f"  {len(asked)} versions asked about, {found} vulnerabilities reported")
    return lines, found


NOT_ASKED = ("OSV.dev knows open-source packages. It is not asked about the compiler, the kits, PowerShell, git, "
             "podman, Fedora, OpenJDK, the fonts, upstream's driver or the firmware.")


def main():
    parser = argparse.ArgumentParser(description="The project's dependencies: the overview and its checks.")
    parser.add_argument("--available", action="store_true", help="is everything there, here and at its address")
    parser.add_argument("--newer", action="store_true", help="is a newer version out")
    parser.add_argument("--cve", action="store_true", help="is a known vulnerability reported")
    parser.add_argument("--upstream", action="store_true", help="what a new release of upstream's changed")
    parser.add_argument("--report", metavar="FILE", help="with --upstream: write a notice here when upstream moved")
    parser.add_argument("--all", action="store_true", help="the list, --available, --newer, --upstream and --cve")
    parser.add_argument("--write", action="store_true", help="write the table of the wiki's Dependencies page")
    args = parser.parse_args()
    deps = load()
    if args.write:
        PAGE.write_text(page_with(deps, PAGE.read_text(encoding="utf-8")), encoding="utf-8", newline="\n")
        print(f"wrote the table in {PAGE.relative_to(ROOT).as_posix()}")
    problems = check(deps)
    if PAGE.is_file() and page_with(deps, PAGE.read_text(encoding="utf-8")) != PAGE.read_text(encoding="utf-8"):
        problems.append(f"{PAGE.relative_to(ROOT).as_posix()}: the table is not the list's, run --write")
    print("the list:")
    width = max(len(dep["name"]) for dep in deps)
    for dep in deps:
        print(f"  {dep['name']:<{width}}  {dep['pin']:<42}  {', '.join(dep.get('files', [])) or '-'}")
    for problem in problems:
        print(f"  {problem}")
    wrong = len(problems)
    print(f"  {len(deps)} dependencies, {wrong} problems")
    packages = venv_packages() if args.all or args.available or args.cve else None
    if args.all or args.available:
        print("available:", flush=True)
        lines, missing = available(deps, packages=packages, build=build_needs())
        print("\n".join(lines))
        print(f"  {missing} not there")
        wrong += missing
    if args.all or args.newer:
        print("newer versions:", flush=True)
        print("\n".join(newer(deps)))
    if args.all or args.upstream:
        print("upstream:", flush=True)
        lines, report = upstream(deps)
        print("\n".join(lines))
        if args.report and report:
            Path(args.report).write_text(report, encoding="utf-8", newline="\n")
            print(f"  wrote the notice in {args.report}")
    if args.all or args.cve:
        print("known vulnerabilities:", flush=True)
        lines, found = cve(deps, packages)
        print("\n".join(lines))
        print(f"  {NOT_ASKED}")
        wrong += found
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
