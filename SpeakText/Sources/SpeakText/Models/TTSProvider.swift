import Foundation

/// The TTS engine backend to use.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case piper = "Piper"
    case bark = "Bark"
    case f5tts = "F5-TTS"
    case outetts = "OuteTTS"
    case cosyvoice = "CosyVoice"
    case melo = "MeloTTS"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "macOS System (AVSpeech)"
        case .kokoro: return "Kokoro 82M"
        case .piper: return "Piper"
        case .bark: return "Bark (Suno)"
        case .f5tts: return "F5-TTS (MLX)"
        case .outetts: return "OuteTTS"
        case .cosyvoice: return "CosyVoice (Qwen/Alibaba)"
        case .melo: return "MeloTTS"
        }
    }

    var modelDescription: String {
        switch self {
        case .system:
            return "Built-in macOS neural voices. No setup required. Streams instantly."
        case .kokoro:
            return "82M parameter model. Excellent quality-to-speed ratio. Fast on Apple Silicon via ONNX. pip install kokoro-onnx soundfile"
        case .piper:
            return "Ultra-fast lightweight TTS. Lowest latency of any local model. pip install piper-tts"
        case .bark:
            return "Expressive generative audio model by Suno. Supports emotions, music, sound effects. Slower but most expressive. pip install suno-bark"
        case .f5tts:
            return "High-quality TTS optimized for Apple Silicon via MLX. Natural prosody. pip install f5-tts-mlx"
        case .outetts:
            return "LLM-based TTS using GGUF models. Good quality with llama.cpp backend. pip install outetts"
        case .cosyvoice:
            return "Alibaba/Qwen team's TTS model. Multilingual, natural speech. pip install cosyvoice"
        case .melo:
            return "Efficient multilingual TTS. Good balance of speed and quality. pip install melotts"
        }
    }

    /// The Python model identifier passed to the inference script.
    var pythonModelID: String {
        rawValue.lowercased()
    }

    var isLocalModel: Bool {
        self != .system
    }

    /// Pip packages needed for this model.
    var pipPackages: [String] {
        switch self {
        case .system: return []
        case .kokoro: return ["kokoro-onnx", "soundfile", "numpy"]
        case .piper: return ["piper-tts"]
        case .bark: return ["suno-bark", "scipy", "numpy"]
        case .f5tts: return ["f5-tts-mlx"]
        case .outetts: return ["outetts"]
        case .cosyvoice: return ["cosyvoice", "torch", "torchaudio"]
        case .melo: return ["melotts"]
        }
    }

    /// Recommended quality range (0-1) where this model shines.
    var recommendedQuality: ClosedRange<Double> {
        switch self {
        case .system: return 0.0...1.0
        case .kokoro: return 0.4...0.8
        case .piper: return 0.0...0.3
        case .bark: return 0.7...1.0
        case .f5tts: return 0.6...1.0
        case .outetts: return 0.5...0.9
        case .cosyvoice: return 0.6...1.0
        case .melo: return 0.3...0.6
        }
    }
}
