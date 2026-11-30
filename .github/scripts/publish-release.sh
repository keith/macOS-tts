#!/usr/bin/env bash
# Publish SpeakText.dmg and SpeakText.zip as GitHub release downloads.
#
# Usage: publish-release.sh <publish|dry-run> <tag> <version> <assets-dir>
#
# The release is always created as a draft first. The uploaded assets are then
# downloaded back and checked (names, checksums, app inside the zip). Only then:
#   publish  -> the draft is published (as a pre-release if the version has a "-suffix")
#   dry-run  -> the draft is deleted; no tag is ever created
# So a release can never go public with a missing or corrupt download.
#
# Needs: gh (authenticated via GH_TOKEN), GITHUB_REPOSITORY, GITHUB_SHA.
set -euo pipefail

MODE="$1"; TAG="$2"; VERSION="$3"; ASSETS="$4"
REPO="${GITHUB_REPOSITORY:?}"
FILES=(SpeakText.dmg SpeakText.zip)

case "$MODE" in publish|dry-run) ;; *) echo "mode must be publish or dry-run" >&2; exit 2 ;; esac

WORK="$(mktemp -d)"
cd "$ASSETS"
for f in "${FILES[@]}"; do
    test -s "$f" || { echo "::error::missing release asset $f"; exit 1; }
done
sha256sum "${FILES[@]}" > SHA256SUMS
cat SHA256SUMS

cat > "$WORK/notes.md" <<'EOF'
### Download

- **SpeakText.dmg**: open it and drag SpeakText into Applications.
- **SpeakText.zip**: the same app, zipped.

The app is ad-hoc signed, not notarized, so macOS quarantines it on download. Clear that once after installing:

```
xattr -dr com.apple.quarantine /Applications/SpeakText.app
```

Requires macOS 14+ on Apple Silicon. Local AI models are downloaded the first time you use each one.
EOF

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
    --notes-file "$WORK/notes.md" \
    --generate-notes \
    "${PRERELEASE[@]}"

echo "Verifying uploaded downloads"
gh release view "$TAG" --repo "$REPO" --json assets \
    --jq '.assets[] | "\(.name)\t\(.size) bytes\t\(.state)"'
mkdir "$WORK/dl"
gh release download "$TAG" --repo "$REPO" --dir "$WORK/dl"
(cd "$WORK/dl" && sha256sum --check --strict SHA256SUMS)
unzip -l "$WORK/dl/SpeakText.zip" | grep -q 'SpeakText.app/Contents/MacOS/SpeakText$' \
    || { echo "::error::SpeakText.zip does not contain the app binary"; exit 1; }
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
