#!/usr/bin/env python3
"""Update the cask from `gh release view --json tagName,isDraft,isPrerelease,assets`."""

import argparse
import json
import re
import sys
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cask", type=Path)
    args = parser.parse_args()

    release = json.load(sys.stdin)
    tag = release["tagName"]
    if release["isDraft"] or release["isPrerelease"] or not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
        sys.exit(f"Expected a published stable version tag, got {tag!r}")

    # The CI release ships an arm64 ZIP. The signed local release script ships a universal ZIP.
    assets = {asset["name"]: asset for asset in release["assets"]}
    asset = assets.get("Brok-Bot-macOS-arm64.zip") or assets.get("Brok-Bot-macOS-universal.zip")
    if not asset or asset["state"] != "uploaded" or asset["size"] <= 0:
        sys.exit(f"Release {tag} has no uploaded Brok Bot ZIP")

    digest = re.fullmatch(r"sha256:([a-f0-9]{64})", asset.get("digest") or "")
    if not digest:
        sys.exit(f"Release {tag} has no valid SHA-256 digest for {asset['name']}")

    cask = args.cask.read_text(encoding="utf-8")
    stanzas = {
        "version": tag[1:],
        "sha256": digest.group(1),
        "url": (
            "https://github.com/sam-eer12/brok-bot/releases/download/v#{version}/"
            + asset["name"]
        ),
    }
    for stanza, value in stanzas.items():
        cask, count = re.subn(
            rf'^  {stanza} "[^"\n]+"$',
            lambda _: f'  {stanza} "{value}"',
            cask,
            flags=re.MULTILINE,
        )
        if count != 1:
            sys.exit(f"Expected exactly one {stanza} stanza in {args.cask}")

    args.cask.write_text(cask, encoding="utf-8")
    print(f"Homebrew cask synchronized with {tag} ({asset['name']})")


if __name__ == "__main__":
    main()
