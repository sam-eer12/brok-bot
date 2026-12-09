#!/usr/bin/env python3
"""Verify Brok Bot repository boundaries, notices, and optional built .app bundle."""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

REQUIRED_REPO_FILES = [
    "LICENSE",
    "NOTICE",
    "VERSION",
    "Package.swift",
    "docs/THIRD_PARTY_NOTICES.md",
    ".github/workflows/ci.yml",
]

DISALLOWED_CORE_IMPORTS = re.compile(r"^\s*import\s+(AppKit|SwiftUI|WebKit)\b", re.MULTILINE)
# Telemetry is what the app itself sends: vendor home/proxy hosts and analytics SDK calls or ingest
# endpoints. Naming a vendor is allowed, e.g. the computer proxy's fixed refusal of posthog.com
# (BrokKit/Computer.swift) and an opt-in MCP connector the person adds themselves.
DISALLOWED_TELEMETRY = re.compile(
    r"(serein\.pro|api\.n8n"
    r"|posthog\.(capture|init|identify|register)\s*\("
    r"|PostHogSDK|PHGPostHog|posthog-js|posthog-ios"
    r"|(app|us|eu)(\.i)?\.posthog\.com/(capture|batch|e|decide|i/v0))",
    re.IGNORECASE,
)
BANNED_ASSET_NAMES = ("avatar.bundle.js", "RelayAvatarEngine", "setup-logo.mp4", "sidebar-header.mp4")


def check_repo(root: Path) -> list[str]:
    errors: list[str] = []

    for rel in REQUIRED_REPO_FILES:
        path = root / rel
        if not path.is_file() or path.stat().st_size == 0:
            errors.append(f"Missing or empty required file: {rel}")

    for core_dir in ("Sources/BrokCore", "Sources/BrokEngines"):
        base = root / core_dir
        if not base.is_dir():
            errors.append(f"Missing directory: {core_dir}")
            continue
        for swift_file in base.rglob("*.swift"):
            text = swift_file.read_text(encoding="utf-8")
            match = DISALLOWED_CORE_IMPORTS.search(text)
            if match:
                errors.append(
                    f"Disallowed UI import '{match.group(1)}' in {swift_file.relative_to(root)}"
                )

    sources_dir = root / "Sources"
    if sources_dir.is_dir():
        for file_path in sources_dir.rglob("*"):
            if not file_path.is_file():
                continue
            rel = str(file_path.relative_to(root))
            if file_path.suffix.lower() == ".mp4" or any(b in rel for b in BANNED_ASSET_NAMES):
                errors.append(f"Banned heavy/legacy asset found in Sources/: {rel}")
            if file_path.suffix.lower() in {".swift", ".js", ".md", ".json", ".txt"}:
                content = file_path.read_text(encoding="utf-8", errors="ignore")
                if DISALLOWED_TELEMETRY.search(content):
                    errors.append(f"Disallowed telemetry/vendor proxy reference in {rel}")

    return errors


def check_app_bundle(app_path: Path) -> list[str]:
    errors: list[str] = []
    if not app_path.is_dir():
        return [f"App bundle directory does not exist: {app_path}"]

    expected_files = [
        "Contents/Info.plist",
        "Contents/MacOS/Brok",
        "Contents/MacOS/brok-browser-mcp",
        "Contents/MacOS/brok-process-host",
        "Contents/MacOS/brok-agent",
        "Contents/MacOS/brok-mac-provisioner",
        "Contents/Resources/MacGuest/Brok Computer.app/Contents/MacOS/brok-mac-guest",
        "Contents/Resources/BrokBot_BrokMac.bundle",
        "Contents/Resources/NOTICE",
        "Contents/Resources/LICENSE",
        "Contents/Resources/THIRD_PARTY_NOTICES.md",
    ]
    for rel in expected_files:
        target = app_path / rel
        if rel.endswith(".bundle"):
            if not target.is_dir():
                errors.append(f"Missing bundle artifact: {rel}")
            continue
        if not target.is_file() or target.stat().st_size == 0:
            errors.append(f"Missing or empty bundle artifact: {rel}")

    for exec_rel in (
        "Contents/MacOS/Brok",
        "Contents/MacOS/brok-browser-mcp",
        "Contents/MacOS/brok-process-host",
        "Contents/MacOS/brok-agent",
        "Contents/MacOS/brok-mac-provisioner",
        "Contents/Resources/MacGuest/Brok Computer.app/Contents/MacOS/brok-mac-guest",
    ):
        target = app_path / exec_rel
        if target.is_file() and not os.access(target, os.X_OK):
            errors.append(f"Binary is not executable: {exec_rel}")

    for bundled in app_path.rglob("*"):
        if bundled.is_file() and (bundled.suffix.lower() == ".mp4" or "avatar.bundle.js" in bundled.name):
            errors.append(f"Banned asset inside .app bundle: {bundled.relative_to(app_path)}")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify Brok Bot repository and macOS .app bundle.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--app", type=Path, default=None, help="Optional path to built Brok.app bundle")
    args = parser.parse_args()

    errors = check_repo(args.root)
    if args.app is not None:
        errors.extend(check_app_bundle(args.app))

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print("verify_package.py: all checks passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
