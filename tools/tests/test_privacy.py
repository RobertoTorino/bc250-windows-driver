# SPDX-License-Identifier: GPL-3.0-or-later
"""The Privacy page against the code: the install, which the page says goes nowhere over the network, holds nothing
that could, and the page names what the install writes, the text check's closed container and the wiki's fonts."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = (ROOT / "docs" / "privacy.md").read_text(encoding="utf-8")
# Hosts in addresses that nothing requests: the license's address in a notice and the wiki's own address.
LINKS = {"polyformproject.org", "robertotorino.github.io"}
_HOST = re.compile(r"https?://([A-Za-z0-9.-]+\.[A-Za-z]{2,})")
_REQUEST = re.compile(r"Invoke-WebRequest|Invoke-RestMethod|WebClient|HttpClient|BitsTransfer|\bcurl\b|\bwget\b|"
                      r"Net\.Sockets|DownloadFile|DownloadString", re.I)


def hosts(name):
    text = (ROOT / name).read_text(encoding="utf-8")
    return {h.lower() for h in _HOST.findall(text)} - LINKS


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
