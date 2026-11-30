import Foundation

/// The TTS engine backend to use.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case qwen3tts = "Qwen3-TTS"
    case pockettts = "Pocket TTS"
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
        case .qwen3tts: return "Qwen3-TTS (MLX)"
        case .pockettts: return "Pocket TTS 100M (Kyutai)"
        case .dia: return "Dia 1.6B (Nari Labs)"
        case .bark: return "Bark (Suno)"
        case .f5tts: return "F5-TTS (MLX)"
        case .outetts: return "OuteTTS 1.0"
        case .melo: return "MeloTTS"
        case .chatterbox: return "Chatterbox Turbo (Resemble AI)"
        case .kittentts: return "KittenTTS 2 (MLX)"
        case .vibevoice: return "VibeVoice Realtime 0.5B (Microsoft)"
        }
    }

    var modelDescription: String {
        switch self {
        case .system:
            return "Built-in macOS neural voices. No setup required. Streams instantly."
        case .kokoro:
            return "82M parameter model. Excellent quality-to-speed ratio. Fast on Apple Silicon via ONNX."
        case .qwen3tts:
            return "Alibaba's multilingual Qwen3-TTS, run on the Apple Silicon GPU via MLX. The quality slider picks the model: 0.6B below \"Quality\", 1.7B at \"Quality\". Apple Silicon only."
        case .pockettts:
            return "100M parameter TTS by Kyutai. Faster than real time on the CPU, with 20+ built-in voices. Small download, low memory."
        case .dia:
            return "1.6B parameter dialogue TTS by Nari Labs. Ultra-realistic two-speaker dialogue with emotion and nonverbal sounds. Requires GPU."
        case .bark:
            return "Expressive generative audio model by Suno. Supports emotions, music, sound effects. Slower but most expressive."
        case .f5tts:
            return "High-quality TTS optimized for Apple Silicon via MLX. Natural prosody."
        case .outetts:
            return "LLM-based OuteTTS 1.0 (1B) running on llama.cpp with Metal. Good quality, medium speed."
        case .melo:
            return "Efficient multilingual TTS. Good balance of speed and quality."
        case .chatterbox:
            return "Resemble AI's Chatterbox. Turbo (350M, default) is fast and supports tags like [laugh] and [cough]. Original (500M) uses the speed slider as an exaggeration control."
        case .kittentts:
            return "KittenTTS 2 by KittenML: 1.7B ternary model, run on the Apple Silicon GPU via MLX. 115 voices and expression tags like [joyful] and <laugh>. First run downloads about 1 GB."
        case .vibevoice:
            return "Microsoft's real-time VibeVoice model (0.5B). English, single speaker, robust on long text. Runs in real time on recent Apple Silicon."
        }
    }

    /// The Python model identifier passed to the inference script.
    /// Must match the keys in the GENERATORS dict in the embedded Python script.
    var pythonModelID: String {
        switch self {
        case .system: return "system"
        case .kokoro: return "kokoro"
        case .qwen3tts: return "qwen3tts"
        case .pockettts: return "pockettts"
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
    /// Versions are pinned so that existing venvs are upgraded when the app updates.
    var pipPackages: [String] {
        switch self {
        case .system: return []
        case .kokoro: return ["kokoro-onnx==0.6.1", "soundfile", "numpy"]
        case .qwen3tts: return ["mlx-audio==0.6.8", "numpy", "scipy"]
        case .pockettts: return ["pocket-tts==4.0.1", "numpy", "scipy"]
        case .dia: return ["torch", "torchaudio", "nari-tts @ git+https://github.com/nari-labs/dia.git@2811af1c", "soundfile", "numpy"]
        case .bark: return ["suno-bark", "scipy", "numpy"]
        case .f5tts: return ["f5-tts-mlx"]
        case .outetts: return ["outetts==0.4.4"]
        case .melo: return ["melotts"]
        case .chatterbox: return ["setuptools", "resemble-perth", "chatterbox-tts==0.1.7"]
        case .kittentts: return ["kittenml[mlx]==0.9.8"]
        case .vibevoice: return [
            "vibevoice[streamingtts] @ git+https://github.com/microsoft/VibeVoice.git@16fb2cb1217c9934a886e1948ffb06120caa2df5",
        ]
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
        case .qwen3tts: return [
            ("Ryan", "Ryan (Male)"),
            ("Aiden", "Aiden (Male)"),
            ("Vivian", "Vivian (Female)"),
            ("Serena", "Serena (Female)"),
        ]
        case .pockettts: return [
            "alba", "anna", "azelma", "charles", "cosette", "eponine", "eve",
            "fantine", "george", "jane", "javert", "jean", "marius", "mary",
            "michael", "paul", "vera", "bill_boerst", "caro_davy",
            "peter_yearsley", "stuart_bell",
        ].map { id in
            (id: id, label: id.split(separator: "_").map { $0.capitalized }.joined(separator: " "))
        }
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
            ("en-female-1-neutral", "Female 1 (Neutral)"),
        ]
        case .chatterbox: return [
            ("turbo", "Turbo 350M (fast, paralinguistic tags)"),
            ("original", "Original 500M (exaggeration control)"),
        ]
        case .kittentts: return [
            ("Bella", "Bella (Female)"),
            ("Jasper", "Jasper (Male)"),
            ("Luna", "Luna (Female)"),
            ("Bruno", "Bruno (Male)"),
            ("Rosie", "Rosie (Female)"),
            ("Hugo", "Hugo (Male)"),
            ("Kiki", "Kiki (Female)"),
            ("Leo", "Leo (Male)"),
            ("Maeve", "Maeve (Warm storyteller, Female)"),
            ("Victoria", "Victoria (Regal narrator, Female)"),
            ("Marcus", "Marcus (Smooth radio DJ, Male)"),
            ("Herbert", "Herbert (Elderly professor, Male)"),
            ("Grace", "Grace (Soothing, Female)"),
            ("Miles", "Miles (Gentle librarian, Male)"),
        ]
        case .vibevoice: return [
            ("Carter", "Carter (Male)"),
            ("Davis", "Davis (Male)"),
            ("Emma", "Emma (Female)"),
            ("Frank", "Frank (Male)"),
            ("Grace", "Grace (Female)"),
            ("Mike", "Mike (Male)"),
            ("Samuel", "Samuel (Indian English, Male)"),
        ]
        case .f5tts, .melo: return []
        }
    }

    /// Recommended quality range (0-1) where this model shines.
    var recommendedQuality: ClosedRange<Double> {
        switch self {
        case .system: return 0.0...1.0
        case .kokoro: return 0.4...0.8
        case .qwen3tts: return 0.6...1.0
        case .pockettts: return 0.2...0.7
        case .dia: return 0.7...1.0
        case .bark: return 0.7...1.0
        case .f5tts: return 0.6...1.0
        case .outetts: return 0.5...0.9
        case .melo: return 0.3...0.6
        case .chatterbox: return 0.5...1.0
        case .kittentts: return 0.5...0.9
        case .vibevoice: return 0.5...0.9
        }
    }
}
