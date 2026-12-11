#!/usr/bin/env python3
"""Splits the Babbage artwork into the layers the app animates.

usage: scripts/split_mascot.py   (run from the repository root after changing assets/)

Reads assets/brok-bot-newspaper.svg (the full character) and writes one SVG per animated part to
Sources/BrokMac/Mascot/. Every layer keeps the source's 1000 x 1000 viewBox and its <defs>, so the
layers stack in the same frame. The eyes are not a layer: the app draws them itself so they can
blink and look around. The monocle loses its painted copy of the eye and its white backing, so the
real eye shows through the glass. Also generates both app icons from assets/brok-bot-icon.svg.
"""

from __future__ import annotations

import re
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "assets" / "brok-bot-newspaper.svg"
ICON = ROOT / "assets" / "brok-bot-icon.svg"
OUT = ROOT / "Sources" / "BrokMac" / "Mascot"
ICONS = ROOT / "Sources" / "BrokMac" / "Icons"

LAYERS = {
    "babbage-head": "character-head",
    "babbage-mustache": "mustache",
    "babbage-monocle": "monocle",
    "babbage-hat": "bowler-hat",
    "babbage-newspaper": "newspaper",
}

LIGHT_BACKGROUND_STOPS = """\
      <stop offset="0%" stop-color="#f7f7f5" />
      <stop offset="55%" stop-color="#ecebe7" />
      <stop offset="100%" stop-color="#dfddd6" />"""


def group(svg: str, group_id: str) -> str:
    """The <g id=...> element with all of its nested groups."""
    start = svg.index(f'<g id="{group_id}"')
    depth = 0
    for match in re.finditer(r"<g\b|</g>", svg[start:]):
        depth += 1 if match.group() == "<g" else -1
        if depth == 0:
            return svg[start:start + match.end()]
    raise ValueError(f"unclosed group {group_id}")


def light_icon(svg: str) -> str:
    """Keep the shared artwork and replace the background gradient's stops."""
    light, count = re.subn(
        r'(<radialGradient id="bgGrad"[^>]*>\n).*?(\n[ \t]*</radialGradient>)',
        lambda match: match[1] + LIGHT_BACKGROUND_STOPS + match[2],
        svg,
        flags=re.DOTALL,
    )
    if count != 1:
        raise ValueError("Expected one app icon background gradient (bgGrad)")
    return light


def main() -> None:
    svg = SOURCE.read_text(encoding="utf-8")
    head = svg[: svg.index("<defs>")]
    defs = svg[svg.index("<defs>"): svg.index("</defs>") + len("</defs>")]
    OUT.mkdir(parents=True, exist_ok=True)
    for name, group_id in LAYERS.items():
        body = group(svg, group_id)
        if group_id == "monocle":
            # The lens: keep the glass and its highlights, drop the white backing and painted eye.
            body = re.sub(r'\s*<circle cx="646" cy="467" r="46" fill="#f7f8fa" />', "", body)
            body = re.sub(r'\s*<rect x="593" y="324"[^>]*/>', "", body)
        (OUT / f"{name}.svg").write_text(f"{head}{defs}\n{body}\n</svg>\n", encoding="utf-8")
        print(f"wrote Sources/BrokMac/Mascot/{name}.svg")
    shutil.copy2(ICON, ICONS / "brok-app-icon.svg")
    (ICONS / "brok-app-icon-light.svg").write_text(light_icon(ICON.read_text(encoding="utf-8")), encoding="utf-8")
    print("generated Sources/BrokMac/Icons/brok-app-icon.svg and brok-app-icon-light.svg")


if __name__ == "__main__":
    main()
