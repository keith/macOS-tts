import Foundation

/// The voice model that speaks.
///
/// Only the best local models are offered: the fastest and highest-quality ones
/// on Apple Silicon, each of which keeps its model loaded in a persistent worker
/// and streams sentence by sentence. Case order is the order shown in Settings.
/// Raw values are persisted in UserDefaults, so never change an existing one;
/// a stored value for a removed engine maps to its successor (`migrated(from:)`)
/// or falls back to `recommendedDefault`.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case kokoro = "Kokoro"
    case phonon = "Phonon"

    /// The engine that replaced a removed one, for a stored raw value that no
    /// longer matches a case.
    static func migrated(from rawValue: String) -> TTSEngineKind? {
        switch rawValue {
        case "Pocket TTS": return .phonon  // Phonon is Pocket TTS's successor
        default: return nil                // e.g. the macOS voices, Libra, KittenTTS: the default
        }
    }

    /// Default engine for new installs. On Apple Silicon, Kokoro is the best
    /// quality-per-second option: in an Apple M4 benchmark it ran ~10x real time
    /// on the CPU, with exact word timings for highlighting. Phonon 31M scores as
    /// natural (UTMOS 4.5) but has no exact timings.
    static let recommendedDefault: TTSEngineKind = .kokoro

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .kokoro: return "Kokoro"
        case .phonon: return "Phonon"
        }
    }

    /// What choosing this model means, in a few words, for Settings.
    var summary: String {
        switch self {
        case .kokoro: return "Recommended. Fastest, with exact word highlighting."
        case .phonon: return "More voices. Word highlighting is approximate."
        }
    }

    /// The Python model identifier passed to the inference script.
    /// Must match the keys in the GENERATORS dict in the embedded Python script.
    var pythonModelID: String {
        switch self {
        case .kokoro: return "kokoro"
        case .phonon: return "phonon"
        }
    }

    /// Name of the engine's Python venv (one per engine, to avoid dependency
    /// conflicts).
    var venvID: String { pythonModelID }

    /// Every venv the current engines use; anything else under venvs/ belongs to
    /// a removed engine and is deleted to free disk space.
    static var activeVenvIDs: Set<String> {
        Set(allCases.map(\.venvID))
    }

    /// Pip packages needed for this model.
    /// Versions are pinned so that existing venvs are upgraded when the app updates.
    var pipPackages: [String] {
        switch self {
        case .kokoro: return ["kokoro-onnx==0.6.1", "soundfile", "numpy"]
        // ptts needs only NumPy (the runtime is Rust); the model is pinned in the script.
        case .phonon: return ["ptts==0.10.0", "numpy"]
        }
    }

    /// The voice used until the user picks another: the best-sounding one.
    ///
    /// Chosen by measurement: every English voice read the same test sentences
    /// and was scored for naturalness with UTMOS (the predictor behind the
    /// Hugging Face TTS leaderboard), plus Kokoro's own published voice grades.
    /// Kokoro's af_heart is its only grade-A voice and scored highest (4.48;
    /// the previous default af_bella scored 3.93). Phonon's Delia is among its top
    /// scorers (4.51) with no misread words.
    var recommendedVoice: String {
        switch self {
        case .kokoro: return "af_heart"
        case .phonon: return "Delia"
        }
    }

    /// Voice options for this engine, best first (see `recommendedVoice`).
    /// Voices that scored clearly worse are left out.
    var availableVoices: [(id: String, label: String)] {
        switch self {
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
        }
    }
}
