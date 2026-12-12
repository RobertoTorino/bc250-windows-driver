# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""MkDocs hook: the home page gets its own template, tools/mkdocs/overrides/home.html.

A page names its template in its front matter. The home page cannot, because every text file opens with the SPDX
line (tools/check_repo.py), so this hook names it."""

HOME = "index.md"
TEMPLATE = "home.html"


def on_page_markdown(markdown, page, **_):
    if page.file.src_uri == HOME:
        page.meta["template"] = TEMPLATE
    return markdown
