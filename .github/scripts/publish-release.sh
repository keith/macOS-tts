#!/usr/bin/env bash
# Publish SpeakText.zip as a GitHub release download.
#
# Usage: publish-release.sh <publish|dry-run> <tag> <version> <assets-dir> <notes.md>
#
# The zip's SHA-256 goes into the release notes. The release is created as a
# draft, and its download is fetched back and checked (that checksum, and that
# the zip holds the app and nothing else). Only then:
#   publish  -> the draft is published
#   dry-run  -> the draft is deleted; no tag is ever created
# So a release never goes public with a missing or corrupt download; a failed
# real release leaves its draft for inspection.
#
# Needs: gh (authenticated via GH_TOKEN), GITHUB_REPOSITORY, GITHUB_SHA.
set -euo pipefail

MODE="$1"; TAG="$2"; VERSION="$3"; ASSETS="$4"; NOTES="$(cd "$(dirname "$5")" && pwd)/$(basename "$5")"
REPO="${GITHUB_REPOSITORY:?}"

case "$MODE" in publish|dry-run) ;; *) echo "mode must be publish or dry-run" >&2; exit 2 ;; esac
test -s "$NOTES" || { echo "::error::release notes file $NOTES is missing or empty"; exit 1; }

WORK="$(mktemp -d)"
cd "$ASSETS"
test -s SpeakText.zip || { echo "::error::missing release asset SpeakText.zip"; exit 1; }
SHA256="$(sha256sum SpeakText.zip | cut -d' ' -f1)"
echo "SHA-256 of SpeakText.zip: $SHA256"
{ cat "$NOTES"; printf '\n## Checksum\n\nSHA-256 of `SpeakText.zip`:\n\n```\n%s\n```\n' "$SHA256"; } > "$WORK/notes.md"

if [[ "$MODE" == dry-run ]]; then
    trap 'echo "Deleting draft release $TAG"; gh release delete "$TAG" --repo "$REPO" --yes || true' EXIT
fi

echo "Creating draft release $TAG"
gh release create "$TAG" SpeakText.zip \
    --repo "$REPO" \
    --draft \
    --target "$GITHUB_SHA" \
    --title "SpeakText $VERSION" \
    --notes-file "$WORK/notes.md" \
    --generate-notes

echo "Verifying the uploaded download"
mkdir "$WORK/download"
gh release download "$TAG" --repo "$REPO" --dir "$WORK/download"
[[ "$(ls -A "$WORK/download")" == SpeakText.zip ]] \
    || { echo "::error::the release has other downloads than SpeakText.zip: $(ls -A "$WORK/download" | tr '\n' ' ')"; exit 1; }
(cd "$WORK/download" && echo "$SHA256  SpeakText.zip" | sha256sum --check --strict)
LISTING="$(unzip -Z1 "$WORK/download/SpeakText.zip")"
grep -qx 'SpeakText.app/Contents/MacOS/SpeakText' <<<"$LISTING" \
    || { echo "::error::SpeakText.zip does not contain the app"; exit 1; }
EXTRA="$(grep -v '^SpeakText\.app/' <<<"$LISTING" || true)"
[[ -z "$EXTRA" ]] || { echo "::error::SpeakText.zip holds more than the app: $(head -3 <<<"$EXTRA" | tr '\n' ' ')"; exit 1; }
echo "Download verified"

if [[ "$MODE" == publish ]]; then
    gh release edit "$TAG" --repo "$REPO" --draft=false
    URL="$(gh release view "$TAG" --repo "$REPO" --json url --jq .url)"
    echo "Published $URL"
    echo "### Released [SpeakText $VERSION]($URL)" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
else
    echo "### Release dry run passed: SpeakText.zip uploads and downloads correctly" \
        >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
fi
