# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""The text and grammar check of the project's Markdown: the README, WORKFLOW.md and the wiki's pages.
    python tools/text_check.py                  # every file: the writing rules and LanguageTool
    python tools/text_check.py docs/build.md    # only these files or folders
    python tools/text_check.py --rules-only     # the writing rules alone: needs no podman, so CI runs it
It reads the files and changes nothing. Two checks run:
    rules           the project's own: a sentence over 30 words, a semicolon between facts, more than four words in
                    parentheses, British spelling, and a plain word where one exists
    LanguageTool    spelling and grammar in American English, in a podman container on this computer
Nothing is sent anywhere: the container runs without a network and reads the text on its input. The first run
builds its image once (tools/text_check/Containerfile), which downloads LanguageTool, about 250 MB. On Windows
podman is the one in WSL. Words that are right here but unknown to LanguageTool go in tools/text_check/words.txt.
Code, paths and commands are not text: fenced blocks are skipped, and a code span reads as one neutral word.
Exit code 0 when nothing is found, 1 with one line per problem otherwise.
"""
import argparse
import bisect
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HERE = ROOT / "tools" / "text_check"
LT_VERSION = "6.6"
LT_SHA256 = "53600506b399bb5ffe1e4c8dec794fd378212f14aaf38ccef9b6f89314d11631"
IMAGE = f"localhost/bc250-windows-driver-languagetool:{LT_VERSION}"
DEFAULT = ("README.md", "WORKFLOW.md", "docs")
LONG = 30                               # words in one sentence
ASIDE = 4                               # words in parentheses
BRITISH = {"colour": "color", "colours": "colors", "grey": "gray", "centre": "center", "cancelled": "canceled",
           "licence": "license", "catalogue": "catalog", "labelled": "labeled", "behaviour": "behavior",
           "authorised": "authorized", "afterwards": "afterward", "towards": "toward"}
PLAIN = {"enable": "turn on", "enables": "turns on", "enabled": "turned on", "disable": "turn off",
         "disabled": "turned off", "uninstall": "remove", "uninstalls": "removes", "reboot": "restart",
         "reboots": "restarts"}
# LanguageTool's rules that only see what Markdown left behind, or that flag the project's style itself: a list
# item without a period, a short sentence after a short sentence.
LT_OFF = ("WHITESPACE_RULE", "UPPERCASE_SENTENCE_START", "PUNCTUATION_PARAGRAPH_END", "EN_QUOTES", "DASH_RULE",
          "COMMA_PARENTHESIS_WHITESPACE", "TOO_LONG_SENTENCE", "ENGLISH_WORD_REPEAT_BEGINNING_RULE",
          "EN_UNPAIRED_BRACKETS", "EN_UNPAIRED_QUOTES", "ARROWS",
          # the project's own nouns: "the install", "upstream's"
          "A_INSTALL", "A_INFINITIVE", "VERB_APOSTROPHE_S")

_FENCE = re.compile(r"^\s*(```|~~~)")
_SKIP = re.compile(r"^\s*(<!--|!!!|\?\?\?|\|\s*:?-{3}|Required Notice:)")
_HEADING = re.compile(r"^\s*#+\s+")
_BULLET = re.compile(r"^\s*(?:[-*+]|\d+\.)\s+")
_CODE = re.compile(r"`[^`]*`")
_LINK = re.compile(r"\[([^\]]*)\]\([^)]*\)")
_URL = re.compile(r"https?://\S+")
_NOISE = re.compile(r"\*\*|★|<[^>]+>")
_SENTENCE = re.compile(r"(?<=[.!?])\s+(?=[A-Z\"'(])")
_PAREN = re.compile(r"\(([^()]*)\)")
_WORD = re.compile(r"[A-Za-z][A-Za-z'-]*")


def clean(text):
    """A passage as a reader sees it: a code span is one neutral word, a link is its words."""
    text = _CODE.sub("code", text)
    text = _LINK.sub(r"\1", text)
    text = _URL.sub("code", text)
    return " ".join(_NOISE.sub("", text).split())


def passages(text):
    """(line, passage, heading) for each paragraph, list item, table cell and heading of a Markdown file."""
    found, block, start, fenced = [], [], 0, False

    def close():
        if block:
            passage = clean(" ".join(block))
            if passage:
                found.append((start, passage, False))
            block.clear()

    for number, line in enumerate(text.split("\n"), 1):
        if _FENCE.match(line):
            close()
            fenced = not fenced
            continue
        if fenced or _SKIP.match(line):
            close()
            continue
        if not line.strip():
            close()
        elif _HEADING.match(line):
            close()
            found.append((number, clean(_HEADING.sub("", line)), True))
        elif line.lstrip().startswith("|"):
            close()
            for cell in re.split(r"\||<br\s*/?>", line):
                if clean(cell):
                    found.append((number, clean(cell), False))
        else:
            if _BULLET.match(line):
                close()
                line = _BULLET.sub("", line)
            if not block:
                start = number
            block.append(line.strip())
    close()
    return found


def rules(name, found):
    problems = []
    for line, passage, heading in found:
        for word in _WORD.findall(passage):
            low = word.lower()
            if low in BRITISH:
                problems.append((name, line, "rules", f"'{word}' is British: {BRITISH[low]}"))
            if low in PLAIN:
                problems.append((name, line, "rules", f"'{word}': the plain word is '{PLAIN[low]}'"))
        if heading:
            continue
        for sentence in _SENTENCE.split(passage):
            count = len(sentence.split())
            if count > LONG:
                problems.append((name, line, "rules", f"a sentence of {count} words: '{sentence[:50]}...'"))
            if ";" in sentence:
                problems.append((name, line, "rules", f"a semicolon between facts: '{sentence[:50]}...'"))
        for aside in _PAREN.findall(passage):
            if len(aside.split()) > ASIDE:
                problems.append((name, line, "rules", f"{len(aside.split())} words in parentheses: '({aside[:40]}...'"))
    return problems


# LanguageTool, in podman.

def podman(*args, text=None):
    """Runs podman: the one on this computer, or on Windows the one in WSL."""
    if shutil.which("podman"):
        command = ["podman", *args]
    elif sys.platform == "win32" and shutil.which("wsl"):
        command = ["wsl", "--", "podman", *args]
    else:
        raise SystemExit("LanguageTool needs podman. On Windows it is the one in WSL. --rules-only runs without it.")
    return subprocess.run(command, input=None if text is None else text.encode("utf-8"), capture_output=True,
                          check=False)


def ensure_image():
    if podman("image", "exists", IMAGE).returncode == 0:
        return
    print("Building LanguageTool's image (once, it downloads about 250 MB)...", flush=True)
    built = podman("build", "-q", "-t", IMAGE, "--build-arg", f"LT_VERSION={LT_VERSION}", "--build-arg",
                   f"LT_SHA256={LT_SHA256}", "-", text=(HERE / "Containerfile").read_text(encoding="utf-8"))
    if built.returncode:
        raise SystemExit("Building LanguageTool's image failed.\n" + built.stderr.decode("utf-8", "replace")[-2000:])


def known_words():
    lines = (HERE / "words.txt").read_text(encoding="utf-8").splitlines()
    return {w.strip().lower() for w in lines if w.strip() and not w.startswith("#")}


def languagetool(checked):
    """checked: (name, line, passage) for every passage. One run of LanguageTool reads them all."""
    ensure_image()
    starts, parts, at = [], [], 0
    for _name, _line, passage in checked:
        starts.append(at)
        parts.append(passage)
        at += len(passage) + 2
    text = "\n\n".join(parts)
    ran = podman("run", "--rm", "-i", "--network", "none", IMAGE, "--json", "-l", "en-US", "-c", "utf-8", "-d",
                 ",".join(LT_OFF), "-", text=text)
    out = ran.stdout.decode("utf-8", "replace")
    if ran.returncode or "{" not in out:
        raise SystemExit("LanguageTool did not answer.\n" + ran.stderr.decode("utf-8", "replace")[-2000:])
    words, problems = known_words(), []
    for match in json.loads(out[out.index("{"):])["matches"]:
        name, line, passage = checked[bisect.bisect_right(starts, match["offset"]) - 1]
        flagged = text[match["offset"]:match["offset"] + match["length"]]
        kind = match["rule"].get("issueType", "")
        if kind == "misspelling" and flagged.lower().strip("'") in words:
            continue
        better = ", ".join(r["value"] for r in match.get("replacements", [])[:3])
        problems.append((name, line, "LanguageTool",
                         f"'{flagged}': {match['message']}{f' ({better})' if better else ''} [{match['rule']['id']}]"))
    return problems


def files(paths):
    found = []
    for path in paths:
        target = ROOT / path
        if target.is_dir():
            found += sorted(p for p in target.rglob("*.md") if "site" not in p.relative_to(ROOT).parts)
        elif target.is_file():
            found.append(target)
        else:
            raise SystemExit(f"{path}: no such file or folder in the repository")
    return found


def main():
    parser = argparse.ArgumentParser(description="The text and grammar check of the project's Markdown.")
    parser.add_argument("paths", nargs="*", default=list(DEFAULT), help="files or folders, from the repository's root")
    parser.add_argument("--rules-only", action="store_true", help="the writing rules alone, without LanguageTool")
    args = parser.parse_args()
    problems, checked = [], []
    targets = files(args.paths)
    for target in targets:
        name = target.relative_to(ROOT).as_posix()
        found = passages(target.read_text(encoding="utf-8"))
        problems += rules(name, found)
        checked += [(name, line, passage) for line, passage, _heading in found]
    if not args.rules_only and checked:
        problems += languagetool(checked)
    for name, line, check, message in sorted(problems):
        print(f"{name}:{line}: {check}: {message}")
    print(f"{len(targets)} files, {len(checked)} passages, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
