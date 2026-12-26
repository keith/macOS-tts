#!/usr/bin/env python3
"""Sign a release's zip for Sparkle and add it to appcast.xml.

appcast.xml, at the root of the main branch, is the update feed the app
checks (SUFeedURL in Info.plist). The release workflow runs:

    SPARKLE_PRIVATE_KEY=... appcast.py add --appcast appcast.xml --zip dist/SpeakText.zip \
        --version 1.4.1 --build 97.3 --url https://github.com/.../v1.4.1/SpeakText.zip

    appcast.py check --appcast appcast.xml --zip SpeakText.zip --public-key KEY

`add` puts the version first in the feed, replacing an entry for the same
version. `check` fails unless the newest entry describes that zip and its
signature verifies. The private key is Sparkle's format: base64 of the 32-byte
Ed25519 seed. Needs the `cryptography` package.
"""
import argparse
import base64
import email.utils
import html
import os
import re
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

FEED = "https://raw.githubusercontent.com/keith/macOS-tts/main/appcast.xml"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ITEM = re.compile(r"    <item>.*?</item>\n", re.S)


def load_private_key(encoded):
    raw = base64.b64decode(encoded.strip())
    # 32 bytes: the seed (current format). 64: seed + public key (older exports).
    if len(raw) not in (32, 64):
        sys.exit(f"SPARKLE_PRIVATE_KEY decodes to {len(raw)} bytes; expected a base64 32-byte Ed25519 seed")
    return Ed25519PrivateKey.from_private_bytes(raw[:32])


def notes_html(markdown):
    """Just enough Markdown for release notes: headings, bullets, bold, code, links."""
    out, in_list = [], False
    for line in markdown.splitlines():
        text = html.escape(line.strip())
        text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
        text = re.sub(r"`(.+?)`", r"<code>\1</code>", text)
        text = re.sub(r"\[(.+?)\]\((https?://[^)\s]+)\)", r'<a href="\2">\1</a>', text)
        is_item = line.lstrip().startswith(("- ", "* "))
        if in_list and not is_item:
            out.append("</ul>")
            in_list = False
        if is_item:
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{text[2:]}</li>")
        elif line.startswith("#"):
            out.append(f"<h3>{text.lstrip('#').strip()}</h3>")
        elif text:
            out.append(f"<p>{text}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)


def render(items):
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE}">
  <channel>
    <title>SpeakText</title>
    <link>{FEED}</link>
    <description>SpeakText updates</description>
{"".join(items)}  </channel>
</rss>
"""


def add(a):
    encoded = os.environ.get("SPARKLE_PRIVATE_KEY", "")
    if not encoded.strip():
        sys.exit("SPARKLE_PRIVATE_KEY is not set")
    key = load_private_key(encoded)
    public = base64.b64encode(key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
    if a.public_key and a.public_key.strip() != public:
        sys.exit("SPARKLE_PRIVATE_KEY does not match the app's public key (SPARKLE_PUBLIC_KEY); "
                 "updates signed with it would be rejected")
    with open(a.zip, "rb") as f:
        data = f.read()
    signature = base64.b64encode(key.sign(data)).decode()

    q = lambda v: html.escape(str(v), quote=True)  # noqa: E731
    notes = notes_html(open(a.notes_file, encoding="utf-8").read()) if a.notes_file else ""
    date = datetime.fromisoformat(a.date) if a.date else datetime.now(timezone.utc)
    item = f"""    <item>
      <title>SpeakText {q(a.version)}</title>
      <pubDate>{email.utils.format_datetime(date)}</pubDate>
      <sparkle:version>{q(a.build)}</sparkle:version>
      <sparkle:shortVersionString>{q(a.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{q(a.min_system)}</sparkle:minimumSystemVersion>
      <description><![CDATA[{notes.replace(']]>', ']]&gt;')}]]></description>
      <enclosure url="{q(a.url)}" length="{len(data)}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
"""
    old = open(a.appcast, encoding="utf-8").read() if os.path.exists(a.appcast) else ""
    same = f"<sparkle:shortVersionString>{q(a.version)}</sparkle:shortVersionString>"
    items = [item] + [i for i in ITEM.findall(old) if same not in i]
    text = render(items[: a.keep])
    ET.fromstring(text)  # must be well-formed
    with open(a.appcast, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"Added {a.version} (build {a.build}, {len(data)} bytes) to {a.appcast}; "
          f"{len(items[: a.keep])} version(s) listed; public key {public}")


def check(a):
    items = ET.parse(a.appcast).getroot().findall("./channel/item")
    if not items:
        sys.exit(f"{a.appcast} lists no version")
    enclosure = items[0].find("enclosure")
    with open(a.zip, "rb") as f:
        data = f.read()
    if int(enclosure.get("length")) != len(data):
        sys.exit(f"{a.appcast} says {enclosure.get('length')} bytes; {a.zip} is {len(data)}")
    key = Ed25519PublicKey.from_public_bytes(base64.b64decode(a.public_key))
    try:
        key.verify(base64.b64decode(enclosure.get(f"{{{SPARKLE}}}edSignature")), data)
    except InvalidSignature:
        sys.exit(f"The signature in {a.appcast} does not verify for {a.zip} with that public key")
    version = items[0].findtext(f"{{{SPARKLE}}}shortVersionString")
    print(f"{a.appcast}: newest is {version}, signed for {a.zip} ({len(data)} bytes) at {enclosure.get('url')}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("add")
    p.add_argument("--appcast", required=True)
    p.add_argument("--zip", required=True)
    p.add_argument("--version", required=True, help="marketing version, CFBundleShortVersionString")
    p.add_argument("--build", required=True, help="build number, CFBundleVersion (what Sparkle compares)")
    p.add_argument("--url", required=True, help="where the zip will be downloaded from")
    p.add_argument("--min-system", default="14.0", help="LSMinimumSystemVersion")
    p.add_argument("--notes-file", help="release notes (Markdown)")
    p.add_argument("--public-key", help="base64 public key the app was built with, to check against")
    p.add_argument("--date", help="publication time, ISO 8601 (default: now)")
    p.add_argument("--keep", type=int, default=10, help="how many versions the feed lists")
    p.set_defaults(run=add)
    p = sub.add_parser("check")
    p.add_argument("--appcast", required=True)
    p.add_argument("--zip", required=True)
    p.add_argument("--public-key", required=True)
    p.set_defaults(run=check)
    a = ap.parse_args()
    a.run(a)


if __name__ == "__main__":
    main()
