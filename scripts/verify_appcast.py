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
FEED_SIGNATURE_MARKER = b"<!-- sparkle-signatures:"
FEED_SIGNATURE_PREFIX = b"<!-- sparkle-signatures:\n"
FEED_SIGNATURE_SUFFIX = b"-->"


def extract_feed_signature(feed_bytes: bytes) -> tuple[bytes | None, str | None, list[str]]:
    count = feed_bytes.count(FEED_SIGNATURE_MARKER)
    if count == 0:
        return None, None, ["the feed has no sparkle-signatures block"]
    if count > 1:
        return None, None, ["the feed has multiple sparkle-signatures blocks"]

    prefix_pos = feed_bytes.index(FEED_SIGNATURE_MARKER)
    if not feed_bytes.startswith(FEED_SIGNATURE_PREFIX, prefix_pos):
        return None, None, ["the feed has a malformed sparkle-signatures block"]

    body_start = prefix_pos + len(FEED_SIGNATURE_PREFIX)
    suffix_pos = feed_bytes.find(FEED_SIGNATURE_SUFFIX, body_start)
    if suffix_pos == -1:
        return None, None, ["the feed has an unterminated sparkle-signatures block"]

    content_bytes = feed_bytes[:prefix_pos]
    problems: list[str] = []
    if feed_bytes[suffix_pos + len(FEED_SIGNATURE_SUFFIX):].strip():
        problems.append("the feed has unexpected trailing data after sparkle-signatures")

    try:
        body_text = feed_bytes[body_start:suffix_pos].decode("utf-8")
    except UnicodeDecodeError:
        problems.append("the sparkle-signatures block is not valid UTF-8")
        return content_bytes, None, problems

    fields: dict[str, str] = {}
    for line in body_text.splitlines():
        if not line.strip():
            continue
        if ":" not in line:
            problems.append("the sparkle-signatures block has a malformed line")
            continue
        key, raw_value = line.split(":", 1)
        value = raw_value.strip()
        if key not in ("edSignature", "length"):
            problems.append(f"the sparkle-signatures block has unexpected key {key!r}")
            continue
        if key in fields:
            problems.append(f"the sparkle-signatures block repeats key {key!r}")
            continue
        fields[key] = value

    signature = fields.get("edSignature", "")
    if not signature:
        problems.append("the sparkle-signatures block has no edSignature")

    raw_length = fields.get("length")
    if raw_length is None:
        problems.append("the sparkle-signatures block has no length")
    elif not re.fullmatch(r"[0-9]+", raw_length):
        problems.append(f"the sparkle-signatures block length is not a valid integer: {raw_length!r}")
    else:
        declared_length = int(raw_length)
        if declared_length != len(content_bytes):
            problems.append(
                f"the sparkle-signatures length is {declared_length}, expected {len(content_bytes)} bytes"
            )

    return content_bytes, signature or None, problems


def feed_problems(feed_xml: str | bytes, version: str, prefix: str, dmg_name: str, dmg_size: int) -> list[str]:
    feed_bytes = feed_xml if isinstance(feed_xml, bytes) else feed_xml.encode("utf-8")
    content_bytes, _, sig_problems = extract_feed_signature(feed_bytes)
    problems = list(sig_problems)
    try:
        root = ET.fromstring(content_bytes if content_bytes is not None else feed_bytes)
    except ET.ParseError as exc:
        return problems + [f"the feed is not valid XML: {exc}"]

    if root.tag != "rss":
        return problems + [f"the feed root element is {root.tag!r}, expected 'rss'"]

    channels = root.findall("channel")
    if len(channels) != 1:
        return problems + [f"expected one channel element, found {len(channels)}"]
    channel = channels[0]

    bundle_elements = channel.findall(f"{SPARKLE}bundleIdentifier")
    if any(len(element) > 0 for element in bundle_elements):
        problems.append("sparkle:bundleIdentifier must not contain child elements")
    bundle_ids = ["".join(element.itertext()).strip() for element in bundle_elements]
    if bundle_ids != [BUNDLE_ID]:
        problems.append(f"sparkle:bundleIdentifier is {bundle_ids!r}, expected [{BUNDLE_ID!r}]")

    items = channel.findall("item")
    matching = [item for item in items if item.findtext(f"{SPARKLE}shortVersionString") == version]
    if len(matching) != 1:
        return problems + [f"expected one item for {version}, found {len(matching)}"]
    item = matching[0]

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


def signature_for(feed_xml: str | bytes, version: str) -> str:
    root = ET.fromstring(feed_xml)
    channels = root.findall("channel") if root.tag == "rss" else []
    items = channels[0].findall("item") if len(channels) == 1 else []
    for item in items:
        if item.findtext(f"{SPARKLE}shortVersionString") == version:
            return item.find("enclosure").get(f"{SPARKLE}edSignature")
    raise ValueError(f"no item for {version}")


def verify_ed_signature(public_key: str, signature: str, payload_path: Path) -> bool:
    checked = subprocess.run(
        ["swift", str(ROOT / "scripts/verify-ed-signature.swift"), public_key, signature, str(payload_path)],
        check=False,
    )
    return checked.returncode == 0


def verify_feed_signature(public_key: str, signature: str, content_bytes: bytes) -> bool:
    with tempfile.TemporaryDirectory() as scratch:
        payload = Path(scratch) / "appcast-content.xml"
        payload.write_bytes(content_bytes)
        return verify_ed_signature(public_key, signature, payload)


def main() -> None:
    feed, version, prefix, dmg = Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4])
    feed_bytes = feed.read_bytes()
    problems = feed_problems(feed_bytes, version, prefix, dmg.name, dmg.stat().st_size)
    if not problems:
        content_bytes, feed_signature, _ = extract_feed_signature(feed_bytes)
        # The key the installed copies will hold is the one in the shipped bundle.
        with mounted_app(dmg) as app:
            public_key = plistlib.loads((app / "Contents/Info.plist").read_bytes())["SUPublicEDKey"]
        if not verify_ed_signature(public_key, signature_for(content_bytes, version), dmg):
            problems.append("the DMG enclosure EdDSA signature does not verify against the DMG and its public key")
        if not verify_feed_signature(public_key, feed_signature, content_bytes):
            problems.append("the feed EdDSA signature does not verify against the public key")
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        sys.exit(1)
    print(f"Verified the appcast item for {version}")


if __name__ == "__main__":
    main()
