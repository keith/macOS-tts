#!/bin/bash
# End-to-end test of automatic updates, on macOS.
#
# From one built SpeakText.app, makes an "installed" 1.0.0 copy and a "new"
# 99.0.0 copy, both pointing at a local update server and trusting a throwaway
# signing key. The new copy goes in a dmg, signed and described by
# sparkle_manifest.py exactly as a release is, and served by the real update
# server. The installed app is then started with --update-self-test (which
# accepts the restart prompt by itself), and the test passes only once Sparkle
# has downloaded, verified and installed 99.0.0 in its place.
#
# Usage: update_e2e_test.sh <path to SpeakText.app>   (run from the repo root)
set -euo pipefail

APP_SRC="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
ROOT="$(pwd)"
T="$(mktemp -d)"
PORT=28411  # the update server's fixed port
FEED="http://127.0.0.1:$PORT/appcast.xml"
INSTALLED="$T/installed/SpeakText.app"
# Two builds of the same commit (<commits>.<run number>), as for a
# pre-release and the release after it: Sparkle must see the update as newer.
OLD_BUILD=100.1
NEW_BUILD=100.2
SERVER_PID=""

cleanup() {
    pkill -f "$T/installed/SpeakText.app/Contents/MacOS/SpeakText" 2>/dev/null || true
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
}
fail() {
    echo "::error::$1"
    echo "--- update server log"; cat "$T/server.log" || true
    echo "--- app log"; cat "$T/app.log" || true
    echo "--- the app's update settings"
    defaults read com.speaktext.app 2>/dev/null | grep -E "SU|Sparkle" || echo "(none)"
    echo "--- system log: updater, Sparkle and its installer"
    log show --last 10m --style compact --info --debug \
        --predicate 'eventMessage CONTAINS[c] "updater" OR eventMessage CONTAINS[c] "sparkle" OR subsystem BEGINSWITH "org.sparkle-project" OR process == "Autoupdate" OR process == "Updater" OR eventMessage CONTAINS "127.0.0.1" OR eventMessage CONTAINS[c] "App Transport"' \
        2>/dev/null | tail -120 || true
    exit 1
}
trap cleanup EXIT

echo "== Throwaway signing key"
python3 -m venv "$T/venv"
"$T/venv/bin/pip" install --quiet cryptography
read -r PRIVATE_KEY PUBLIC_KEY < <("$T/venv/bin/python" -c '
import base64
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
k = Ed25519PrivateKey.generate()
print(base64.b64encode(k.private_bytes_raw()).decode(), base64.b64encode(k.public_key().public_bytes_raw()).decode())')

make_app() {  # <dest .app> <version> <build>
    mkdir -p "$(dirname "$1")"
    ditto "$APP_SRC" "$1"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" -c "Set :CFBundleVersion $3" "$1/Contents/Info.plist"
    "$ROOT/SpeakText/scripts/configure_updates.sh" "$1/Contents/Info.plist" "$PUBLIC_KEY" "$FEED"
    codesign --force --deep --sign - "$1"
}

echo "== Installed app (1.0.0, build $OLD_BUILD) and update (99.0.0, build $NEW_BUILD)"
make_app "$INSTALLED" 1.0.0 "$OLD_BUILD"
make_app "$T/new/SpeakText.app" 99.0.0 "$NEW_BUILD"
ln -s /Applications "$T/new/Applications"
hdiutil create -quiet -volname SpeakText -srcfolder "$T/new" -fs HFS+ -format UDZO -ov "$T/SpeakText.dmg"

RELEASE_DIR="$T/data/releases/99.0.0"
mkdir -p "$RELEASE_DIR"
cp "$T/SpeakText.dmg" "$RELEASE_DIR/"
printf -- '- End-to-end test update\n' > "$T/notes.md"
SPARKLE_PRIVATE_KEY="$PRIVATE_KEY" "$T/venv/bin/python" "$ROOT/.github/scripts/sparkle_manifest.py" \
    --dmg "$RELEASE_DIR/SpeakText.dmg" --version 99.0.0 --build "$NEW_BUILD" \
    --public-key "$PUBLIC_KEY" --notes-file "$T/notes.md" --out "$RELEASE_DIR/SpeakText-update.json"

echo "== Update server"
# GitHub Actions sets GITHUB_REPOSITORY for every job; this server must only
# serve the local test release.
GITHUB_REPOSITORY="" PUBLIC_URL="http://127.0.0.1:$PORT" DATA_DIR="$T/data" \
    python3 "$ROOT/update-server/speaktext_update_server.py" > "$T/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
    curl -fsS "http://127.0.0.1:$PORT/healthz" >/dev/null 2>&1 && break
    sleep 0.2
done
curl -fsS "$FEED" || fail "update server did not serve the appcast"

echo "== Start the installed app and wait for it to update itself"
"$INSTALLED/Contents/MacOS/SpeakText" --update-self-test > "$T/app.log" 2>&1 &
for i in $(seq 1 120); do
    BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INSTALLED/Contents/Info.plist" 2>/dev/null || echo "?")"
    if [[ "$BUILD" == "$NEW_BUILD" ]]; then
        break
    fi
    sleep 2
done
echo "--- app log"; cat "$T/app.log"
[[ "$BUILD" == "$NEW_BUILD" ]] || fail "the installed app was not updated within 4 minutes (build is still $BUILD)"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INSTALLED/Contents/Info.plist")"
codesign --verify --deep --strict "$INSTALLED" || fail "the updated app's code signature is invalid"
grep -q "GET /downloads/99.0.0/SpeakText.dmg" "$T/server.log" || fail "the dmg was not downloaded from the update server"
echo "Updated in place to $VERSION (build $BUILD); signature valid."

# Sparkle relaunches the app after installing; give it a moment and check.
for _ in $(seq 1 15); do
    pgrep -f "$INSTALLED/Contents/MacOS/SpeakText" >/dev/null && break
    sleep 1
done
if pgrep -f "$INSTALLED/Contents/MacOS/SpeakText" >/dev/null; then
    echo "The updated app relaunched."
else
    fail "the updated app did not relaunch"
fi
echo "### Automatic update end-to-end test passed: 1.0.0 updated itself to $VERSION through the update server" \
    >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
