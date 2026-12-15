# SPDX-License-Identifier: GPL-3.0-or-later
"""The colors are the wiki's, by their names in docs/stylesheets/wiki.css, and the icons are there at their sizes."""

from __future__ import annotations

import re

from PyQt6.QtGui import QImage

from gpu_driver_release_tool import CHECKOUT, LOGO_PATH, theme


def test_the_colors_are_the_wikis():
    css = (CHECKOUT / "docs" / "stylesheets" / "wiki.css").read_text(encoding="utf-8")
    wiki = dict(re.findall(r"--wiki-([a-z]+):\s*(#[0-9a-f]{6});", css))
    for name in ("page", "bar", "raised", "line", "selection", "border", "blue", "aqua", "text"):
        assert getattr(theme, name.upper()) == wiki[name], name
    assert f"#ffffff{theme.DIM_ALPHA:02x}" in css


def test_the_icons_are_nexus_release_tools_at_512_and_128_px(qapp):
    assert LOGO_PATH.name == "nexus-release-tool.webp"
    assert QImage(str(LOGO_PATH)).size().width() == 512
    assert QImage(str(LOGO_PATH.with_name("nexus-release-tool-128.png"))).size().width() == 128
