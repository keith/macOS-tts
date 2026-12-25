#!/bin/bash
set -euo pipefail

# Assemble the Apple SDK tree that the Linux build compiles against, in
# .apple-sdk/ (untracked; MODULE.bazel's apple_sdk_path points at it).
#
# Usage: tools/fetch_apple_sdk.sh [--force]
#
# Run it once on a Linux machine before `bazel build`. A Mac does not need it:
# there the build uses Xcode.
#
# The tree is an Xcode.app-shaped folder made from two public downloads:
#
#   - macOS SDK: Apple's own, from the Command Line Tools package on Apple's
#     software update server. Same file, URL and checksum as hermetic-llvm
#     (the `llvm` module) uses for its macOS sysroot. This is what the app is
#     compiled and linked against.
#   - Everything around it (the folder layout, compiler runtime libraries,
#     and placeholder SDKs for iOS, tvOS, watchOS and visionOS, which
#     rules_applecross expects to exist): apple-sdk-gen's documentation-
#     generated tree. Nothing is built against the placeholders.
#
# Needs: curl, tar, zstd, python3, sha256sum. Downloads about 110 MB and
# writes about 1 GB.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.apple-sdk"

MACOS_SDK_VERSION="26.5"
CLT_PKG_SHA256="debe353b27a13cd678b26ab216a040acf07b62c0639d8ac522df4ca07d121eb2"
CLT_PKG_URLS=(
    "https://swcdn.apple.com/content/downloads/33/19/140-17812-A_21ZLMMLY4E/zu3xwktttpoe71qiawhzgzvqss6rovawsa/CLTools_macOSNMOS_SDK.pkg"
    "https://web.archive.org/web/20260902184416id_/https://swcdn.apple.com/content/downloads/33/19/140-17812-A_21ZLMMLY4E/zu3xwktttpoe71qiawhzgzvqss6rovawsa/CLTools_macOSNMOS_SDK.pkg"
)
CLT_SDK_PREFIX="Payload/Library/Developer/CommandLineTools/SDKs/MacOSX${MACOS_SDK_VERSION}.sdk"

STUB_SHA256="ab3cbd0d1c1f4435b3d69e1c70a2154ede8f1cc1c36a3570e8332a248c72c673"
STUB_URLS=("https://github.com/apple-cross-toolchain/apple-sdk-gen/releases/download/0.0.5/stub-sdks-27.0.tar.zst")

# hermetic-llvm's prebuilt pkgutil, which unpacks Apple's .pkg on Linux.
EXTRAS_VERSION="20260429"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  EXTRAS_TARGET="linux-amd64-musl"; EXTRAS_SHA256="418a27a0ab8ecf46e2e00bd4381efc0bcb54c28312261c4f36114842e5ecb20e" ;;
    Linux-aarch64) EXTRAS_TARGET="linux-arm64-musl"; EXTRAS_SHA256="5f6bcc5a806902de3e6564675bb9a75cdcbc6167af05e0c888b9930b8890b2e1" ;;
    Darwin-*) echo "A Mac builds with Xcode and does not need this." >&2; exit 1 ;;
    *) echo "Unsupported host: $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
EXTRAS_URLS=("https://github.com/hermeticbuild/hermetic-llvm/releases/download/prebuilts-extras-${EXTRAS_VERSION}/toolchain-extra-prebuilts-${EXTRAS_VERSION}-${EXTRAS_TARGET}.tar.zst")

for TOOL in curl tar zstd python3 sha256sum; do
    command -v "$TOOL" >/dev/null || { echo "Missing: $TOOL" >&2; exit 1; }
done

STAMP="macos-$MACOS_SDK_VERSION $CLT_PKG_SHA256 $STUB_SHA256"
if [[ "${1:-}" != "--force" && -f "$OUT/.complete" && "$(cat "$OUT/.complete")" == "$STAMP" ]]; then
    echo ".apple-sdk is up to date (macOS SDK $MACOS_SDK_VERSION)."
    exit 0
fi

WORK="$(mktemp -d "$ROOT/.apple-sdk.tmp.XXXXXX")"
trap 'chmod -R u+w "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

# fetch <output> <sha256> <url>...
fetch() {
    local out="$1" sha="$2" url
    shift 2
    for url in "$@"; do
        echo "Downloading $url"
        if curl -fL --retry 3 --silent --show-error -o "$out" "$url" &&
            echo "$sha  $out" | sha256sum --check --quiet; then
            return 0
        fi
        echo "  failed or checksum mismatch; trying the next source" >&2
    done
    echo "Could not download $(basename "$out")" >&2
    return 1
}

fetch "$WORK/stub.tar.zst" "$STUB_SHA256" "${STUB_URLS[@]}"
fetch "$WORK/clt.pkg" "$CLT_PKG_SHA256" "${CLT_PKG_URLS[@]}"
fetch "$WORK/extras.tar.zst" "$EXTRAS_SHA256" "${EXTRAS_URLS[@]}"

echo "Unpacking..."
mkdir "$WORK/tree" "$WORK/extras"
# Placeholder SDKs: keep each one's settings, drop its (unused) contents, and
# leave out the generated macOS SDK, which Apple's replaces.
tar --zstd -xf "$WORK/stub.tar.zst" -C "$WORK/tree" \
    --exclude='*/MacOSX.platform/Developer/SDKs/*' \
    --exclude='*/SDKs/*.sdk/System' \
    --exclude='*/SDKs/*.sdk/usr'
tar --zstd -xf "$WORK/extras.tar.zst" -C "$WORK/extras"
PKGUTIL="$(find "$WORK/extras" -type f -name pkgutil | head -1)"
[[ -x "$PKGUTIL" ]] || { echo "pkgutil not found in hermetic-llvm's prebuilts" >&2; exit 1; }

PLATFORM="$WORK/tree/Xcode.app/Contents/Developer/Platforms/MacOSX.platform"
SDKS="$PLATFORM/Developer/SDKs"
[[ -d "$SDKS" ]] || { echo "Unexpected layout in apple-sdk-gen's archive" >&2; exit 1; }
"$PKGUTIL" --include "$CLT_SDK_PREFIX/**" \
    --strip-components "$(awk -F/ '{print NF}' <<<"$CLT_SDK_PREFIX")" \
    --expand-full "$WORK/clt.pkg" "$SDKS/MacOSX.sdk"
[[ -f "$SDKS/MacOSX.sdk/SDKSettings.json" ]] || { echo "The macOS SDK did not unpack" >&2; exit 1; }
ln -s MacOSX.sdk "$SDKS/MacOSX${MACOS_SDK_VERSION}.sdk"

python3 - "$WORK/tree" "$PLATFORM/Info.plist" "$MACOS_SDK_VERSION" <<'PY'
import os, re, sys

tree, platform_plist, sdk_version = sys.argv[1:]

# Bazel refuses a directory tree with a symlink that leads back into its own
# ancestors (the SDK's Ruby headers have one: ruby/ruby -> .).
removed = 0
for root, dirs, files in os.walk(tree):
    for name in dirs + files:
        path = os.path.join(root, name)
        if os.path.islink(path):
            target = os.path.realpath(path)
            if (os.path.realpath(root) + os.sep).startswith(target + os.sep):
                os.remove(path)
                removed += 1
print("removed %d looping symlink(s)" % removed)

# The platform describes the SDK that is really inside it.
with open(platform_plist) as f:
    text = f.read()
text = re.sub(
    r"(<key>(?:DTPlatformVersion|CFBundleShortVersionString|CFBundleVersion|Version)</key>\s*<string>)[^<]*",
    lambda m: m.group(1) + sdk_version, text)
with open(platform_plist, "w") as f:
    f.write(text)
PY

echo "$STAMP" > "$WORK/tree/.complete"
chmod -R u+w "$OUT" 2>/dev/null || true
rm -rf "$OUT"
mv "$WORK/tree" "$OUT"
echo "Wrote $OUT ($(du -sh "$OUT" | cut -f1)): macOS SDK $MACOS_SDK_VERSION."
echo "If Bazel already fetched the toolchain: bazel fetch --force --repo=@apple_cross_toolchain"
