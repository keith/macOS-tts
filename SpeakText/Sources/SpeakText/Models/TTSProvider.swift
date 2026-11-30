import Foundation

/// The TTS engine backend to use.
///
/// Only the best local models are offered: the fastest and highest-quality ones
/// on Apple Silicon, each of which keeps its model loaded in a persistent worker
/// and streams sentence by sentence. Case order is the order shown in Settings.
/// Raw values are persisted in UserDefaults, so never change an existing one;
/// a stored value for a removed engine falls back to `recommendedDefault`.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case pockettts = "Pocket TTS"
    case supertonic = "Supertonic"
    case qwen3tts = "Qwen3-TTS"
    case kittentts = "KittenTTS"

    /// Default engine for new installs. On Apple Silicon, Kokoro is the best
    /// quality-per-second option: in an Apple M4 benchmark it ran ~10x real time
    /// on the CPU (vs ~4.8x for Supertonic 3 and ~7.8x for Pocket TTS) while
    /// scoring the highest predicted naturalness (UTMOS ~4.45) of the small models.
    static let recommendedDefault: TTSEngineKind = .kokoro

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "macOS System (AVSpeech)"
        case .kokoro: return "Kokoro 82M — Recommended"
        case .pockettts: return "Pocket TTS 100M (Kyutai)"
        case .supertonic: return "Supertonic 3 (Supertone)"
        case .qwen3tts: return "Qwen3-TTS (MLX)"
        case .kittentts: return "KittenTTS 2 (MLX)"
        }
    }

    var modelDescription: String {
        switch self {
        case .system:
            return "Built-in macOS neural voices. No setup required. Streams instantly."
        case .kokoro:
            return "82M parameter model. The best quality for its speed on Apple Silicon (ONNX on the CPU), with exact word highlighting."
        case .pockettts:
            return "100M parameter TTS by Kyutai. The fastest to start speaking, faster than real time on the CPU, with 20+ built-in voices."
        case .supertonic:
            return "Supertone's Supertonic 3, a small on-device model run with ONNX on the CPU. Natural-sounding, 31 languages, 10 voices. The quality slider sets the synthesis steps (5–12)."
        case .qwen3tts:
            return "Alibaba's multilingual Qwen3-TTS, run on the Apple Silicon GPU via MLX. The quality slider picks the model: 0.6B below \"Quality\", 1.7B at \"Quality\". Apple Silicon only."
        case .kittentts:
            return "KittenTTS 2 by KittenML: 1.7B ternary model, run on the Apple Silicon GPU via MLX. 115 voices and expression tags like [joyful] and <laugh>. First run downloads about 1 GB."
        }
    }

    /// The Python model identifier passed to the inference script.
    /// Must match the keys in the GENERATORS dict in the embedded Python script.
    var pythonModelID: String {
        switch self {
        case .system: return "system"
        case .kokoro: return "kokoro"
        case .pockettts: return "pockettts"
        case .supertonic: return "supertonic"
        case .qwen3tts: return "qwen3tts"
        case .kittentts: return "kittentts"
        }
    }

    var isLocalModel: Bool {
        self != .system
    }

    /// Name of the engine's Python venv (one per engine, to avoid dependency
    /// conflicts). Qwen3-TTS keeps the "mlx-audio" venv name it already uses.
    var venvID: String {
        switch self {
        case .qwen3tts: return "mlx-audio"
        default: return pythonModelID
        }
    }

    /// Every venv the current engines use; anything else under venvs/ belongs to
    /// a removed engine and is deleted to free disk space.
    static var activeVenvIDs: Set<String> {
        Set(allCases.filter(\.isLocalModel).map(\.venvID))
    }

    /// Pip packages needed for this model.
    /// Versions are pinned so that existing venvs are upgraded when the app updates.
    var pipPackages: [String] {
        switch self {
        case .system: return []
        case .kokoro: return ["kokoro-onnx==0.6.1", "soundfile", "numpy"]
        case .pockettts: return ["pocket-tts==4.0.1", "numpy", "scipy"]
        case .supertonic: return ["supertonic==1.3.1", "numpy", "scipy"]
        case .qwen3tts: return ["mlx-audio==0.6.8", "numpy", "scipy"]
        // kittenml 0.9.8 only requires transformers>=4.55, but with transformers 5.x
        // it returns truncated or silent audio. Keep it on 4.x.
        case .kittentts: return ["kittenml[mlx]==0.9.8", "transformers<5"]
        }
    }

    /// Known voice options for this engine.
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
        case .pockettts: return [
            "alba", "anna", "azelma", "charles", "cosette", "eponine", "eve",
            "fantine", "george", "jane", "javert", "jean", "marius", "mary",
            "michael", "paul", "vera", "bill_boerst", "caro_davy",
            "peter_yearsley", "stuart_bell",
        ].map { id in
            (id: id, label: id.split(separator: "_").map { $0.capitalized }.joined(separator: " "))
        }
        case .supertonic: return [
            ("F1", "F1 (Female)"), ("F2", "F2 (Female)"), ("F3", "F3 (Female)"),
            ("F4", "F4 (Female)"), ("F5", "F5 (Female)"),
            ("M1", "M1 (Male)"), ("M2", "M2 (Male)"), ("M3", "M3 (Male)"),
            ("M4", "M4 (Male)"), ("M5", "M5 (Male)"),
        ]
        case .qwen3tts: return [
            ("Ryan", "Ryan (Male)"),
            ("Aiden", "Aiden (Male)"),
            ("Vivian", "Vivian (Female)"),
            ("Serena", "Serena (Female)"),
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
        }
    }
}
