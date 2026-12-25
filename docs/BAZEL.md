# Building with Bazel

Status: **experimental**. The Bazel build is set up but has not produced an
app yet: no Mac has run it, and on Linux it stops at the first Swift compile
(see [Linux](#linux)). Releases and CI still use `SpeakText/bundle.sh`
(xcodebuild) until a Bazel build of the app has been checked on a Mac.

## On a Mac

Needs Xcode and [Bazelisk](https://github.com/bazelbuild/bazelisk)
(`brew install bazelisk`), which reads `.bazelversion`.

```bash
bazel build //SpeakText:SpeakText
```

This uses the installed Xcode through apple_support, rules_swift and
rules_apple, as any Bazel build of a Mac app does. Not yet built this way:
if it fails, the error is the thing to fix.

Not in the Bazel build yet, compared with `bundle.sh`: stamping the version,
build number and update key into Info.plist, and making the `.dmg` and `.zip`.

## Linux

`.bazelrc` switches a Linux host to
[rules_applecross](https://github.com/apple-cross-toolchain/rules_applecross):
swift.org's Swift, LLVM's linker, and clean-room versions of Apple's bundling
tools (`actool`, `codesign`, `dmg`, ...). It fetches everything itself.

What works on Linux (Ubuntu 24.04, x86_64), measured 2026-12-25:

- Bazel resolves the module graph, the patched rules_apple and the cross
  toolchains: about 2.5 minutes from nothing, then seconds.
- The whole build graph for `SpeakText.app` analyzes, including Sparkle,
  KeyboardShortcuts and the bundled `uv`.

What does not: **compiling Swift against the Apple SDK that is configured.**
`MODULE.bazel` points at
[apple-sdk-gen](https://github.com/apple-cross-toolchain/apple-sdk-gen)'s
stub SDKs (release 0.0.5, SDK 27.0), which are generated from Apple's public
developer documentation and contain nothing copied from Xcode. The Swift
interface files it generates for the system frameworks do not compile, so
nothing that imports one does. One-line files that only import a framework:

| `import` | Errors, all inside the SDK's own files |
|---|---|
| Foundation | 1,182 |
| SwiftUI | 1,020 |
| AppKit | 614 |
| AVFoundation | 178 |
| Observation | 57 (a C header the SDK lacks) |
| Carbon (used by KeyboardShortcuts) | not in the SDK at all |

Even where it compiled, apple-sdk-gen's own notes say the documentation gives
no enum values or struct layouts, so an app built against it could link and
still misbehave. It is not an SDK to ship from.

### What a Linux build needs

Apple's real SDKs, packaged from an Xcode `.xip` you downloaded (read the
[Xcode license](https://www.apple.com/legal/sla/docs/xcode.pdf) first; it is
yours to decide where they may be used). rules_applecross makes the archive,
on a Mac or on Linux:

```bash
bazel run @rules_applecross//tools:package_sdks -- ~/Downloads/Xcode_27.2.xip apple-sdks-27.2.tar.gz
```

Then, in `MODULE.bazel`, replace the stub SDK and the Swift 6.4.0 pin with the
Xcode version (it selects the matching Swift), and say where the archive is in
an untracked `.bazelrc.user` (`--distdir=<folder holding the archive>`):

```starlark
apple_cross_toolchain.configure(
    name = "apple_cross_toolchain",
    xcode_version = "27.2",
    apple_sdk_urls = ["https://apple-sdks.invalid/apple-sdks-27.2.tar.gz"],
)
```

rules_applecross's
[docs/consumers.md](https://github.com/apple-cross-toolchain/rules_applecross/blob/main/docs/consumers.md)
covers this in full.

## Notes on the setup

- `third_party/rules_apple_patches/` is copied from rules_applecross: Bazel
  only applies module patches kept in the root module. Update the patches and
  the rules_applecross commit in `MODULE.bazel` together.
- KeyboardShortcuts is built from source. Bazel has no `Bundle.module`, so
  `third_party/keyboard_shortcuts/bundle_module.swift` provides one that looks
  in the app's `Contents/Resources`, and falls back to untranslated text
  instead of crashing when the bundle is missing.
- Its strings bundle is imported as it is. Its Arabic file has unescaped
  quotes, which rules_applecross's `plutil` rejects when asked to compile it.
- Found on the way: rules_applecross does not pass its staged tools to
  rules_apple's `.strings` compile action, so that action cannot find `plutil`
  in the sandbox on Linux. Importing the bundle sidesteps it.
