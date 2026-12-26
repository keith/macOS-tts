# The Bazel build

SpeakText is built with [Bazel](https://bazel.build). It replaced the earlier
build (Swift Package Manager, `xcodebuild` and `bundle.sh`) in December 2026.

**State:** the same build files produce the app on Linux, on the
`applecross-linux-build` branch, which adds a cross-compiling toolchain. The
build on a Mac, which is what `main` does, has not been run yet: no Mac was
available when it was written. If it fails there, the error is the thing to
fix.

## Building on a Mac

You need Xcode and [Bazelisk](https://github.com/bazelbuild/bazelisk)
(`brew install bazelisk`). Bazelisk installs itself as `bazel` and downloads
the Bazel version named in `.bazelversion`.

```bash
bazel run //SpeakText:SpeakText      # build and open the app
bazel build //SpeakText:SpeakText    # bazel-bin/SpeakText/SpeakText.zip
```

`SpeakText.zip` holds `SpeakText.app`, ad-hoc signed. The first build
downloads the build rules and the dependencies and takes a few minutes; later
ones are incremental.

### The download

A release's download, `SpeakText.zip`, holds `SpeakText.app` and `Read Me.txt`.
Bazel builds both parts; the workflow (`.github/workflows/build.yml`) puts
them together, because in between it signs the app with the Developer ID
certificate and has Apple notarize it
(`.github/scripts/sign_and_notarize.sh`), which needs the keychain and
Apple's service.

`bazel build //SpeakText:read_me` writes `bazel-bin/SpeakText/dist/Read Me.txt`
from `docs/INSTALL.md` and `CHANGELOG.md` (`.github/scripts/release_notes.py`);
a version without a changelog section gets the newest section's notes.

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
without `VISIBILITY=PUBLIC`, so build pages stay private. Not tried with a key.

## How it is put together

| | |
|---|---|
| `MODULE.bazel` | The build rules (apple_support, rules_swift, rules_apple, rules_python) and the three downloads below, each pinned by SHA-256. |
| `.bazelrc` | Apple Silicon, macOS 14, optimized; BuildBuddy. |
| `SpeakText/BUILD.bazel` | The app (one `swift_library`, one `macos_application`), `Read Me.txt` and the fingerprint. |
| `SpeakText/packaging.bzl` | The rules for the last two. |
| `tools/bundle_manifest.py` | Fingerprints a built app, to compare two builds. |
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
  helpers stay signed by the Sparkle project until a release signs
  everything with the Developer ID certificate.
- **The rules_apple patch.** `apple_dynamic_framework_import` copies every
  file of a framework except its main binary without the executable bit.
  Sparkle's helpers (`Autoupdate`, `Updater.app`, two XPC services) must be
  executable, or updates cannot install. The patch keeps the bit.
- **To update a dependency,** change its URL and `sha256` in `MODULE.bazel`.

## Building on Linux

The `applecross-linux-build` branch adds
[rules_applecross](https://github.com/apple-cross-toolchain/rules_applecross)
and builds the same app on Linux, against Apple's macOS SDK from the Command
Line Tools package, which Bazel downloads. Builds there are reproducible: the
same commit and flags give the same app, byte for byte. Its copy of this file
says how.

A Mac here on `main` does not build the same `SpeakText.app` as Linux:
it compiles with Xcode's compiler, and Linux with swift.org's. The branch
makes a Mac use the same compiler, linker and SDK as Linux, with the aim of
one identical app from both; that has not been run on a Mac yet. To see how
two builds differ, build the app's fingerprint on each and compare:

```bash
bazel build //SpeakText:manifest       # bazel-bin/SpeakText/dist/SpeakText.manifest.txt
python3 tools/bundle_manifest.py compare ONE.manifest.txt OTHER.manifest.txt
```

The manifest has the SHA-256 of every file in the app, and of each part of
every program, so a difference says where it comes from: `__TEXT,__text` is
the compiler's output, `code signature` is `codesign`'s.
