#!/bin/bash
set -euo pipefail

# Build SpeakText on Linux and package the two downloads.
#
# Usage: tools/package_linux.sh
#
# Output: SpeakText/dist-linux/SpeakText.zip and SpeakText.dmg, each holding
# SpeakText.app and Read Me.txt (the dmg also has the Applications shortcut).
#
# Optional environment, as in the macOS workflow:
#   SPEAKTEXT_VERSION        e.g. 1.4.1          (default: 1.0.0)
#   SPEAKTEXT_BUILD_NUMBER   e.g. 90.12          (default: 1)
#   SPEAKTEXT_ED_PUBLIC_KEY  Sparkle public key  (default: none, updates off)
#
# The app is checked as far as Linux allows: architectures, permissions,
# Info.plist and signatures. Running it takes a Mac.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BAZEL="$(command -v bazelisk || command -v bazel)" || { echo "Install Bazelisk first" >&2; exit 1; }

tools/fetch_apple_sdk.sh

FLAGS=()
[[ -z "${SPEAKTEXT_VERSION:-}" ]] || FLAGS+=(--//SpeakText:version="$SPEAKTEXT_VERSION")
[[ -z "${SPEAKTEXT_BUILD_NUMBER:-}" ]] || FLAGS+=(--//SpeakText:build_number="$SPEAKTEXT_BUILD_NUMBER")
[[ -z "${SPEAKTEXT_ED_PUBLIC_KEY:-}" ]] || FLAGS+=(--//SpeakText:sparkle_public_key="$SPEAKTEXT_ED_PUBLIC_KEY")
"$BAZEL" build //SpeakText:SpeakText "${FLAGS[@]}"

# rules_applecross's stand-ins for Apple's tools.
TOOLS="$("$BAZEL" info output_base 2>/dev/null)/external/rules_applecross++apple_cross_toolchain+apple_cross_toolchain/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
[[ -x "$TOOLS/dmg" && -x "$TOOLS/codesign" ]] || { echo "Cross toolchain tools not found in $TOOLS" >&2; exit 1; }

DIST="$ROOT/SpeakText/dist-linux"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
rm -rf "$DIST" && mkdir -p "$DIST"

python3 - "$ROOT/bazel-bin/SpeakText/SpeakText.zip" "$STAGE" <<'PY'
import os, stat, sys, zipfile

# Unpack keeping symlinks and permissions (zipfile.extractall keeps neither).
archive, dest = sys.argv[1:]
with zipfile.ZipFile(archive) as z:
    for info in z.infolist():
        path = os.path.join(dest, info.filename)
        mode = info.external_attr >> 16
        if info.is_dir():
            os.makedirs(path, exist_ok=True)
        elif stat.S_ISLNK(mode):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            os.symlink(z.read(info).decode(), path)
        else:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(z.read(info))
            os.chmod(path, (mode & 0o777) or 0o644)
PY
APP="$STAGE/SpeakText.app"

python3 .github/scripts/release_notes.py text "${SPEAKTEXT_VERSION:-latest}" --fallback-latest > "$STAGE/Read Me.txt"

python3 - "$APP" "${SPEAKTEXT_VERSION:-1.0.0}" "${SPEAKTEXT_BUILD_NUMBER:-1}" "${SPEAKTEXT_ED_PUBLIC_KEY:-}" <<'PY'
import os, plistlib, struct, sys

app, version, build, key = sys.argv[1:]
problems = []

def check(ok, message):
    if not ok:
        problems.append(message)

# Every program and library: arm64 only, and executable.
ARM64 = 0x0100000C
machos = []
for root, _, files in os.walk(app):
    for name in files:
        path = os.path.join(root, name)
        if os.path.islink(path):
            continue
        with open(path, "rb") as f:
            head = f.read(8)
        if len(head) < 8:
            continue
        rel = os.path.relpath(path, app)
        if head[:4] in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            check(False, "%s is a universal binary" % rel)
        elif head[:4] == b"\xcf\xfa\xed\xfe":
            machos.append(rel)
            check(struct.unpack("<I", head[4:8])[0] == ARM64, "%s is not arm64" % rel)
            check(os.access(path, os.X_OK), "%s is not executable" % rel)
for needed in ("Contents/MacOS/SpeakText", "Contents/Resources/uv",
               "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
               "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
               "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater"):
    check(needed in machos, "missing program: " + needed)

# Framework layout: the top level is symlinks into Versions/Current.
framework = os.path.join(app, "Contents/Frameworks/Sparkle.framework")
check(os.readlink(os.path.join(framework, "Versions/Current")) == "B", "Sparkle: Versions/Current is not a link to B")
check(os.path.islink(os.path.join(framework, "Sparkle")), "Sparkle: top-level binary is not a link")

check(os.path.isfile(os.path.join(
    app, "Contents/Resources/KeyboardShortcuts_KeyboardShortcuts.bundle/en.lproj/Localizable.strings")),
    "the keyboard shortcut strings are missing")
check(os.path.isfile(os.path.join(app, "Contents/_CodeSignature/CodeResources")), "the app is not signed")

with open(os.path.join(app, "Contents/Info.plist"), "rb") as f:
    info = plistlib.load(f)
check(info.get("CFBundleShortVersionString") == version, "version is %r" % info.get("CFBundleShortVersionString"))
check(info.get("CFBundleVersion") == build, "build number is %r" % info.get("CFBundleVersion"))
check(info.get("SUPublicEDKey", "") == key, "update key is %r" % info.get("SUPublicEDKey"))
check(info.get("SUFeedURL") == "http://taco.local:28411/appcast.xml", "update feed is %r" % info.get("SUFeedURL"))
check(info.get("LSMinimumSystemVersion") == "14.0", "minimum macOS is %r" % info.get("LSMinimumSystemVersion"))
check(info.get("CFBundleIdentifier") == "com.speaktext.app", "bundle id is %r" % info.get("CFBundleIdentifier"))

if problems:
    sys.exit("The built app is wrong:\n  " + "\n  ".join(problems))
print("App checks passed: %d arm64 programs, version %s (build %s), updates %s"
      % (len(machos), version, build, "on" if key else "off"))
PY

for CODE in "$APP" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B"; do
    "$TOOLS/codesign" --verify "$CODE" || { echo "Signature check failed: $CODE" >&2; exit 1; }
done
echo "Signatures verify (rules_applecross's codesign)"

# The zip: Bazel's archive of the app, plus Read Me.txt.
cp "$ROOT/bazel-bin/SpeakText/SpeakText.zip" "$DIST/SpeakText.zip"
chmod u+w "$DIST/SpeakText.zip"
python3 - "$DIST/SpeakText.zip" "$STAGE/Read Me.txt" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "a", zipfile.ZIP_DEFLATED) as z:
    z.write(sys.argv[2], "Read Me.txt")
PY

# The disk image: the app, Read Me.txt and a link to /Applications.
"$TOOLS/dmg" create --volname SpeakText --srcfolder "$STAGE" \
    --symlink Applications:/Applications --format UDZO "$DIST/SpeakText.dmg"

ls -lh "$DIST"
