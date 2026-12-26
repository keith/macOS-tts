# SpeakText

Text to speech for macOS that runs on your Mac. Paste text and press Return, or select text in any app and press Control-Option-S.

![SpeakText](docs/screenshot.png)

- Two small AI voice models: Kokoro (the default) and Phonon.
- Highlights each word as it is spoken.
- Pause and resume, or click a word to start from it.
- Speech is generated on your Mac. A model is downloaded the first time you use it.

## Install

You need a Mac with Apple Silicon and macOS 14 or later.

1. Download `SpeakText.zip` from the [latest release](https://github.com/keith/macOS-tts/releases/latest).
2. Unzip it and drag SpeakText to Applications.
3. The app isn't signed with an Apple developer certificate, so before the first launch run this in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/SpeakText.app
   ```

4. Open it.

SpeakText updates itself. [CHANGELOG.md](CHANGELOG.md) lists what changed in each version.

## Build

You need Xcode and [Bazelisk](https://github.com/bazelbuild/bazelisk).

```bash
bazel run //SpeakText:SpeakText
```

[AGENTS.md](AGENTS.md) describes how the code, CI and releases work, and [docs/BAZEL.md](docs/BAZEL.md) the build.

## License

MIT. See [LICENSE](LICENSE).
