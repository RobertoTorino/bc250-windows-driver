# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""MkDocs hook: the project's disclaimer, kept in one place.

A wiki page shows it where a line holds only MARKER. The README cannot use a hook, so it holds the text itself, and
tools/tests/test_disclaimer.py checks that the two are the same."""

DISCLAIMER = (
    "bc250-windows-driver is an independent community project. It is not affiliated with or endorsed by AMD, "
    "ASRock, Microsoft or D-Ogi, the author of amdgpu-wddm. BC-250 is AMD's product name. Windows, PowerShell and "
    "Visual Studio are Microsoft's. Vulkan belongs to the Khronos Group. The name amdgpu-wddm belongs to its owner. "
    "The project uses these names only to say what it works with. All other product and company names belong to "
    "their owners."
)
MARKER = "<!-- disclaimer -->"


def on_page_markdown(markdown, **_):
    return "\n".join(DISCLAIMER if line.strip() == MARKER else line for line in markdown.split("\n"))
