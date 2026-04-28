import Foundation

/// The TTS engine backend to use.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case dia = "Dia"
    case bark = "Bark"
    case f5tts = "F5-TTS"
    case outetts = "OuteTTS"
    case melo = "MeloTTS"
    case chatterbox = "Chatterbox"
    case kittentts = "KittenTTS"
    case vibevoice = "VibeVoice"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "macOS System (AVSpeech)"
        case .kokoro: return "Kokoro 82M"
        case .dia: return "Dia 1.6B (Nari Labs)"
        case .bark: return "Bark (Suno)"
        case .f5tts: return "F5-TTS (MLX)"
        case .outetts: return "OuteTTS"
        case .melo: return "MeloTTS"
        case .chatterbox: return "Chatterbox (Resemble AI)"
        case .kittentts: return "KittenTTS 80M"
        case .vibevoice: return "VibeVoice 1.5B (Microsoft)"
        }
    }

    var modelDescription: String {
        switch self {
        case .system:
            return "Built-in macOS neural voices. No setup required. Streams instantly."
        case .kokoro:
            return "82M parameter model. Excellent quality-to-speed ratio. Fast on Apple Silicon via ONNX."
        case .dia:
            return "1.6B parameter dialogue TTS by Nari Labs. Ultra-realistic two-speaker dialogue with emotion and nonverbal sounds. Requires GPU."
        case .bark:
            return "Expressive generative audio model by Suno. Supports emotions, music, sound effects. Slower but most expressive."
        case .f5tts:
            return "High-quality TTS optimized for Apple Silicon via MLX. Natural prosody."
        case .outetts:
            return "LLM-based TTS using GGUF models. Good quality with llama.cpp backend."
        case .melo:
            return "Efficient multilingual TTS. Good balance of speed and quality."
        case .chatterbox:
            return "0.5B parameter zero-shot voice cloning TTS by Resemble AI. Expressive with emotion control. Supports voice cloning from reference audio."
        case .kittentts:
            return "80M parameter lightweight TTS by KittenML. Fast CPU inference via ONNX. Multiple built-in voices."
        case .vibevoice:
            return "1.5B parameter long-form TTS by Microsoft. Expressive multi-speaker synthesis with voice cloning. Requires significant memory."
        }
    }

    /// The Python model identifier passed to the inference script.
    /// Must match the keys in the GENERATORS dict in the embedded Python script.
    var pythonModelID: String {
        switch self {
        case .system: return "system"
        case .kokoro: return "kokoro"
        case .dia: return "dia"
        case .bark: return "bark"
        case .f5tts: return "f5tts"
        case .outetts: return "outetts"
        case .melo: return "melo"
        case .chatterbox: return "chatterbox"
        case .kittentts: return "kittentts"
        case .vibevoice: return "vibevoice"
        }
    }

    var isLocalModel: Bool {
        self != .system
    }

    /// Pip packages needed for this model.
    var pipPackages: [String] {
        switch self {
        case .system: return []
        case .kokoro: return ["kokoro-onnx", "soundfile", "numpy"]
        case .dia: return ["torch", "torchaudio", "nari-tts @ git+https://github.com/nari-labs/dia.git@2811af1c", "soundfile", "numpy"]
        case .bark: return ["suno-bark", "scipy", "numpy"]
        case .f5tts: return ["f5-tts-mlx"]
        case .outetts: return ["outetts"]
        case .melo: return ["melotts"]
        case .chatterbox: return ["setuptools", "resemble-perth", "chatterbox-tts"]
        case .kittentts: return ["kittentts @ https://github.com/KittenML/KittenTTS/releases/download/0.8.1/kittentts-0.8.1-py3-none-any.whl"]
        case .vibevoice: return ["torch", "torchaudio", "transformers", "soundfile", "vibevoice @ git+https://github.com/vibevoice-community/VibeVoice.git"]
        }
    }

    /// Known voice options for this engine. Empty means free-form text input.
    var availableVoices: [(id: String, label: String)] {
        switch self {
        case .system: return [] // handled separately via AVSpeechSynthesisVoice
        case .kokoro: return [
            ("af_bella", "Bella (Female)"),
            ("af_sarah", "Sarah (Female)"),
            ("af_nicole", "Nicole (Female)"),
            ("af_sky", "Sky (Female)"),
            ("am_adam", "Adam (Male)"),
            ("am_michael", "Michael (Male)"),
            ("bf_emma", "Emma (British Female)"),
            ("bf_isabella", "Isabella (British Female)"),
            ("bm_george", "George (British Male)"),
            ("bm_lewis", "Lewis (British Male)"),
        ]
        case .dia: return [
            ("dialogue", "Dialogue ([S1]/[S2] tags)"),
            ("single", "Single Speaker ([S1] only)"),
        ]
        case .bark: return [
            ("v2/en_speaker_0", "Speaker 0"),
            ("v2/en_speaker_1", "Speaker 1"),
            ("v2/en_speaker_2", "Speaker 2"),
            ("v2/en_speaker_3", "Speaker 3"),
            ("v2/en_speaker_4", "Speaker 4"),
            ("v2/en_speaker_5", "Speaker 5"),
            ("v2/en_speaker_6", "Speaker 6"),
            ("v2/en_speaker_7", "Speaker 7"),
            ("v2/en_speaker_8", "Speaker 8"),
            ("v2/en_speaker_9", "Speaker 9"),
        ]
        case .outetts: return [
            ("en_male_1", "Male 1"),
            ("en_female_1", "Female 1"),
        ]
        case .kittentts: return [
            ("expr-voice-2-f", "Voice 2 (Female)"),
            ("expr-voice-2-m", "Voice 2 (Male)"),
            ("expr-voice-3-f", "Voice 3 (Female)"),
            ("expr-voice-3-m", "Voice 3 (Male)"),
            ("expr-voice-4-f", "Voice 4 (Female)"),
            ("expr-voice-4-m", "Voice 4 (Male)"),
            ("expr-voice-5-f", "Voice 5 (Female)"),
            ("expr-voice-5-m", "Voice 5 (Male)"),
        ]
        case .vibevoice: return [
            ("Alice", "Alice (Female)"),
            ("Carter", "Carter (Male)"),
            ("Frank", "Frank (Male)"),
            ("Maya", "Maya (Female)"),
        ]
        case .f5tts, .melo, .chatterbox: return []
        }
    }

    /// Recommended quality range (0-1) where this model shines.
    var recommendedQuality: ClosedRange<Double> {
        switch self {
        case .system: return 0.0...1.0
        case .kokoro: return 0.4...0.8
        case .dia: return 0.7...1.0
        case .bark: return 0.7...1.0
        case .f5tts: return 0.6...1.0
        case .outetts: return 0.5...0.9
        case .melo: return 0.3...0.6
        case .chatterbox: return 0.5...1.0
        case .kittentts: return 0.3...0.7
        case .vibevoice: return 0.7...1.0
        }
    }
}
