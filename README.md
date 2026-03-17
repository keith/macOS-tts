# SpeakText

A minimal macOS app that converts pasted text to speech using on-device AI models on Apple Silicon.

## Usage

1. Open the app — you get a simple text editor
2. Paste or type your text
3. Press **Enter** to speak (Shift+Enter for a newline)
4. Use the gear icon (⌘,) to open Settings and choose your engine, voice, and quality

## TTS Engines

### Built-in: macOS System Voices
No setup required. Uses Apple's `AVSpeechSynthesizer` with neural voices that run on the Neural Engine. Streams instantly.

### Local AI Models
Run open-source TTS models locally on your Mac via Python. Each offers different quality/speed tradeoffs:

| Model | Quality | Speed | Notes |
|-------|---------|-------|-------|
| **Kokoro 82M** | Excellent | Fast | Best quality/speed ratio. Recommended starting point. |
| **Piper** | Good | Fastest | Ultra-low latency. Great for real-time use. |
| **Bark** (Suno) | Best | Slow | Most expressive — supports emotions, laughter, music. |
| **F5-TTS** (MLX) | Excellent | Medium | Optimized for Apple Silicon via MLX framework. |
| **OuteTTS** | Good | Medium | LLM-based TTS using GGUF models. |
| **CosyVoice** (Qwen) | Excellent | Medium | Alibaba/Qwen team. Multilingual, natural speech. |
| **MeloTTS** | Good | Fast | Efficient multilingual TTS. |

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon Mac recommended
- Python 3 (for local AI models)

## Building

```bash
cd SpeakText
swift build
swift run
```

Or open `SpeakText/Package.swift` in Xcode and hit Run.

## Installing Local Models

Run the interactive setup script:

```bash
cd SpeakText
bash Scripts/setup.sh
```

Or install individual models directly:

```bash
# Recommended: Kokoro (best quality/speed)
pip install kokoro-onnx soundfile numpy

# Fastest: Piper
pip install piper-tts

# Most expressive: Bark
pip install suno-bark scipy numpy

# Apple Silicon optimized: F5-TTS
pip install f5-tts-mlx

# LLM-based: OuteTTS
pip install outetts

# Qwen/Alibaba: CosyVoice
pip install cosyvoice torch torchaudio

# Efficient: MeloTTS
pip install melotts
```

Check which models are installed:

```bash
python3 Scripts/tts_generate.py --check
```

## Architecture

- **SwiftUI** app with Swift Package Manager
- **AVSpeechSynthesizer** for built-in streaming TTS
- **Python subprocess** for local AI model inference
- **@Observable** pattern (Swift 5.9 Observation framework)
- Quality slider controls speech rate, pitch, voice tier, and model speed
- Settings persisted via UserDefaults
