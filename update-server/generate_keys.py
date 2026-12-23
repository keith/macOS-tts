#!/usr/bin/env python3
"""Create the Ed25519 key pair that signs SpeakText updates.

    uv run --with cryptography update-server/generate_keys.py

Writes the private key to sparkle_private_key.txt (readable only by you) and
prints the public key. The private key signs releases (GitHub secret
SPARKLE_PRIVATE_KEY); the public key is built into the app (GitHub variable
SPARKLE_PUBLIC_KEY) so it only accepts updates signed with the private key.
Both use Sparkle's format, so Sparkle's own tools accept them too.
"""
import base64
import os
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

path = sys.argv[1] if len(sys.argv) > 1 else "sparkle_private_key.txt"
if os.path.exists(path):
    sys.exit(f"{path} already exists; not overwriting it (a new key would break updates for installed apps)")

key = Ed25519PrivateKey.generate()
seed = base64.b64encode(key.private_bytes_raw()).decode()
public = base64.b64encode(key.public_key().public_bytes_raw()).decode()

fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w") as f:
    f.write(seed + "\n")

print(f"Private key written to {path}. Keep it secret and back it up: losing it means")
print("installed copies of the app can't be updated automatically any more.")
print()
print(f"Public key: {public}")
print()
print("Next, in the repository (Settings > Secrets and variables > Actions), or with gh:")
print(f"  gh secret set SPARKLE_PRIVATE_KEY < {path}")
print(f"  gh variable set SPARKLE_PUBLIC_KEY --body '{public}'")
print("  gh variable set SPARKLE_FEED_URL --body 'https://updates.example.com/appcast.xml'")
