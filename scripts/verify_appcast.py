#!/usr/bin/env python3
"""Refuses a feed that would offer the wrong update, or one a Mac cannot open or trust.

Usage: verify_appcast.py <feed.xml> <version> <download-url-prefix> <dmg>
"""
from __future__ import annotations

import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from verify_release import BUNDLE_ID, mounted_app

ROOT = Path(__file__).resolve().parents[1]
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def signed_content(feed: bytes) -> tuple[bytes, str] | None:
    """The bytes Sparkle checks and their signature, if the feed ends in the block generate_appcast appends."""
    content, _, block = feed.rpartition(b"<!-- sparkle-signatures:\n")
    fields = re.fullmatch(rb"edSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n", block)
    if not fields or int(fields[2]) != len(content):
        return None
    return content, fields[1].decode()


def feed_problems(feed: bytes, version: str, prefix: str, dmg_name: str, dmg_size: int) -> list[str]:
    if signed_content(feed) is None:
        return ["the feed does not end in a valid sparkle-signatures block"]
    root = ET.fromstring(feed)
    items = list(root.iter("item"))
    matching = [item for item in items if item.findtext(f"{SPARKLE}shortVersionString") == version]
    if len(matching) != 1:
        return [f"expected one item for {version}, found {len(matching)}"]
    item = matching[0]
    problems = []

    bundle_ids = [element.text for element in root.findall(f"channel/{SPARKLE}bundleIdentifier")]
    if bundle_ids != [BUNDLE_ID]:
        problems.append(f"sparkle:bundleIdentifier is {bundle_ids}, expected only {BUNDLE_ID}")

    versions = [other.findtext(f"{SPARKLE}shortVersionString") or "0" for other in items]
    newest = max(versions, key=lambda value: tuple(int(part) for part in value.split(".")))
    if newest != version:
        problems.append(f"the feed already holds {newest}, newer than {version}")

    if item.findtext(f"{SPARKLE}version") != version:
        problems.append(f"sparkle:version is {item.findtext(f'{SPARKLE}version')!r}, expected {version!r}")
    minimum = item.findtext(f"{SPARKLE}minimumSystemVersion") or ""
    if not minimum.startswith("15"):
        problems.append(f"minimumSystemVersion is {minimum!r}, expected 15.x")
    hardware = (item.findtext(f"{SPARKLE}hardwareRequirements") or "").strip()
    if hardware != "arm64":
        problems.append(f"hardwareRequirements is {hardware!r}, expected arm64")
    if not (item.findtext("description") or "").strip():
        problems.append("release notes are not embedded")

    enclosure = item.find("enclosure")
    if enclosure is None:
        return problems + ["the item has no enclosure"]
    if enclosure.get("url") != f"{prefix}{dmg_name}":
        problems.append(f"enclosure is {enclosure.get('url')}, expected {prefix}{dmg_name}")
    if enclosure.get("length") != str(dmg_size):
        problems.append(f"enclosure length is {enclosure.get('length')}, the DMG has {dmg_size} bytes")
    if not enclosure.get(f"{SPARKLE}edSignature"):
        problems.append("the enclosure has no EdDSA signature")
    return problems


def signature_for(feed: bytes, version: str) -> str:
    for item in ET.fromstring(feed).iter("item"):
        if item.findtext(f"{SPARKLE}shortVersionString") == version:
            return item.find("enclosure").get(f"{SPARKLE}edSignature")
    raise ValueError(f"no item for {version}")


def signature_matches(public_key: str, signature: str, file: Path) -> bool:
    return subprocess.run(["swift", str(ROOT / "scripts/verify-ed-signature.swift"), public_key, signature, str(file)],
                          check=False).returncode == 0


def main() -> None:
    feed, version, prefix, dmg = Path(sys.argv[1]).read_bytes(), sys.argv[2], sys.argv[3], Path(sys.argv[4])
    problems = feed_problems(feed, version, prefix, dmg.name, dmg.stat().st_size)
    if not problems:
        # The key the installed copies will hold is the one in the shipped bundle.
        with mounted_app(dmg) as app:
            public_key = plistlib.loads((app / "Contents/Info.plist").read_bytes())["SUPublicEDKey"]
        if not signature_matches(public_key, signature_for(feed, version), dmg):
            problems.append("the EdDSA signature does not verify against the DMG and its public key")
        content, signature = signed_content(feed)
        with tempfile.NamedTemporaryFile() as signed:
            signed.write(content)
            signed.flush()
            if not signature_matches(public_key, signature, Path(signed.name)):
                problems.append("the feed's own EdDSA signature does not verify against the public key")
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        sys.exit(1)
    print(f"Verified the appcast item for {version}")


if __name__ == "__main__":
    main()
