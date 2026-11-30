#!/bin/bash
set -euo pipefail

# Build SpeakText as a proper macOS .app bundle with vendored uv.
#
# Usage:
#   ./bundle.sh              # Build release .app
#   ./bundle.sh --debug      # Build debug .app
#
# Output: build/SpeakText.app

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

CONFIG="release"
if [[ "${1:-}" == "--debug" ]]; then
    CONFIG="debug"
fi

APP_NAME="SpeakText"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

UV_VERSION="0.6.6"
ARCH="$(uname -m)"  # arm64 or x86_64

echo "=== Building $APP_NAME ($CONFIG, $ARCH) ==="

# ── 1. Build the Swift binary ────────────────────────────────────────────────
echo "Building Swift binary..."
swift build -c "$CONFIG"

BINARY_PATH=".build/$CONFIG/$APP_NAME"
if [[ ! -f "$BINARY_PATH" ]]; then
    echo "ERROR: Binary not found at $BINARY_PATH"
    exit 1
fi

# ── 2. Create .app bundle structure ──────────────────────────────────────────
echo "Creating app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES"

# Copy binary
cp "$BINARY_PATH" "$MACOS_DIR/$APP_NAME"

# Copy Info.plist, optionally stamping the version (used by CI/release builds)
cp "$SCRIPT_DIR/Info.plist" "$CONTENTS/Info.plist"
if [[ -n "${SPEAKTEXT_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SPEAKTEXT_VERSION" "$CONTENTS/Info.plist"
fi
if [[ -n "${SPEAKTEXT_BUILD_NUMBER:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $SPEAKTEXT_BUILD_NUMBER" "$CONTENTS/Info.plist"
fi

# ── 3. Vendor uv ─────────────────────────────────────────────────────────────
UV_BINARY="$RESOURCES/uv"

if [[ -f "$UV_BINARY" ]]; then
    echo "uv already vendored."
else
    if [[ "$ARCH" == "arm64" ]]; then
        UV_PLATFORM="aarch64-apple-darwin"
    else
        UV_PLATFORM="x86_64-apple-darwin"
    fi

    UV_CACHE="/tmp/speaktext-uv-${UV_VERSION}-${UV_PLATFORM}.tar.gz"

    if [[ -f "$UV_CACHE" ]]; then
        echo "Using cached uv $UV_VERSION from $UV_CACHE"
    else
        echo "Downloading uv $UV_VERSION for $ARCH..."
        UV_URL="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${UV_PLATFORM}.tar.gz"
        echo "  URL: $UV_URL"
        curl -fsSL "$UV_URL" -o "$UV_CACHE"
    fi

    UV_TMP="$(mktemp -d)"
    tar -xzf "$UV_CACHE" -C "$UV_TMP"

    # The tarball extracts to uv-<platform>/uv
    UV_EXTRACTED=$(find "$UV_TMP" -name "uv" -type f ! -name "*.tar.gz" | head -1)
    if [[ -z "$UV_EXTRACTED" ]]; then
        echo "ERROR: Could not find uv binary in downloaded archive"
        rm -rf "$UV_TMP"
        exit 1
    fi

    cp "$UV_EXTRACTED" "$UV_BINARY"
    chmod +x "$UV_BINARY"
    rm -rf "$UV_TMP"

    echo "  uv vendored at $UV_BINARY"
fi

# ── 4. Ad-hoc code sign ─────────────────────────────────────────────────────
echo "Code signing..."
codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || {
    echo "  (codesign not available — skipping)"
}

# ── 5. Summary ───────────────────────────────────────────────────────────────
APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
echo ""
echo "=== Build complete ==="
echo "  App:    $APP_BUNDLE"
echo "  Size:   $APP_SIZE"
echo "  Binary: $MACOS_DIR/$APP_NAME"
echo "  uv:     $UV_BINARY"
echo ""
echo "To run:  open $APP_BUNDLE"
echo "To install: cp -r $APP_BUNDLE /Applications/"
