#!/usr/bin/env bash
# Publish SpeakText.zip as a GitHub release download.
#
# Usage: publish-release.sh <publish|dry-run> <tag> <version> <assets-dir> <notes.md>
#
# The release is created as a draft, and its downloads are fetched back and
# checked (checksums, and that the zip holds the app and nothing else). Only then:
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
sha256sum SpeakText.zip > SHA256SUMS
cat SHA256SUMS

if [[ "$MODE" == dry-run ]]; then
    trap 'echo "Deleting draft release $TAG"; gh release delete "$TAG" --repo "$REPO" --yes || true' EXIT
fi

echo "Creating draft release $TAG"
gh release create "$TAG" SpeakText.zip SHA256SUMS \
    --repo "$REPO" \
    --draft \
    --target "$GITHUB_SHA" \
    --title "SpeakText $VERSION" \
    --notes-file "$NOTES" \
    --generate-notes

echo "Verifying uploaded downloads"
gh release download "$TAG" --repo "$REPO" --dir "$WORK"
(cd "$WORK" && sha256sum --check --strict SHA256SUMS)
LISTING="$(unzip -Z1 "$WORK/SpeakText.zip")"
grep -qx 'SpeakText.app/Contents/MacOS/SpeakText' <<<"$LISTING" \
    || { echo "::error::SpeakText.zip does not contain the app"; exit 1; }
EXTRA="$(grep -v '^SpeakText\.app/' <<<"$LISTING" || true)"
[[ -z "$EXTRA" ]] || { echo "::error::SpeakText.zip holds more than the app: $(head -3 <<<"$EXTRA" | tr '\n' ' ')"; exit 1; }
echo "Downloads verified"

if [[ "$MODE" == publish ]]; then
    gh release edit "$TAG" --repo "$REPO" --draft=false
    URL="$(gh release view "$TAG" --repo "$REPO" --json url --jq .url)"
    echo "Published $URL"
    echo "### Released [SpeakText $VERSION]($URL)" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
else
    echo "### Release dry run passed: SpeakText.zip uploads and downloads correctly" \
        >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
fi
