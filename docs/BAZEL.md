# The Bazel build

SpeakText is built with [Bazel](https://bazel.build). It replaced the earlier
build (Swift Package Manager, `xcodebuild` and `bundle.sh`) in December 2026.

**State:** the same build files produce a complete app on Linux, on the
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

The `applecross-linux-build` branch adds
[rules_applecross](https://github.com/apple-cross-toolchain/rules_applecross)
and builds the same app on Linux, against Apple's macOS SDK from the Command
Line Tools package. Its copy of this file says how.
