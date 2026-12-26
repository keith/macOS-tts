# The Bazel build

SpeakText is built with [Bazel](https://bazel.build). It replaced the earlier
build (Swift Package Manager, `xcodebuild` and `bundle.sh`) in December 2026.

**State:** on Linux (this branch) one `bazel build` produces the app, the disk
image and the zip, checked as far as Linux can: architectures, permissions,
Info.plist and signatures. Nothing built this way has been opened on a Mac
yet, and neither has the build on a Mac been run: no Mac was available. If
something fails there, the error is the thing to fix.

On this branch a Mac is set up to build with the same compiler, linker and
Apple SDK as Linux, with the aim that both build the same `SpeakText.app`,
byte for byte ("The same app from a Mac and from Linux", below). `main`
builds with Xcode's own compiler instead.

## Building on a Mac

You need Xcode, [Bazelisk](https://github.com/bazelbuild/bazelisk)
(`brew install bazelisk`) and an Apple Silicon Mac. Bazelisk installs itself
as `bazel` and downloads the Bazel version named in `.bazelversion`.

```bash
bazel run //SpeakText:SpeakText      # build and open the app
bazel build //SpeakText:SpeakText    # bazel-bin/SpeakText/SpeakText.zip
bazel build //SpeakText:downloads    # bazel-bin/SpeakText/dist/SpeakText.dmg and SpeakText.zip
```

`SpeakText.zip` holds `SpeakText.app`, ad-hoc signed. The first build
downloads the build rules, the dependencies and the toolchain: swift.org's
Swift for macOS (about 1.6 GB), LLVM and the Apple SDK tree. Xcode is still
needed, for the tools that put the bundle together and sign it and for
Apple's Swift macros; Xcode 27 is what the toolchain expects. Later builds
are incremental.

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
| `SpeakText/BuildEnvironment.plist` | What Info.plist says the app was built with, pinned. |
| `tools/bundle_manifest.py` | Fingerprints a built app, to compare two builds. |
| `third_party/keyboard_shortcuts/` | [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) 2.4.0, built from source. |
| `third_party/sparkle/` | [Sparkle](https://sparkle-project.org) 2.11.1, the released framework. |
| `third_party/uv/` | [uv](https://github.com/astral-sh/uv) 0.6.6 for Apple Silicon, copied into `Contents/Resources`. |
| `third_party/rules_apple_patches/` | Patches to rules_apple (below, and "Notes on the setup"). |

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
`plutil`, ...). `.bazelrc` uses its compiler and linker on a Mac as well; the
bundling tools there are Xcode's.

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

### The same app from a Mac and from Linux

The aim is that `SpeakText.app` built on a Mac is, byte for byte, the one
built on Linux. **This has not been measured: the Mac side has never been
run.** What each machine uses for everything that ends up in the app:

| | Linux | Mac |
|---|---|---|
| Swift compiler | swift.org's Swift 6.4.0 | the same release, for macOS |
| C compiler, linker | LLVM 23.1.2 (clang, lld) | the same release, for macOS |
| Apple SDK | the tree above | the same tree, not Xcode's SDK |
| Info.plist's build-machine keys | `SpeakText/BuildEnvironment.plist` | the same file |
| Sparkle, uv, the shortcut strings | pinned downloads | the same |
| Apple's Swift macros (`#Preview`, SwiftUI's) | rules_applecross's own plugins | the installed Xcode's plugins |
| Bundling and signing (`codesign`, `lipo`) | rules_applecross's own tools | Apple's, from Xcode and macOS |

The first five rows are the same input on both machines. The last two are
where a Mac still uses what is installed on it. rules_applecross writes its
plugins and tools to produce what Xcode's produce and checks them against
Xcode 27, so with Xcode 27 on the Mac they are meant to match; with another
Xcode they may not. The disk image is left out of the aim: on a Mac it is
written by `hdiutil`, whose images differ from run to run. The zip is
written the same way on both.

Two things make the Mac side pinned:

- `.bazelrc` registers rules_applecross's toolchains on a Mac too. They
  compile with swift.org's Swift and LLVM against the downloaded SDK; without
  them a Mac would compile with Xcode's compiler, whose output differs.
- Info.plist normally records the Xcode and macOS of the machine that builds
  (`DTXcode`, `DTXcodeBuild`, `DTSDKBuild`, `DTSDKName`, `DTPlatformBuild`,
  `DTPlatformVersion`, `BuildMachineOSBuild`). Those keys now come from
  `SpeakText/BuildEnvironment.plist`
  (`speaktext_pinned_environment_plist.patch` to rules_apple). They describe
  the pinned SDK, and their values are the ones Linux wrote before, so the
  Linux build did not change by a byte. `tools/package_linux.sh` fails if the
  file names another SDK than the program was linked against.

To compare, build the app's fingerprint on both machines at the same commit
and with the same flags:

```bash
bazel build //SpeakText:manifest       # bazel-bin/SpeakText/dist/SpeakText.manifest.txt
python3 tools/bundle_manifest.py compare MAC.manifest.txt LINUX.manifest.txt
```

The manifest has the SHA-256 of every file in the app, and of each part of
every program, so a difference says where it comes from: `__TEXT,__text` is
the compiler's output, `code signature` is `codesign`'s, `Info.plist` the
pinned keys. `compare` also takes Bazel's `SpeakText.zip` or an unpacked
folder. In CI, starting the workflow by hand on this branch (Actions → CI →
Run workflow) runs `compare-mac`, which builds on a Mac and compares with
that run's Linux build.

### What is different from a build with Xcode

- The compiler is swift.org's Swift 6.4.0, not Xcode's. It is newer than the
  Swift that built the SDK (6.3.2), so it can read the SDK's interfaces.
- On Linux, signing and the disk image are done by rules_applecross's tools,
  not Apple's `codesign` and `hdiutil`.
- On Linux the app cannot be started, so the self-test and the automatic
  update test (which the macOS workflow runs) do not run there.

### Notes on the setup

- `third_party/rules_apple_patches/rules_apple_*.patch` are copied from
  rules_applecross: Bazel only applies module patches kept in the root module.
  Update them together with the rules_applecross commit in `MODULE.bazel`.
- KeyboardShortcuts' strings bundle is imported as it is, not compiled: its
  Arabic file has unescaped quotes, which rules_applecross's `plutil` rejects,
  and rules_applecross does not pass its tools to rules_apple's `.strings`
  compile action in the sandbox.
- C and C++ for Linux itself (the tools the build runs) are compiled by the
  toolchain rules_applecross recommends for that,
  `@apple_cross_toolchain//linux:cc_toolchain` (`.bazelrc`): the clang that
  comes with swift.org's Swift, with Ubuntu's libraries as its sysroot.
  `MODULE.bazel` does not depend on the `llvm` module (hermetic-llvm);
  rules_applecross brings it in for itself. Only the SDK rule still downloads
  hermetic-llvm's `pkgutil`, to unpack Apple's package.
- `speaktext_pinned_environment_plist.patch` is ours, and comes after
  rules_applecross's because it changes the same files. A patch to several
  files needs a `diff --git` line before each file: without them Bazel
  failed to apply it, though `patch` accepted it.
- `third_party/rules_applecross_patches/` holds the one change to
  rules_applecross (see "The Apple SDK"). `git_override` in `MODULE.bazel`
  applies it.
- swift.org's Swift for macOS is a `.pkg`, which Bazel can only unpack on a
  Mac, so the Mac toolchain cannot even be analysed on Linux.
- To move to another macOS SDK, change `macos_sdk_version`, the package URL
  and its SHA-256 in `MODULE.bazel`, and the SDK's version and build in
  `SpeakText/BuildEnvironment.plist`. hermetic-llvm's `MODULE.bazel` is where
  to find the current ones.
