#!/bin/bash
# Sign SpeakText.app with a Developer ID certificate, have Apple notarize it and
# staple the ticket to it, so macOS opens the download without a warning.
#
# Usage: sign_and_notarize.sh <SpeakText.app>     (on macOS)
#
# Environment, the repository secrets of the same names:
#   DEVELOPER_ID_P12            the "Developer ID Application" certificate with its private key (.p12), base64
#   DEVELOPER_ID_P12_PASSWORD   the .p12's password
#   NOTARY_KEY                  an App Store Connect API key: the .p8 file's text, or that in base64
#   NOTARY_KEY_ID               the key's ID
#   NOTARY_ISSUER_ID            the issuer ID shown above the keys
set -euo pipefail

APP="$1"
for NAME in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER_ID; do
    [[ -n "${!NAME:-}" ]] || { echo "::error::$NAME is not set"; exit 1; }
done

T="$(mktemp -d)"
KEYCHAIN="$T/signing.keychain-db"
KEYCHAIN_PASSWORD="$(uuidgen)"
cleanup() {
    security delete-keychain "$KEYCHAIN" 2>/dev/null || true
    rm -rf "$T"
}
trap cleanup EXIT

echo "== Certificate"
printf '%s' "$DEVELOPER_ID_P12" | base64 --decode > "$T/certificate.p12"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$T/certificate.p12" -P "$DEVELOPER_ID_P12_PASSWORD" -A -t cert -f pkcs12 -k "$KEYCHAIN" >/dev/null
security set-key-partition-list -S apple-tool:,apple: -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
# codesign looks through the user's keychain list.
# shellcheck disable=SC2046
security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
[[ -n "$IDENTITY" ]] || { echo "::error::DEVELOPER_ID_P12 holds no Developer ID Application certificate with its key"; exit 1; }
echo "Signing as: $IDENTITY"

echo "== Sign"
# Hardened runtime and a secure timestamp: notarization requires both.
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" --keychain "$KEYCHAIN" "$@"; }
# From the inside out. Sparkle's parts are the ones its documentation lists
# for signing by hand; the downloader keeps its own entitlements.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
sign "$APP/Contents/Resources/uv"
sign "$APP"

# Nothing may be left with another signature: Apple rejects the whole app.
TEAM="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
BAD=0
while IFS= read -r -d '' FILE; do
    lipo -archs "$FILE" >/dev/null 2>&1 || continue   # not a program or library
    THEIRS="$(codesign -dv "$FILE" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$THEIRS" == "$TEAM" ]] || { echo "::error::$FILE is signed by '${THEIRS:-nobody}', not $TEAM"; BAD=1; }
done < <(find "$APP" -type f -print0)
[[ $BAD == 0 ]]
codesign --verify --deep --strict --verbose=2 "$APP"

echo "== Notarize"
if [[ "$NOTARY_KEY" == *"BEGIN PRIVATE KEY"* ]]; then
    printf '%s\n' "$NOTARY_KEY" > "$T/notary.p8"
else
    printf '%s' "$NOTARY_KEY" | base64 --decode > "$T/notary.p8"
fi
NOTARY=(--key "$T/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
ditto -c -k --keepParent "$APP" "$T/SpeakText.zip"
xcrun notarytool submit "$T/SpeakText.zip" "${NOTARY[@]}" --wait --timeout 30m --output-format json > "$T/result.json" || true
cat "$T/result.json"; echo
ID="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$T/result.json" 2>/dev/null || true)"
STATUS="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("status", ""))' "$T/result.json" 2>/dev/null || true)"
if [[ "$STATUS" != Accepted ]]; then
    [[ -z "$ID" ]] || xcrun notarytool log "$ID" "${NOTARY[@]}" || true
    echo "::error::Apple did not notarize the app (status: ${STATUS:-none})"
    exit 1
fi

echo "== Staple and check"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
# What Gatekeeper will say when someone opens the download.
spctl --assess --type execute --verbose=2 "$APP"
echo "### Signed as $IDENTITY, notarized and stapled" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
