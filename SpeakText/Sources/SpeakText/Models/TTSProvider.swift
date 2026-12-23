import Foundation

/// The TTS engine backend to use.
///
/// Only the best local models are offered: the fastest and highest-quality ones
/// on Apple Silicon, each of which keeps its model loaded in a persistent worker
/// and streams sentence by sentence. Case order is the order shown in Settings.
/// Raw values are persisted in UserDefaults, so never change an existing one;
/// a stored value for a removed engine maps to its successor (`migrated(from:)`)
/// or falls back to `recommendedDefault`.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case phonon = "Phonon"
    case libra = "Libra"
    case kittentts = "KittenTTS"

    /// The engine that replaced a removed one, for a stored raw value that no
    /// longer matches a case.
    static func migrated(from rawValue: String) -> TTSEngineKind? {
        switch rawValue {
        case "Pocket TTS": return .phonon  // Phonon is Pocket TTS's successor
        case "Qwen3-TTS": return .libra    // both multilingual, on the Mac GPU
        default: return nil                // e.g. Supertonic: the default
        }
    }

    /// Default engine for new installs. On Apple Silicon, Kokoro is the best
    /// quality-per-second option: in an Apple M4 benchmark it ran ~10x real time
    /// on the CPU, with exact word timings for highlighting. Phonon 31M and
    /// Libra-TTS score as natural (UTMOS 4.5) but have no exact timings.
    static let recommendedDefault: TTSEngineKind = .kokoro

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "macOS System (AVSpeech)"
        case .kokoro: return "Kokoro 82M — Recommended"
        case .phonon: return "Phonon 31M (Gradium)"
        case .libra: return "Libra-TTS 0.3B (MLX)"
        case .kittentts: return "KittenTTS 2 (MLX)"
        }
    }

    var modelDescription: String {
        switch self {
        case .system:
            return "Built-in macOS neural voices. No setup required. Streams instantly."
        case .kokoro:
            return "82M parameter model. The best quality for its speed on Apple Silicon (ONNX on the CPU), with exact word highlighting."
        case .phonon:
            return "Gradium's Phonon 31M, the successor to Kyutai's Pocket TTS. Small (about 200 MB in all), fast on the CPU, with 40+ English voices. English only."
        case .libra:
            return "Libra-TTS, a 0.3B multilingual model run on the Apple Silicon GPU via MLX. 16 languages, picked per sentence. First run downloads about 1 GB."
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
        case .phonon: return "phonon"
        case .libra: return "libra"
        case .kittentts: return "kittentts"
        }
    }

    var isLocalModel: Bool {
        self != .system
    }

    /// Name of the engine's Python venv (one per engine, to avoid dependency
    /// conflicts).
    var venvID: String { pythonModelID }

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
        // ptts needs only NumPy (the runtime is Rust); the model is pinned in the script.
        case .phonon: return ["ptts==0.10.0", "numpy"]
        // Libra is not on PyPI: pin the GitHub commit. It allows any tokenizers>=0.20,
        // but tokenizers 1.0 removed Tokenizer.encode, which it calls.
        case .libra: return [
            "libra-tts @ https://github.com/ekambrar100/Libra-TTS/archive/700cd13010f71a99f0ae8e84910351fcafff9fe7.zip",
            "tokenizers<1", "numpy",
        ]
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
    /// the previous default af_bella scored 3.93). Phonon's Delia and Libra's Sam
    /// are among their top scorers (4.51, 4.52) with no misread words; KittenTTS's
    /// Bella ties its top scorer (within 0.02).
    var recommendedVoice: String {
        switch self {
        case .system: return ""
        case .kokoro: return "af_heart"
        case .phonon: return "Delia"
        case .libra: return "sam"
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
        // The 42 English voices of Phonon's catalog were scored; these scored
        // 4.44 or higher. Descriptions are shortened from Gradium's own.
        case .phonon: return [
            ("Delia", "Delia (low, grounded)"),
            ("Zoey", "Zoey (US, playful, upbeat)"),
            ("Preston", "Preston (focused, crisp)"),
            ("Trevor", "Trevor (resonant, buoyant)"),
            ("Hadley", "Hadley (even-toned, kind)"),
            ("Pippa", "Pippa (UK, confident, upbeat)"),
            ("Harper", "Harper (US, friendly)"),
            ("Easton", "Easton (punchy)"),
            ("Brooklyn", "Brooklyn (US, warm, young)"),
            ("Marlowe", "Marlowe (US, bubbly)"),
            ("Sterling", "Sterling (US, theatrical)"),
            ("Micah", "Micah (high energy)"),
            ("Imogen", "Imogen (UK, bubbly)"),
            ("Everly", "Everly (soft, relaxed)"),
            ("Toby", "Toby (UK, brisk)"),
            ("Tilly", "Tilly (UK, bright)"),
            ("Maeve", "Maeve (UK, brisk)"),
            ("Teddy", "Teddy (sparky)"),
            ("Reuben", "Reuben (UK, upbeat)"),
            ("Hugh", "Hugh (soft, airy)"),
            ("Sir Bramwell", "Sir Bramwell (pompous knight)"),
            ("The Snow Queen", "The Snow Queen (cool, regal)"),
            ("Fennick the Young Elf", "Fennick (child, elf)"),
        ]
        // All 8 voices were scored; the two below 4.3 (Omar, Bob) are left out.
        case .libra: return [
            ("sam", "Sam (male)"),
            ("aliya", "Aliya (female)"),
            ("nina", "Nina (female)"),
            ("maya", "Maya (female)"),
            ("jon", "Jon (male)"),
            ("sofia", "Sofia (female)"),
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
