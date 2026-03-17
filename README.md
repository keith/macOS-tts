# SpeakText

A minimal macOS app that converts pasted text to speech using on-device neural AI voices on Apple Silicon.

## Usage

1. Open the app — you get a simple text editor
2. Paste or type your text
3. Press **Enter** to speak (Shift+Enter for a newline)
4. Use the gear icon (⌘,) to open Settings and tune the speed/quality slider

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon Mac recommended for best neural voice quality

## Building

```bash
cd SpeakText
swift build
swift run
```

Or open `SpeakText/Package.swift` in Xcode and hit Run.

## Architecture

- **SwiftUI** app with Swift Package Manager
- **AVSpeechSynthesizer** for streaming TTS using macOS neural voices (on-device AI)
- **@Observable** pattern (Swift 5.9 Observation framework)
- Quality slider maps to voice tier selection, speech rate, and pitch
