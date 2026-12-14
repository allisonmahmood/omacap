#!/usr/bin/python3
"""Check the exact bytes Sparkle will receive, against its pinned public key."""
import base64
import os
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

directory = Path(sys.argv[1])
version = sys.argv[2]
key = Ed25519PublicKey.from_public_bytes(
    base64.b64decode(os.environ["TURIN_SPARKLE_PUBLIC_KEY"], validate=True)
)
feed = (directory / "appcast.xml").read_bytes()
# Sparkle 2.11 appends this block to the signed XML (common_cli/Signing.swift).
block = re.search(rb"<!-- sparkle-signatures:\nedSignature: (\S+)\nlength: (\d+)\n-->\n\Z", feed)
if not block or int(block[2]) != block.start():
    sys.exit("Missing or malformed Sparkle signature")
key.verify(base64.b64decode(block[1], validate=True), feed[:block.start()])

ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
channel, = ET.fromstring(feed).findall("channel")
item, = channel.findall("item")
archive, = item.findall("enclosure")
dmg = directory / f"Turin-{version}-arm64.dmg"
url = f"https://github.com/allisonmahmood/turin/releases/download/v{version}/{dmg.name}"
if (channel.findtext(ns + "bundleIdentifier") != "dev.omacap.OmaCap"
        or item.findtext(ns + "version") != version
        or archive.get("url") != url or archive.get("length") != str(dmg.stat().st_size)):
    sys.exit("Sparkle feed does not match this Turin release")
key.verify(base64.b64decode(archive.attrib[ns + "edSignature"], validate=True), dmg.read_bytes())
print(f"Verified the signed feed and {dmg.name}")
