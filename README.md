# SpeakText

A macOS app that converts text to speech using on-device AI models on Apple Silicon. Paste text and press Enter, or use a global hotkey to speak selected text from any app.

## Usage

1. Open the app — you get a simple text editor
2. Paste or type your text
3. Press **Enter** to speak (Shift+Enter for a newline)
4. Or press **Ctrl+Opt+S** from any app to speak selected text (configurable)
5. Use the gear icon (⌘,) to choose your engine, voice, quality, and hotkey

## Building the .app Bundle

```bash
cd SpeakText
./bundle.sh
```

This will:
1. Build the Swift binary (`swift build -c release`)
2. Download and vendor the `uv` Python package manager (~15MB, single binary)
3. Create `build/SpeakText.app` with proper bundle structure
4. Ad-hoc code sign the bundle

To install:
```bash
cp -r SpeakText/build/SpeakText.app /Applications/
```

### Development (without .app bundle)

```bash
cd SpeakText
swift build && swift run
```

## How Model Installation Works

SpeakText bundles [`uv`](https://github.com/astral-sh/uv) inside the .app. When you select a local AI model:

1. A Python virtual environment is automatically created at `~/Library/Application Support/SpeakText/venv/`
2. The model's pip packages are installed into the venv via the bundled `uv`
3. All inference runs inside this isolated venv — no system Python changes

You can also click **"Install"** in Settings to pre-install a model before using it.

## TTS Engines

### Built-in: macOS System Voices
No setup required. Uses Apple's `AVSpeechSynthesizer` with neural voices on the Neural Engine. Streams instantly.

### Local AI Models (auto-installed)

| Model | Quality | Speed | Notes |
|-------|---------|-------|-------|
| **Kokoro 82M** | Excellent | Fast | Best quality/speed ratio. Recommended. |
| **Piper** | Good | Fastest | Ultra-low latency. |
| **Bark** (Suno) | Best | Slow | Most expressive — emotions, laughter, music. |
| **F5-TTS** (MLX) | Excellent | Medium | Optimized for Apple Silicon via MLX. |
| **OuteTTS** | Good | Medium | LLM-based TTS using GGUF models. |
| **CosyVoice** (Qwen) | Excellent | Medium | Alibaba/Qwen team. Multilingual. |
| **MeloTTS** | Good | Fast | Efficient multilingual TTS. |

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
      Scripts/
        tts_generate.py   # Python TTS inference script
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
