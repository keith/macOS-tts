#!/usr/bin/env python3
"""Create the Ed25519 key pair that signs SpeakText updates, and store it in GitHub.

    uv run --with cryptography update-server/generate_keys.py [key-file]

Writes the private key to ~/sparkle_private_key.txt (or key-file), readable only
by you, and prints the public key. Then, if you agree, it uses gh to set the
repository's SPARKLE_PRIVATE_KEY secret (which signs releases) and
SPARKLE_PUBLIC_KEY variable (built into the app, so it only accepts updates
signed with the private key). If the key file already exists, its key is used
again rather than replaced: a new key would break updates for installed apps.
Both use Sparkle's format, so Sparkle's own tools accept them too.
"""
import base64
import os
import shutil
import subprocess
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

REPO = "keith/macOS-tts"

path = os.path.abspath(os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/sparkle_private_key.txt"))

if os.path.exists(path):
    with open(path) as f:
        seed = f.read().strip()
    try:
        key = Ed25519PrivateKey.from_private_bytes(base64.b64decode(seed, validate=True)[:32])
    except Exception as error:
        sys.exit(f"{path} exists but doesn't hold a signing key ({error}); move it away to create a new one")
    print(f"Using the existing key in {path}.")
else:
    key = Ed25519PrivateKey.generate()
    seed = base64.b64encode(key.private_bytes_raw()).decode()
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(seed + "\n")
    print(f"Created a new key in {path}.")

public = base64.b64encode(key.public_key().public_bytes_raw()).decode()
print(f"Public key: {public}")
print()


def manual_steps():
    print("To set them yourself, in the repository's Settings > Secrets and variables > Actions, or with:")
    print(f"  gh secret set SPARKLE_PRIVATE_KEY --repo {REPO} < '{path}'")
    print(f"  gh variable set SPARKLE_PUBLIC_KEY --repo {REPO} --body '{public}'")


def back_up_reminder():
    print()
    print(f"Back up {path} somewhere safe, such as a password manager, then delete it.")
    print("Losing it means installed copies of the app can't be updated automatically any more.")


if not shutil.which("gh"):
    print("gh isn't installed, so the key can't be stored in GitHub from here.")
    manual_steps()
    back_up_reminder()
    sys.exit(0)

try:
    answer = input(f"Set SPARKLE_PRIVATE_KEY and SPARKLE_PUBLIC_KEY in {REPO} with gh now? "
                   "This replaces any key already there. [y/N] ")
except EOFError:
    answer = ""
if answer.strip().lower() not in ("y", "yes"):
    manual_steps()
    back_up_reminder()
    sys.exit(0)

steps = [
    (["gh", "secret", "set", "SPARKLE_PRIVATE_KEY", "--repo", REPO], seed),
    (["gh", "variable", "set", "SPARKLE_PUBLIC_KEY", "--repo", REPO, "--body", public], None),
]
for command, stdin in steps:
    # The private key goes in on stdin, never on the command line.
    result = subprocess.run(command, input=stdin, text=True)
    if result.returncode != 0:
        print(f"\n{' '.join(command[:4])} failed (is gh logged in with access to {REPO}? try: gh auth status).")
        manual_steps()
        back_up_reminder()
        sys.exit(1)

print(f"\nStored the key in {REPO}. The next release is signed for automatic updates.")
back_up_reminder()
