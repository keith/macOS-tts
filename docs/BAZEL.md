# The Bazel build

SpeakText is built with [Bazel](https://bazel.build). It replaced the earlier
build (Swift Package Manager, `xcodebuild` and `bundle.sh`) in December 2026.

**State:** on Linux (this branch) one `bazel build` produces the app, the disk
image and the zip, checked as far as Linux can: architectures, permissions,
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
bazel build //SpeakText:downloads    # bazel-bin/SpeakText/dist/SpeakText.dmg and SpeakText.zip
```

`SpeakText.zip` holds `SpeakText.app`, ad-hoc signed. The first build
downloads the build rules and the dependencies and takes a few minutes; later
ones are incremental.

### The downloads

`//SpeakText:downloads` builds what a release publishes
(`SpeakText/packaging.bzl`, `tools/package.py`):

| Target | Output in `bazel-bin/SpeakText/dist/` | Holds |
|---|---|---|
| `//SpeakText:dmg` | `SpeakText.dmg` | the app, `Read Me.txt`, a link to /Applications |
| `//SpeakText:zip` | `SpeakText.zip` | the app, `Read Me.txt` |
| `//SpeakText:read_me` | `Read Me.txt` | the install steps and the notes of the version being built |

`Read Me.txt` comes from `docs/INSTALL.md` and `CHANGELOG.md`
(`.github/scripts/release_notes.py`); a version without a changelog section
gets the newest section's notes.

On a Mac the disk image is written by `hdiutil`, outside Bazel's sandbox
(`.bazelrc`); on Linux, by rules_applecross's `dmg`.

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

CI and releases set all three (`.github/workflows/build.yml`).

### BuildBuddy

`--config=buildbuddy` (`.bazelrc`) stores what Bazel builds and downloads at
[BuildBuddy](https://www.buildbuddy.io) and gives each build a page there. It
needs an API key, which a free account has: tried without one on 2026-12-26,
the cache answered "PERMISSION_DENIED: Missing API key" (the build went on
without it), and BuildBuddy announces the end of all keyless access.

- **CI:** add the key as the repository secret `BUILDBUDDY_API_KEY`. With it,
  every Bazel build in CI and releases uses BuildBuddy
  (`.github/scripts/configure_buildbuddy.sh`); without it they build
  everything themselves, as before. Nothing else needs changing.
- **Your own builds:** put these in `.bazelrc.user` (untracked):

  ```
  build --config=buildbuddy
  build --remote_header=x-buildbuddy-api-key=KEY
  build --bes_header=x-buildbuddy-api-key=KEY
  ```

The settings are the ones in keith/rules_multirun and keith/bazel-spm-examples,
without `VISIBILITY=PUBLIC`: this repository is private. Not tried with a key.

## How it is put together

| | |
|---|---|
| `MODULE.bazel` | The build rules (apple_support, rules_swift, rules_apple, rules_python) and the three downloads below, each pinned by SHA-256. |
| `.bazelrc` | Apple Silicon, macOS 14, optimized; BuildBuddy. |
| `SpeakText/BUILD.bazel` | The app (one `swift_library`, one `macos_application`) and the downloads. |
| `SpeakText/packaging.bzl`, `tools/package.py` | The rules and the program that write the zip and the disk image. |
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
bazel build //SpeakText:downloads    # the app, then bazel-bin/SpeakText/dist/SpeakText.dmg and .zip
tools/package_linux.sh               # the same, plus checks; copies to SpeakText/dist-linux/
```

Needs [Bazelisk](https://github.com/bazelbuild/bazelisk) and `python3`, on
x86_64 or arm64 Linux. Nothing has to be prepared first: Bazel downloads the
compilers, the tools and the Apple SDK. Measured on an x86_64 container,
2026-12-26: a build from an empty Bazel output tree takes about 4.5 minutes
(of which the SDK about 1), with the downloads already in Bazel's download
cache; a rebuild after a change, well under a minute.

`tools/package_linux.sh` fails if the app is not what a release should be: any
program that is not arm64 only or not executable, a wrong Sparkle framework
layout, missing strings, wrong version, build number, update key or feed, a
signature that rules_applecross's `codesign --verify` rejects, or (where
`7z` is installed to read it) a disk image without the app, `Read Me.txt` or
the Applications link. It takes the version from `SPEAKTEXT_VERSION`,
`SPEAKTEXT_BUILD_NUMBER` and `SPEAKTEXT_ED_PUBLIC_KEY`, like the macOS
workflow. CI runs it on Linux whenever the app changes.

### The Apple SDK

Bazel fetches the SDK like any other dependency: the repository rule in
`third_party/apple_sdk/apple_sdk.bzl` (set up in `MODULE.bazel`) assembles the
Xcode.app-shaped tree that rules_applecross wants, about 900 MB, from public
downloads, each pinned by SHA-256:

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

rules_applecross itself takes its SDK from a folder in the workspace, a ready
archive or an Xcode. `third_party/rules_applecross_patches/sdk_from_repository.patch`
adds a fourth source, `apple_sdk_label`: a tree that another repository rule
made, which is what lets Bazel do the download.

apple-sdk-gen's own macOS SDK, generated from Apple's documentation, was
tried first and cannot compile this app: a file that only imports Foundation
fails with 1,182 errors inside the SDK's Swift interface (SwiftUI 1,020,
AppKit 614), and it has no Carbon, which KeyboardShortcuts needs.

Two details the rule handles: the SDK's Ruby headers contain a symlink that
points at its own folder, which Bazel refuses, so it is removed; and the
platform's Info.plist is set to the SDK's version.

### The same bytes every time

A Linux build is reproducible: the same commit and the same three flags give
the same `SpeakText.dmg` and `SpeakText.zip`, byte for byte. Measured on
2026-12-26: three builds from an empty Bazel output tree, in two different
folders, gave one SHA-256 for each file.

```bash
bazel build //SpeakText:downloads --//SpeakText:version=1.4.1 --//SpeakText:build_number=91.1
sha256sum bazel-bin/SpeakText/dist/SpeakText.dmg bazel-bin/SpeakText/dist/SpeakText.zip
```

What makes it so: every compiler and tool is a pinned download, the app is
signed ad hoc (no timestamp, no certificate), and every date in the zip and
the disk image is fixed (1980-01-01). What it does not cover:

- The build number is part of the app, and CI's contains the run number. To
  rebuild a release exactly, pass the build number that release has (it is in
  the app's Info.plist).
- All three builds ran on one x86_64 machine. Another Linux machine, or an
  arm64 one, should give the same bytes but was not compared.
- A build on a Mac is a different build (Xcode's compiler, Apple's `codesign`
  and `hdiutil`, whose images differ from run to run) and has not been run.

### What is different from a build on a Mac

- The compiler is swift.org's Swift 6.4.0, not Xcode's. It is newer than the
  Swift that built the SDK (6.3.2), so it can read the SDK's interfaces.
- Signing and the disk image are done by rules_applecross's tools, not
  Apple's `codesign` and `hdiutil`.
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
- `third_party/rules_applecross_patches/` holds the one change to
  rules_applecross (see "The Apple SDK"). `git_override` in `MODULE.bazel`
  applies it.
- To move to another macOS SDK, change `macos_sdk_version`, the package URL
  and its SHA-256 in `MODULE.bazel`. hermetic-llvm's `MODULE.bazel` is where
  to find the current ones.
