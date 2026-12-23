#!/usr/bin/env python3
"""Sign a release's dmg for Sparkle and write the update manifest.

The update server (update-server/) reads this manifest, SpeakText-update.json,
from each GitHub release to build the appcast the app checks.

    SPARKLE_PRIVATE_KEY=... sparkle_manifest.py --dmg dist/SpeakText.dmg \
        --version 1.4.0 --build 57 --notes-file notes.md --out dist/SpeakText-update.json

The private key is Sparkle's format: base64 of the 32-byte Ed25519 seed (what
`generate_keys -x` exports and update-server/generate_keys.py prints). Pass
--public-key to fail if the key doesn't match the public key built into the app,
which would make every update fail to verify. Needs the `cryptography` package.
"""
import argparse
import base64
import hashlib
import json
import os
import sys
from datetime import datetime, timezone

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat


def load_private_key(encoded):
    raw = base64.b64decode(encoded.strip())
    # 32 bytes: the seed (current format). 64: seed + public key (older exports).
    if len(raw) not in (32, 64):
        sys.exit(f"SPARKLE_PRIVATE_KEY decodes to {len(raw)} bytes; expected a base64 32-byte Ed25519 seed")
    return Ed25519PrivateKey.from_private_bytes(raw[:32])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dmg", required=True)
    ap.add_argument("--version", required=True, help="marketing version, CFBundleShortVersionString")
    ap.add_argument("--build", required=True, help="build number, CFBundleVersion (what Sparkle compares)")
    ap.add_argument("--min-system", default="14.0", help="LSMinimumSystemVersion")
    ap.add_argument("--notes-file", help="release notes (Markdown)")
    ap.add_argument("--public-key", help="base64 public key the app was built with, to check against")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    encoded = os.environ.get("SPARKLE_PRIVATE_KEY", "")
    if not encoded.strip():
        sys.exit("SPARKLE_PRIVATE_KEY is not set")
    key = load_private_key(encoded)
    public = base64.b64encode(key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
    if a.public_key and a.public_key.strip() != public:
        sys.exit("SPARKLE_PRIVATE_KEY does not match the app's public key (SPARKLE_PUBLIC_KEY); "
                 "updates signed with it would be rejected")

    with open(a.dmg, "rb") as f:
        data = f.read()
    signature = base64.b64encode(key.sign(data)).decode()
    key.public_key().verify(base64.b64decode(signature), data)  # sanity check

    manifest = {
        "version": a.version,
        "build": str(a.build),
        "minimumSystemVersion": a.min_system,
        "file": os.path.basename(a.dmg),
        "length": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "edSignature": signature,
        "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes": open(a.notes_file, encoding="utf-8").read() if a.notes_file else "",
    }
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    print(f"Signed {manifest['file']} ({len(data)} bytes) for {a.version} (build {a.build}); public key {public}")


if __name__ == "__main__":
    main()
