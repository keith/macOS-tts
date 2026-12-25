# The Bazel build

SpeakText is built with [Bazel](https://bazel.build). It replaced the earlier
build (Swift Package Manager, `xcodebuild` and `bundle.sh`) in December 2026.

**State:** on Linux (this branch) the build produces a complete app, disk
image and zip, checked as far as Linux can: architectures, permissions,
Info.plist and signatures. Nothing built this way has been opened on a Mac
yet, and neither has the build on a Mac been run: no Mac was available. If
something fails there, the error is the thing to fix.

## Building on a Mac

You need Xcode and [Bazelisk](https://github.com/bazelbuild/bazelisk)
(`brew install bazelisk`). Bazelisk installs itself as `bazel` and downloads
the Bazel version named in `.bazelversion`.

```bash
bazel run //SpeakText:SpeakText      # build and open the app
bazel build //SpeakText:SpeakText    # bazel-bin/SpeakText/SpeakText.zip
```

The zip holds `SpeakText.app`, ad-hoc signed. The first build downloads the
build rules and the dependencies and takes a few minutes; later ones are
incremental.

### Version, build number, update key

`SpeakText/Info.plist` has everything except three values that the build
adds (`SpeakText/stamp.bzl`):

```bash
bazel build //SpeakText:SpeakText \
    --//SpeakText:version=1.4.1 \
    --//SpeakText:build_number=90.12 \
    --//SpeakText:sparkle_public_key=<base64 Ed25519 public key>
```

| Flag | Info.plist key | Default |
|---|---|---|
| `--//SpeakText:version` | `CFBundleShortVersionString` | `1.0.0` |
| `--//SpeakText:build_number` | `CFBundleVersion` | `1` |
| `--//SpeakText:sparkle_public_key` | `SUPublicEDKey` | none: automatic updates off |

CI and releases set all three (`.github/workflows/build.yml`). The `.dmg` and
the release `.zip` (the app plus `Read Me.txt`) are made in that workflow from
Bazel's output, with `hdiutil` and `ditto`.

## How it is put together

| | |
|---|---|
| `MODULE.bazel` | The build rules (apple_support, rules_swift, rules_apple) and the three downloads below, each pinned by SHA-256. |
| `.bazelrc` | Apple Silicon, macOS 14, optimized. |
| `SpeakText/BUILD.bazel` | The app: one `swift_library` and one `macos_application`. |
| `third_party/keyboard_shortcuts/` | [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) 2.4.0, built from source. |
| `third_party/sparkle/` | [Sparkle](https://sparkle-project.org) 2.11.1, the released framework. |
| `third_party/uv/` | [uv](https://github.com/astral-sh/uv) 0.6.6 for Apple Silicon, copied into `Contents/Resources`. |
| `third_party/rules_apple_patches/` | One patch to rules_apple (below). |

Things that are not obvious:

- **KeyboardShortcuts' strings.** The Swift Package Manager generates a
  `Bundle.module` for a package's resources; Bazel does not. The strings are
  copied as `KeyboardShortcuts_KeyboardShortcuts.bundle` into
  `Contents/Resources`, and `bundle_module.swift` provides a `Bundle.module`
  that finds it there. If the bundle is ever missing, the shortcut recorder
  shows untranslated text instead of crashing (the generated accessor's crash
  was the 1.1.0 Settings bug).
- **Sparkle is Apple Silicon only here.** Its release is universal, so
  `third_party/sparkle/thin.py` keeps the arm64 code of each file when Bazel
  fetches it. Each architecture carries its own signature, so Sparkle's
  helpers stay signed by the Sparkle project.
- **The rules_apple patch.** `apple_dynamic_framework_import` copies every
  file of a framework except its main binary without the executable bit.
  Sparkle's helpers (`Autoupdate`, `Updater.app`, two XPC services) must be
  executable, or updates cannot install. The patch keeps the bit.
- **To update a dependency,** change its URL and `sha256` in `MODULE.bazel`.

## Building on Linux

This branch adds
[rules_applecross](https://github.com/apple-cross-toolchain/rules_applecross),
which cross-compiles for macOS from Linux: swift.org's Swift compiler, LLVM's
linker, and clean-room versions of Apple's bundling tools (`codesign`, `dmg`,
`plutil`, ...). `.bazelrc` switches to it on a Linux host only; a Mac still
uses Xcode.

```bash
tools/fetch_apple_sdk.sh             # once: the Apple SDK, into .apple-sdk/
bazel build //SpeakText:SpeakText    # bazel-bin/SpeakText/SpeakText.zip
tools/package_linux.sh               # both of the above, plus checks, zip and dmg
```

Needs [Bazelisk](https://github.com/bazelbuild/bazelisk), `curl`, `tar`,
`zstd` and `python3`, on x86_64 or arm64 Linux. Measured on an x86_64
container, 2026-12-25: the SDK takes 15 seconds to fetch, a build from nothing
about 3 minutes (most of it downloading and compiling Bazel's own tools), and
a rebuild after a change well under a minute.

`tools/package_linux.sh` writes `SpeakText/dist-linux/SpeakText.zip` and
`SpeakText.dmg` and fails if the app is not what a release should be: any
program that is not arm64 only or not executable, a wrong Sparkle framework
layout, missing strings, wrong version, build number, update key or feed, or
a signature that rules_applecross's `codesign --verify` rejects. It takes the
version from `SPEAKTEXT_VERSION`, `SPEAKTEXT_BUILD_NUMBER` and
`SPEAKTEXT_ED_PUBLIC_KEY`, like the macOS workflow. CI runs it on Linux
whenever the app changes.

### The Apple SDK

`tools/fetch_apple_sdk.sh` assembles `.apple-sdk/` (untracked, about 900 MB)
from public downloads, each pinned by SHA-256:

- **Apple's macOS SDK** (26.5), from the Command Line Tools package on
  Apple's software update server: the same file, URL and checksum that
  [hermetic-llvm](https://github.com/hermeticbuild/hermetic-llvm) (the `llvm`
  module) uses for its macOS sysroot, unpacked with hermetic-llvm's `pkgutil`.
  hermetic-llvm keeps only the C headers and a few frameworks; this keeps the
  whole SDK, since Swift needs the frameworks' Swift interfaces. The app is
  compiled and linked against this. It is Apple's software under Apple's
  license: it is downloaded to your machine and never committed.
- **The frame around it,** from
  [apple-sdk-gen](https://github.com/apple-cross-toolchain/apple-sdk-gen):
  the Xcode.app-shaped layout, compiler runtime libraries, and the settings
  files of the iOS, tvOS, watchOS and visionOS SDKs, which rules_applecross
  expects to exist. Nothing is built against those.

apple-sdk-gen's own macOS SDK, generated from Apple's documentation, was
tried first and cannot compile this app: a file that only imports Foundation
fails with 1,182 errors inside the SDK's Swift interface (SwiftUI 1,020,
AppKit 614), and it has no Carbon, which KeyboardShortcuts needs.

Two details the script handles: the SDK's Ruby headers contain a symlink that
points at its own folder, which Bazel refuses, so it is removed; and the
platform's Info.plist is set to the SDK's version.

### What is different from a build on a Mac

- The compiler is swift.org's Swift 6.4.0, not Xcode's. It is newer than the
  Swift that built the SDK (6.3.2), so it can read the SDK's interfaces.
- Signing, the disk image and the zip are made by rules_applecross's tools,
  not Apple's `codesign`, `hdiutil` and `ditto`.
- The app cannot be started, so the self-test and the automatic update test
  (which the macOS workflow runs) do not run here.

### Notes on the setup

- `third_party/rules_apple_patches/rules_apple_*.patch` are copied from
  rules_applecross: Bazel only applies module patches kept in the root module.
  Update them together with the rules_applecross commit in `MODULE.bazel`.
- KeyboardShortcuts' strings bundle is imported as it is, not compiled: its
  Arabic file has unescaped quotes, which rules_applecross's `plutil` rejects,
  and rules_applecross does not pass its tools to rules_apple's `.strings`
  compile action in the sandbox.
- After `tools/fetch_apple_sdk.sh` changes `.apple-sdk/`, tell Bazel:
  `bazel fetch --force --repo=@apple_cross_toolchain`.
