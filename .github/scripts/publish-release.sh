#!/usr/bin/env bash
# Publish SpeakText.dmg and SpeakText.zip as GitHub release downloads.
#
# Usage: publish-release.sh <publish|dry-run> <tag> <version> <assets-dir> <notes.md>
#
# <notes.md> is the release page text (from .github/scripts/release_notes.py).
#
# The release is always created as a draft first. The uploaded assets are then
# downloaded back and checked (names, checksums, app inside the zip). Only then:
#   publish  -> the draft is published (as a pre-release if the version has a "-suffix")
#   dry-run  -> the draft is deleted; no tag is ever created
# So a release can never go public with a missing or corrupt download.
#
# Needs: gh (authenticated via GH_TOKEN), GITHUB_REPOSITORY, GITHUB_SHA.
set -euo pipefail

MODE="$1"; TAG="$2"; VERSION="$3"; ASSETS="$4"; NOTES="$(cd "$(dirname "$5")" && pwd)/$(basename "$5")"
REPO="${GITHUB_REPOSITORY:?}"
FILES=(SpeakText.dmg SpeakText.zip)

case "$MODE" in publish|dry-run) ;; *) echo "mode must be publish or dry-run" >&2; exit 2 ;; esac

WORK="$(mktemp -d)"
cd "$ASSETS"
for f in "${FILES[@]}"; do
    test -s "$f" || { echo "::error::missing release asset $f"; exit 1; }
done
# The automatic-update manifest (signed dmg details), when update signing is set up.
if [[ -s SpeakText-update.json ]]; then
    FILES+=(SpeakText-update.json)
fi
sha256sum "${FILES[@]}" > SHA256SUMS
cat SHA256SUMS

test -s "$NOTES" || { echo "::error::release notes file $NOTES is missing or empty"; exit 1; }

PRERELEASE=()
if [[ "$VERSION" == *-* ]]; then PRERELEASE=(--prerelease); fi

cleanup_draft() {
    echo "Deleting draft release $TAG"
    gh release delete "$TAG" --repo "$REPO" --yes || true
}

# A dry run always deletes its draft, even on failure; a failed real release
# leaves its draft in place for inspection.
if [[ "$MODE" == dry-run ]]; then trap cleanup_draft EXIT; fi

echo "Creating draft release $TAG"
gh release create "$TAG" "${FILES[@]}" SHA256SUMS \
    --repo "$REPO" \
    --draft \
    --target "$GITHUB_SHA" \
    --title "SpeakText $VERSION" \
    --notes-file "$NOTES" \
    --generate-notes \
    "${PRERELEASE[@]}"

echo "Verifying uploaded downloads"
gh release view "$TAG" --repo "$REPO" --json assets \
    --jq '.assets[] | "\(.name)\t\(.size) bytes\t\(.state)"'
mkdir "$WORK/dl"
gh release download "$TAG" --repo "$REPO" --dir "$WORK/dl"
(cd "$WORK/dl" && sha256sum --check --strict SHA256SUMS)
unzip -l "$WORK/dl/SpeakText.zip" | grep -q 'Read Me.txt$' \
    || { echo "::error::SpeakText.zip does not contain Read Me.txt"; exit 1; }
unzip -l "$WORK/dl/SpeakText.zip" | grep -q 'SpeakText.app/Contents/MacOS/SpeakText$' \
    || { echo "::error::SpeakText.zip does not contain the app binary"; exit 1; }
if [[ -s "$WORK/dl/SpeakText-update.json" ]]; then
    python3 - "$WORK/dl" <<'PY' || { echo "::error::SpeakText-update.json doesn't match SpeakText.dmg"; exit 1; }
import hashlib, json, os, sys
d = sys.argv[1]
m = json.load(open(os.path.join(d, "SpeakText-update.json")))
data = open(os.path.join(d, "SpeakText.dmg"), "rb").read()
assert m["length"] == len(data) and m["sha256"] == hashlib.sha256(data).hexdigest()
print(f"Update manifest matches SpeakText.dmg (version {m['version']}, build {m['build']})")
PY
fi
echo "Downloads verified: ${FILES[*]}"

if [[ "$MODE" == publish ]]; then
    gh release edit "$TAG" --repo "$REPO" --draft=false
    URL="$(gh release view "$TAG" --repo "$REPO" --json url --jq .url)"
    echo "Published $URL"
    echo "### Released [SpeakText $VERSION]($URL)" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
else
    echo "### Release dry run passed: SpeakText.dmg and SpeakText.zip upload and download correctly" \
        >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
fi
