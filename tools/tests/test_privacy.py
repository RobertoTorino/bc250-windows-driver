# SPDX-License-Identifier: GPL-3.0-or-later
"""The Privacy page against the code: every host the project's files name is on the page, and the install, which
the page says goes nowhere over the network, holds nothing that could."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = (ROOT / "docs" / "privacy.md").read_text(encoding="utf-8")
# The files that can start a request: the scripts, the tools, the container recipe and the wiki's settings.
SOURCES = ["build.ps1", "install.ps1", "mkdocs.yml", "requirements-dev.txt", "tools/text_check/Containerfile",
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "tools").glob("*.py")),
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "tools").glob("*.ps1")),
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "tools" / "dashboard").rglob("*.py")),
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "dev").rglob("*.py")),
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "dev").rglob("*.ps1")),
           *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / ".github" / "workflows").glob("*.yml"))]
# Hosts in addresses that nothing requests: the license's address in a notice and the wiki's own address.
LINKS = {"polyformproject.org", "robertotorino.github.io"}
_HOST = re.compile(r"https?://([A-Za-z0-9.-]+\.[A-Za-z]{2,})")
_IMAGE = re.compile(r"^FROM\s+([A-Za-z0-9.-]+\.[A-Za-z]{2,})/", re.M)
_REQUEST = re.compile(r"Invoke-WebRequest|Invoke-RestMethod|WebClient|HttpClient|BitsTransfer|\bcurl\b|\bwget\b|"
                      r"Net\.Sockets|DownloadFile|DownloadString", re.I)


def hosts(name):
    text = (ROOT / name).read_text(encoding="utf-8")
    return {h.lower() for h in _HOST.findall(text) + _IMAGE.findall(text)} - LINKS


def test_every_host_the_files_name_is_on_the_page():
    missing = {f"{name}: {host}" for name in SOURCES for host in hosts(name) if f"`{host}`" not in PAGE}
    assert not missing, sorted(missing)


def test_the_sources_are_found():
    assert hosts("build.ps1") == {"github.com"}
    assert {"languagetool.org", "registry.fedoraproject.org"} <= hosts("tools/text_check/Containerfile")


def test_the_install_goes_nowhere_over_the_network():
    text = (ROOT / "install.ps1").read_text(encoding="utf-8")
    assert hosts("install.ps1") == set()
    assert not _REQUEST.search(text), _REQUEST.search(text).group(0)
    assert "goes nowhere over the network" in PAGE


def test_the_text_check_runs_without_a_network():
    text = (ROOT / "tools" / "text_check.py").read_text(encoding="utf-8")
    assert '"--network", "none"' in text
    assert "its container has no network" in PAGE


def test_the_wiki_serves_its_own_fonts():
    config = (ROOT / "mkdocs.yml").read_text(encoding="utf-8")
    assert re.search(r"^plugins:\n(\s+- .*\n)*\s+- privacy\b", config, re.M)
    assert "analytics" not in config
    assert "`fonts.googleapis.com`" in PAGE and "`fonts.gstatic.com`" in PAGE


def test_the_page_names_the_files_the_install_writes():
    text = (ROOT / "install.ps1").read_text(encoding="utf-8")
    for name in ("install.log", "record.json"):
        assert name in text and f"`{name}`" in PAGE
    assert "bc250-windows-driver" in text and r"`C:\ProgramData\bc250-windows-driver`" in PAGE
