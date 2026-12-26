#!/bin/bash
set -euo pipefail

# Build SpeakText and its two downloads on Linux, and check them.
#
# Usage: tools/package_linux.sh
#
# Bazel does the building, including the downloads (//SpeakText:downloads).
# This script adds the checks, and copies the results to
# SpeakText/dist-linux/SpeakText.zip and SpeakText.dmg: each holds
# SpeakText.app and Read Me.txt (the dmg also has the Applications shortcut).
# SpeakText.manifest.txt beside them is the app's fingerprint, to compare with
# a build from another machine (tools/bundle_manifest.py).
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

FLAGS=()
[[ -z "${SPEAKTEXT_VERSION:-}" ]] || FLAGS+=(--//SpeakText:version="$SPEAKTEXT_VERSION")
[[ -z "${SPEAKTEXT_BUILD_NUMBER:-}" ]] || FLAGS+=(--//SpeakText:build_number="$SPEAKTEXT_BUILD_NUMBER")
[[ -z "${SPEAKTEXT_ED_PUBLIC_KEY:-}" ]] || FLAGS+=(--//SpeakText:sparkle_public_key="$SPEAKTEXT_ED_PUBLIC_KEY")
"$BAZEL" build //SpeakText:SpeakText //SpeakText:downloads //SpeakText:manifest "${FLAGS[@]}"

# rules_applecross's stand-ins for Apple's tools.
TOOLS="$("$BAZEL" info output_base 2>/dev/null)/external/rules_applecross++apple_cross_toolchain+apple_cross_toolchain/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
[[ -x "$TOOLS/codesign" ]] || { echo "Cross toolchain tools not found in $TOOLS" >&2; exit 1; }

DIST="$ROOT/SpeakText/dist-linux"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
rm -rf "$DIST" && mkdir -p "$DIST"

# Check the app as it is inside the zip download.
python3 - "$ROOT/bazel-bin/SpeakText/dist/SpeakText.zip" "$STAGE" <<'PY'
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
grep -q "xattr -dr com.apple.quarantine" "$STAGE/Read Me.txt" || { echo "Read Me.txt is missing the install steps" >&2; exit 1; }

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

# SpeakText/BuildEnvironment.plist pins what Info.plist says about the SDK. It
# has to be the SDK the program was really linked against (LC_BUILD_VERSION).
with open(os.path.join(app, "Contents/MacOS/SpeakText"), "rb") as f:
    program = f.read()
linked_sdk = None
offset = 32
for _ in range(struct.unpack_from("<I", program, 16)[0]):
    command, size = struct.unpack_from("<II", program, offset)
    if command == 0x32:
        sdk = struct.unpack_from("<I", program, offset + 16)[0]
        linked_sdk = "%d.%d" % (sdk >> 16, (sdk >> 8) & 0xFF)
    offset += size
check(info.get("DTPlatformVersion") == linked_sdk and info.get("DTSDKName") == "macosx%s" % linked_sdk,
      "Info.plist names SDK %r (%r) but the program was linked against %r: update SpeakText/BuildEnvironment.plist"
      % (info.get("DTPlatformVersion"), info.get("DTSDKName"), linked_sdk))

if problems:
    sys.exit("The built app is wrong:\n  " + "\n  ".join(problems))
print("App checks passed: %d arm64 programs, version %s (build %s), updates %s"
      % (len(machos), version, build, "on" if key else "off"))
PY

for CODE in "$APP" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B"; do
    "$TOOLS/codesign" --verify "$CODE" || { echo "Signature check failed: $CODE" >&2; exit 1; }
done
echo "Signatures verify (rules_applecross's codesign)"

# The disk image, where 7-Zip is there to read it (it is on GitHub's runners).
DMG="$ROOT/bazel-bin/SpeakText/dist/SpeakText.dmg"
if command -v 7z >/dev/null; then
    LISTING="$(7z l "$DMG")"
    for NEEDED in "SpeakText.app/Contents/MacOS/SpeakText" "SpeakText.app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" "Read Me.txt" "Applications"; do
        grep -qF "$NEEDED" <<<"$LISTING" || { echo "The disk image has no $NEEDED" >&2; exit 1; }
    done
    echo "Disk image holds the app, Read Me.txt and the Applications link"
else
    echo "7z not installed: the disk image's contents were not checked"
fi

cp "$ROOT/bazel-bin/SpeakText/dist/SpeakText.zip" "$DMG" "$ROOT/bazel-bin/SpeakText/dist/SpeakText.manifest.txt" "$DIST/"
chmod u+w "$DIST"/*
ls -lh "$DIST"
(cd "$DIST" && sha256sum SpeakText.zip SpeakText.dmg SpeakText.manifest.txt)
