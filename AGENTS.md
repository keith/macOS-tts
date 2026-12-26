# SpeakText: notes for agents

SpeakText is a macOS app (SwiftUI, Apple Silicon only, macOS 14+) that speaks text with voice models running on the Mac. [README.md](README.md) is the page for users; this file is what you need to change the code, and [docs/BAZEL.md](docs/BAZEL.md) covers the build in depth.

## Layout

| Path | What it is |
|---|---|
| `SpeakText/Sources/SpeakText/` | The app: SwiftUI views, `@Observable` models, services. |
| `SpeakText/python/speaktext_tts.py` | The Python worker that runs the voice models. Embedded into the app as `Services/EmbeddedScript.swift`. |
| `SpeakText/BUILD.bazel`, `MODULE.bazel`, `third_party/` | The Bazel build and its pinned dependencies (KeyboardShortcuts, Sparkle, uv). |
| `.github/workflows/`, `.github/scripts/` | CI and releases. |
| `appcast.xml` | The update feed installed copies read. Written by the release workflow; don't edit it by hand. |
| `CHANGELOG.md`, `docs/INSTALL.md` | Release notes and install steps. Both go onto the release page and into `Read Me.txt` in the download. |

## Building and testing

You need Xcode (the full app) and [Bazelisk](https://github.com/bazelbuild/bazelisk) (`brew install bazelisk`).

```bash
bazel run //SpeakText:SpeakText      # build and open the app
bazel build //SpeakText:SpeakText    # bazel-bin/SpeakText/SpeakText.zip, holding SpeakText.app
```

This branch also builds the app on Linux, with the same commands and nothing to set up first: Bazel downloads the compilers and Apple's macOS SDK. A Mac uses that same compiler and SDK here, so that both build the same app (not yet checked on a Mac). `tools/package_linux.sh` adds checks; see [docs/BAZEL.md](docs/BAZEL.md#building-on-linux).

A plain build is version 1.0.0, ad-hoc signed, with automatic updates off. Releases set the version, build number and update key with flags (docs/BAZEL.md).

After editing the Python worker, regenerate the embedded copy and run its tests. CI checks both:

```bash
python3 SpeakText/scripts/embed_python.py
python3 -m unittest discover -s SpeakText/python
python3 -m unittest discover -s .github/scripts    # the update feed script; needs `cryptography`
```

The app tests itself with `SpeakText.app/Contents/MacOS/SpeakText --self-test`, which CI runs on the built app.

## Engines

| Engine | Notes |
|---|---|
| macOS system voices | `AVSpeechSynthesizer`. No setup, streams instantly. |
| **Kokoro 82M** (default) | ONNX on the CPU. The fastest of the small models on Apple Silicon, and the only local one with exact word timings. |
| **Phonon 31M** (Gradium) | The successor to Kyutai's Pocket TTS, on the CPU. About 200 MB; 40+ English voices. |

Kokoro is the default because on M-series Macs it gives the best quality for the speed: in an [Apple M4 benchmark](https://5uck1ess.github.io/tts-bench/mac-default/speed.html) it ran at 10.0× real time. Phonon scores as natural in SpeakText's own tests (UTMOS 4.5 for its best voices, against 4.48 for Kokoro's Heart).

### How a model is installed

The app bundles [`uv`](https://github.com/astral-sh/uv) in `Contents/Resources`, so nothing needs to be installed on the Mac first. Selecting a local model, or clicking **Install** in Settings:

1. creates a Python environment for it under `~/Library/Application Support/SpeakText/venvs/`,
2. installs the model's packages into it with `uv`,
3. runs the model once on a short test sentence, with its recommended voice and the selected one, and discards the audio. This downloads everything a first real use would (weights from Hugging Face, voice files). It runs again only when an update changes the model's packages.

At launch the app deletes what engines it no longer offers left behind: their environments, model files, and their folders in the shared Hugging Face cache (`~/.cache/huggingface/hub`; only those folders). The models of the current engines are kept.

### Streaming, caching and playback

- **Models stay loaded.** Each engine runs in a long-lived worker (`speaktext_tts.py --serve`). One model is in memory at a time, and an idle worker exits after 10 minutes.
- **Playback starts after the first sentence.** Text is split into sentences that are generated and played in turn.
- **Repeats are instant.** Each sentence's audio is cached in `~/Library/Caches/SpeakText/audio/` (up to 1 GB, least recently used first), keyed by engine, voice, settings and text.
- **Pause and Stop** work at any point; Stop cancels generation.

### Word highlighting

- **macOS voices:** exact; macOS reports each word as it is spoken.
- **Kokoro:** exact; the model reports phoneme durations, which are mapped back to words (numbers such as "2026" become several spoken words).
- **Phonon:** estimated from the text and the audio. Words are weighted by syllables, and sentence and comma breaks are anchored to pauses in the audio. Against exact timings the estimate was off by about 0.16 s on average.

### Global hotkey

Control-Option-S by default (KeyboardShortcuts, configurable in Settings). It reads the selection of the frontmost app through the Accessibility API (`AXUIElement`), which needs the Accessibility permission.

## Automatic updates

The app updates itself with [Sparkle](https://sparkle-project.org). Its feed is `appcast.xml` on `main`, read from `raw.githubusercontent.com` (`SUFeedURL` in `SpeakText/Info.plist`); each entry points at a release's `SpeakText.zip` and carries its Ed25519 signature. The app checks at launch and every hour, downloads in the background without asking, then asks **Restart Now** or **Later** (never while speaking; with Later it installs on quit). A build has the updater only when it is given the public key (`SPARKLE_PUBLIC_KEY`).

Versions up to 1.4.0 read a feed that no longer exists and have to be replaced by hand once.

## CI

`.github/workflows/ci.yml`. macOS runners are scarce, so only what needs a Mac runs on one.

- **Every push and pull request, on Linux:** the Python and feed-script tests, the embedded-script check, and changelog, script and workflow syntax checks.
- **Only when something that goes into the app changed:** the macOS build (`build.yml`). It checks that every program is arm64 only, runs the app's self-test, and has a copy of the app update itself from a local feed.
- CI keeps no artifacts or caches at GitHub. With a `BUILDBUDDY_API_KEY` secret, Bazel caches at BuildBuddy instead.

## Releasing

1. Add a `## X.Y.Z` section to `CHANGELOG.md`.
2. Run Actions → **Release** → **Run workflow** with `X.Y.Z`, or push the tag `vX.Y.Z`.

The workflow builds and tests the app, signs it with the Developer ID certificate, has Apple notarize it, publishes `SpeakText.zip` and `SHA256SUMS` as a GitHub release, and commits the version to `appcast.xml` on `main`. It stops at the start if the notes or any of the settings below are missing. **Release dry run** does everything but publish.

One-time setup, in the repository's Actions secrets:

| Secret | What |
|---|---|
| `DEVELOPER_ID_P12` | The "Developer ID Application" certificate with its private key, exported from Keychain Access as a `.p12`, in base64: `base64 -i cert.p12 \| gh secret set DEVELOPER_ID_P12` |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen for that export. |
| `NOTARY_KEY` | An App Store Connect API key (Users and Access → Integrations, Developer role): `gh secret set NOTARY_KEY < AuthKey_XXXX.p8` |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | That key's ID and the issuer ID shown on the same page. |
| `SPARKLE_PRIVATE_KEY` | Signs updates. `uv run --with cryptography tools/generate_keys.py` creates it and sets it, together with the `SPARKLE_PUBLIC_KEY` variable. Losing it means installed copies can no longer update. |
