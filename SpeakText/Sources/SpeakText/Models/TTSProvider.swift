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
        // pocket-tts 4.0.1 allows any tokenizers>=0.21, but tokenizers 1.0 removed
        // Tokenizer.get_vocab_size, which it calls. Keep it below 1.0.
        case .pockettts: return ["pocket-tts==4.0.1", "tokenizers<1", "numpy", "scipy"]
        case .supertonic: return ["supertonic==1.3.1", "numpy", "scipy"]
        case .qwen3tts: return ["mlx-audio==0.6.8", "numpy", "scipy"]
        // kittenml 0.9.8 only requires transformers>=4.55, but with transformers 5.x
        // it returns truncated or silent audio. Keep it on 4.x.
        case .kittentts: return ["kittenml[mlx]==0.9.8", "transformers<5"]
        }
    }

    /// The voice used until the user picks another: the best-sounding one.
    ///
    /// Chosen by measurement: every English voice read the same test sentences
    /// and was scored for naturalness with UTMOS (the predictor behind the
    /// Hugging Face TTS leaderboard), plus Kokoro's own published voice grades.
    /// Kokoro's af_heart is its only grade-A voice and scored highest (4.48;
    /// the previous default af_bella scored 3.93). For Pocket TTS and
    /// Supertonic and KittenTTS the defaults tie with the top scorers (within 0.02).
    var recommendedVoice: String {
        switch self {
        case .system: return ""
        case .kokoro: return "af_heart"
        case .pockettts: return "alba"
        case .supertonic: return "F1"
        case .qwen3tts: return "Ryan"
        case .kittentts: return "Bella"
        }
    }

    /// Voice options for this engine, best first (see `recommendedVoice`).
    /// Voices that scored clearly worse are left out.
    var availableVoices: [(id: String, label: String)] {
        switch self {
        case .system: return [] // handled separately via AVSpeechSynthesisVoice
        case .kokoro: return [
            ("af_heart", "Heart (US, female)"),
            ("af_bella", "Bella (US, female)"),
            ("af_kore", "Kore (US, female)"),
            ("af_sarah", "Sarah (US, female)"),
            ("af_nova", "Nova (US, female)"),
            ("af_aoede", "Aoede (US, female)"),
            ("am_fenrir", "Fenrir (US, male)"),
            ("am_puck", "Puck (US, male)"),
            ("am_michael", "Michael (US, male)"),
            ("bf_emma", "Emma (UK, female)"),
            ("bf_isabella", "Isabella (UK, female)"),
            ("bm_george", "George (UK, male)"),
            ("bm_fable", "Fable (UK, male)"),
            ("af_nicole", "Nicole (US, female, soft/whispery)"),
        ]
        case .pockettts: return [
            "alba", "jane", "mary", "eponine", "cosette", "caro_davy",
            "bill_boerst", "anna", "michael", "vera", "eve", "fantine",
            "charles", "peter_yearsley", "george", "jean", "paul", "azelma",
        ].map { id in
            (id: id, label: id.split(separator: "_").map { $0.capitalized }.joined(separator: " "))
        }
        case .supertonic: return [
            ("F1", "F1 (female)"), ("F3", "F3 (female)"), ("M4", "M4 (male)"),
            ("M1", "M1 (male)"), ("F4", "F4 (female)"), ("M3", "M3 (male)"),
            ("F5", "F5 (female)"), ("M5", "M5 (male)"), ("F2", "F2 (female)"),
            ("M2", "M2 (male)"),
        ]
        case .qwen3tts: return [
            ("Ryan", "Ryan (male, native English)"),
            ("Aiden", "Aiden (male, native English)"),
            ("Vivian", "Vivian (female, native Chinese)"),
            ("Serena", "Serena (female, native Chinese)"),
        ]
        // All 38 English voices were scored; these 30 scored 4.43 or higher
        // (Bella 4.56, top Dante 4.57). Character notes are KittenTTS's own.
        case .kittentts: return [
            ("Bella", "Bella (female)"),
            ("Dante", "Dante (male, playful, smooth)"),
            ("Luna", "Luna (female)"),
            ("Frank", "Frank (male, gravelly veteran)"),
            ("Elliot", "Elliot (male, young, somber)"),
            ("Hugo", "Hugo (male)"),
            ("Serena", "Serena (female, gentle)"),
            ("Rosie", "Rosie (female)"),
            ("Raven", "Raven (female, young, intense)"),
            ("Bruno", "Bruno (male)"),
            ("Martha", "Martha (female, radio journalist)"),
            ("Otis", "Otis (male, deep, rumbling)"),
            ("Jasper", "Jasper (male)"),
            ("Marcus", "Marcus (male, smooth radio DJ)"),
            ("Reginald", "Reginald (male, elderly diplomat)"),
            ("Claire", "Claire (female, playful professional)"),
            ("Iris", "Iris (female, hushed)"),
            ("Vincent", "Vincent (male, hushed)"),
            ("Eleanor", "Eleanor (female, somber historian)"),
            ("Julian", "Julian (male, soft, dreamy)"),
            ("Victor", "Victor (male, older, intense)"),
            ("Victoria", "Victoria (female, regal narrator)"),
            ("Diana", "Diana (female, stern officer)"),
            ("Grace", "Grace (female, soothing)"),
            ("Maeve", "Maeve (female, warm storyteller)"),
            ("Walter", "Walter (male, warm grandfather)"),
            ("Miles", "Miles (male, gentle librarian)"),
            ("Herbert", "Herbert (male, elderly professor)"),
            ("Leo", "Leo (male)"),
            ("Sable", "Sable (female, hushed conspirator)"),
        ]
        }
    }
}
