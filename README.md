# SpeakText

A macOS app that converts text to speech using on-device AI models on Apple Silicon. Paste text and press Enter, or use a global hotkey to speak selected text from any app.

## Download

Get **SpeakText.dmg** from the [latest release](https://github.com/keith/macOS-tts/releases/latest) and follow the [install steps](docs/INSTALL.md). The download also includes them in "Read Me.txt". SpeakText isn't notarized by Apple yet, so the first time you open it, macOS blocks it, sometimes saying the app is "damaged". It isn't; step 4 of the install guide shows how to allow it. What changed in each version is in the [changelog](CHANGELOG.md).

## Usage

1. Open the app — you get a simple text editor
2. Paste or type your text
3. Press **Enter** to speak (Shift+Enter for a newline). The word being spoken is highlighted as it plays.
4. Or press **Ctrl+Opt+S** from any app to speak selected text (configurable)
5. Use the gear icon (⌘,) to choose your engine, voice, quality, and hotkey

### Word highlighting

How the highlight is timed depends on the engine:

- **macOS system voices:** exact; macOS reports each word as it is spoken.
- **Kokoro:** exact; the model reports phoneme durations, which are mapped back to words (numbers such as "2026" or "$42.50" become several spoken words).
- **Other local models:** estimated from the text and the generated audio. Words are weighted by syllables, and sentence and comma breaks are anchored to real pauses in the audio so long passages don't drift. In tests against exact timings, the estimate was off by about 0.16 s on average.

## Building

The app is built with [Bazel](https://bazel.build). You need Xcode (the full app, not only the Command Line Tools) and [Bazelisk](https://github.com/bazelbuild/bazelisk) (`brew install bazelisk`), which downloads the Bazel version named in `.bazelversion`.

```bash
bazel run //SpeakText:SpeakText      # build and open the app
bazel build //SpeakText:SpeakText    # build bazel-bin/SpeakText/SpeakText.zip
bazel build //SpeakText:downloads    # build the release downloads: bazel-bin/SpeakText/dist/SpeakText.dmg and .zip
```

The zip holds `SpeakText.app`: an Apple Silicon build, ad-hoc signed, with Sparkle, the keyboard shortcut strings and the `uv` Python package manager inside. To install it:

```bash
unzip -o bazel-bin/SpeakText/SpeakText.zip -d /Applications
```

This branch also builds all of it on Linux, where the same commands work with nothing to set up first: Bazel downloads the compilers and Apple's macOS SDK. A Mac uses that same compiler and SDK here, so that both build the same app (not yet checked on a Mac). `tools/package_linux.sh` adds checks. See [docs/BAZEL.md](docs/BAZEL.md#building-on-linux).

A plain build is version 1.0.0 with automatic updates off. Releases set the version, build number and update key with flags; see [docs/BAZEL.md](docs/BAZEL.md), which also covers how the dependencies are set up.

The Python backend lives in `SpeakText/python/speaktext_tts.py` and is embedded into the app. After editing it, regenerate the embedded copy and run its tests (CI checks both):

```bash
python3 SpeakText/scripts/embed_python.py
python3 -m unittest discover -s SpeakText/python
```

## How Model Installation Works

SpeakText bundles [`uv`](https://github.com/astral-sh/uv) inside the .app. When you select a local AI model:

1. A Python virtual environment per model is automatically created under `~/Library/Application Support/SpeakText/venvs/`.
2. The model's pip packages are installed into the venv via the bundled `uv`.
3. The model is run once on a short test sentence, with its recommended voice and the one you picked, and the audio is thrown away. This fetches everything a first real use would (model weights, voice files), so when the install finishes, your first sentence starts as fast as any other. It runs again only when an update changes the model's packages.
4. All inference runs inside this isolated venv — no system Python changes.

You can also click **"Install"** in Settings to pre-install a model before using it.

**Cleanup:** at launch, SpeakText deletes what engines it no longer offers left behind: their venvs, their model files, and their downloads in the shared Hugging Face cache (`~/.cache/huggingface/hub`; only those models' folders, never the rest). Generated speech is cached up to 1 GB, oldest first. The models of the current engines are kept, whether or not you use them.

## TTS Engines

### Built-in: macOS System Voices
No setup required. Uses Apple's `AVSpeechSynthesizer` with neural voices on the Neural Engine. Streams instantly.

### Local AI Models (auto-installed)

SpeakText offers only the models that are the best on Apple Silicon for speed or quality:

| Model | Quality | Speed | Notes |
|-------|---------|-------|-------|
| **Kokoro 82M** — *default* | Excellent | Fastest | ONNX on the CPU. The best naturalness of the small models, the fastest of them on Apple Silicon, and exact word highlighting. |
| **Phonon 31M** (Gradium) | Excellent | Fast | The successor to Kyutai's Pocket TTS, on the CPU. About 200 MB in all; 40+ English voices. |

Model weights are downloaded from Hugging Face on first use, so the first run of each model is slow.

### Streaming, caching and model loading

- **Models stay loaded.** Each engine runs in a long-lived Python worker (`speaktext_tts.py --serve`), so only the first request pays the model's load time. Only one model is kept in memory at a time, and an idle worker exits after 10 minutes.
- **Playback starts after the first sentence.** Text is split into sentences that are generated and played one after another, so long text starts speaking about as fast as short text.
- **Repeats are instant.** Each sentence's audio is cached in `~/Library/Caches/SpeakText/audio/` (up to 1 GB, least recently used first), keyed by the engine, voice, settings and text.
- **Pause and Stop** work at any point. Resume continues from the same spot, and Stop cancels generation.

**Why Kokoro is the default:** on M-series Macs it gives the best quality for the speed, and it is the only local model with exact word timings for highlighting. In an [Apple M4 benchmark](https://5uck1ess.github.io/tts-bench/mac-default/speed.html), Kokoro on the CPU ran at 10.0× real time. Phonon 31M scores as natural in SpeakText's own tests (UTMOS 4.5 for its best voices, against 4.48 for Kokoro's Heart), so it is worth trying for a different voice; its highlighting is estimated from the audio.

## Automatic updates

SpeakText updates itself with [Sparkle](https://sparkle-project.org) from a private update server (`update-server/`). It checks at launch and every hour and downloads updates in the background without asking. Once an update is ready it asks **Restart Now** or **Later**, but never while it's speaking; with Later, the update installs when you quit. **SpeakText → Check for Updates…** checks right away. The server runs on `taco` at `http://taco.local:28411`, an address built into the app. Builds include the updater only when the repository's `SPARKLE_PUBLIC_KEY` variable is set; see [update-server/README.md](update-server/README.md) for the one-time setup.

## CI and Releases

- **CI** (`.github/workflows/ci.yml`) is built to spend as few macOS minutes as possible, since GitHub bills them at ten times Linux minutes.
  - **Every push and pull request:** the Python worker and update server tests, the embedded-script check, and changelog, script and workflow syntax checks, on Linux.
  - **Only when something that goes into the app changed** (Swift code, `Info.plist`, the Bazel files, `third_party/`): the macOS 15 Apple Silicon build. It checks that every executable is arm64 only, that the `.dmg` mounts, and that both downloads contain a validly signed app that launches and can update itself. CI keeps no downloads or caches at GitHub, to stay within the free Actions storage; get the app from a release. With a `BUILDBUDDY_API_KEY` repository secret, Bazel's build results are cached at [BuildBuddy](https://www.buildbuddy.io) instead (see [docs/BAZEL.md](docs/BAZEL.md#buildbuddy)); without one, every run builds from nothing. To build anyway, use Actions → **CI** → **Run workflow**.
- **Release** (`.github/workflows/release.yml`) publishes a GitHub release whose downloads are `SpeakText.dmg`, `SpeakText.zip` and `SHA256SUMS`. Trigger it either way:
  - **From GitHub:** Actions → **Release** → **Run workflow**. Pick the branch, enter a version such as `1.1.0`, and run. The `v1.1.0` tag is created on that branch's latest commit when the release is published. The run fails up front if the tag already exists.
  - **From git:** `git tag v1.1.0 && git push origin v1.1.0`

  Add a section for the version to [CHANGELOG.md](CHANGELOG.md) first: the release fails without one. Its notes, plus the [install steps](docs/INSTALL.md), appear on the release page and in a "Read Me.txt" inside the dmg and zip. Don't create releases by hand in GitHub's Releases page, because the workflow creates the release itself. The version is stamped into `Info.plist`. The release is created as a draft first, and its downloads are fetched back and checksum-verified before it is published. If verification fails, nothing goes public and the draft is left for inspection.
- **Release dry run** (`.github/workflows/release-dry-run.yml`) runs the whole release pipeline, but only when started by hand (Actions → **Release dry run** → **Run workflow**), since it costs a full macOS build. It drafts a release, verifies the downloads and deletes the draft, without creating a tag.

All three share `.github/workflows/build.yml` (and the release ones share `.github/scripts/publish-release.sh`), so what CI tests is what gets released. Builds are arm64 only and ad-hoc signed (not notarized).

## Global Hotkey

Default: **Ctrl+Opt+S** (configurable in Settings). Reads selected text from any app via the Accessibility API and speaks it. Requires Accessibility permission (prompted on first use).

## App Bundle Structure

```
SpeakText.app/
  Contents/
    Info.plist
    MacOS/
      SpeakText           # Swift binary
    Resources/
      uv                  # Vendored uv binary
```

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon recommended
- No Python needed on user's system — `uv` handles Python installation

## Architecture

- **SwiftUI** with Swift Package Manager
- **AVSpeechSynthesizer** for built-in streaming TTS
- **Python subprocess** via managed venv for local AI models
- **uv** vendored in bundle for zero-dependency Python env management
- **KeyboardShortcuts** (sindresorhus) for configurable global hotkey
- **AXUIElement** Accessibility API for reading selections from other apps
- **@Observable** pattern (Swift 5.9 Observation framework)
