#!/usr/bin/env python3
"""Cuts the heading fonts down to the characters the site's headings use.

    pip install fonttools brotli
    python3 site/fonts/subset.py NotoSerifSC[wght].ttf Newsreader[opsz,wght].ttf

Both sources are in github.com/google/fonts (ofl/notoserifsc, ofl/newsreader).
Run it again when site/build.mjs reports a heading character with no glyph.
"""
import subprocess
import sys
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

here = Path(__file__).parent


def cut(source, axes, text, target):
    font = instancer.instantiateVariableFont(TTFont(source), axes)
    options = subset.Options(flavor="woff2", layout_features=["kern", "liga", "calt", "halt", "palt"])
    cutter = subset.Subsetter(options)
    cutter.populate(text=text)
    cutter.subset(font)
    subset.save_font(font, str(here / target), options)
    print(target, (here / target).stat().st_size)


noto, newsreader = sys.argv[1:]
headings = subprocess.check_output(["node", here.parent / "build.mjs", "--headings"], text=True)
chinese = "".join(sorted({c for c in headings if ord(c) >= 0x2E80}))
latin = "".join(map(chr, range(0x20, 0x7F))) + "‘’“”–—…"
cut(noto, {"wght": 560}, chinese, "heading-zh.woff2")
cut(newsreader, {"opsz": 60, "wght": 500}, latin, "heading-latin.woff2")
(here / "heading-zh.txt").write_text(chinese + "\n")
