import Foundation

/// The TTS engine backend to use.
/// Case order is the order shown in Settings. Raw values are persisted in
/// UserDefaults, so never change an existing one.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable {
    case system = "System"
    case kokoro = "Kokoro"
    case pockettts = "Pocket TTS"
    case supertonic = "Supertonic"
    case qwen3tts = "Qwen3-TTS"
    case voxcpm2 = "VoxCPM2"
    case voxtral = "Voxtral TTS"
    case kittentts = "KittenTTS"
    case chatterbox = "Chatterbox"
    case vibevoice = "VibeVoice"
    case dia = "Dia"
    case bark = "Bark"
    case f5tts = "F5-TTS"
    case outetts = "OuteTTS"
    case melo = "MeloTTS"

    /// Default engine for new installs. On Apple Silicon, Kokoro is the best
    /// quality-per-second option: in an Apple M4 benchmark it ran ~10x real time
    /// on the CPU (vs ~4.8x for Supertonic 3 and ~7.8x for Pocket TTS) while
    /// scoring the highest predicted naturalness (UTMOS ~4.45) of the small models.
    static let recommendedDefault: TTSEngineKind = .kokoro

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "macOS System (AVSpeech)"
        case .supertonic: return "Supertonic 3 (Supertone)"
        case .voxcpm2: return "VoxCPM2 2B (MLX)"
        case .voxtral: return "Voxtral TTS 4B (Mistral, MLX)"
        case .kokoro: return "Kokoro 82M — Recommended"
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
        case .supertonic:
            return "Supertone's Supertonic 3, a small on-device model run with ONNX on the CPU. Natural-sounding, 31 languages, 10 voices; about half Kokoro's speed on Apple Silicon. The quality slider sets the synthesis steps (5–12)."
        case .voxcpm2:
            return "OpenBMB's 2B tokenizer-free model with 48 kHz output, run via MLX (8-bit). Each voice is a text description of a speaker (voice design). Apple Silicon only; about 3 GB of memory."
        case .voxtral:
            return "Mistral's 4B expressive TTS with 20 preset voices across 9 languages, run via MLX (bf16). High quality but large: needs 16 GB of memory or more. Weights are licensed CC BY-NC (non-commercial)."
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
        case .supertonic: return "supertonic"
        case .voxcpm2: return "voxcpm2"
        case .voxtral: return "voxtral"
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

    /// Engines that run through mlx-audio share one venv (and one install of its
    /// dependencies); every other engine gets its own to avoid version conflicts.
    var venvID: String {
        switch self {
        case .qwen3tts, .voxcpm2, .voxtral: return "mlx-audio"
        default: return pythonModelID
        }
    }

    /// Shared by every engine with venvID "mlx-audio". The [tts] extra brings in
    /// mistral-common, which Voxtral's tokenizer needs.
    private static let mlxAudioPackages = ["mlx-audio[tts]==0.6.8", "numpy", "scipy"]

    /// Pip packages needed for this model.
    /// Versions are pinned so that existing venvs are upgraded when the app updates.
    var pipPackages: [String] {
        switch self {
        case .system: return []
        case .supertonic: return ["supertonic==1.3.1", "numpy", "scipy"]
        case .kokoro: return ["kokoro-onnx==0.6.1", "soundfile", "numpy"]
        case .qwen3tts, .voxcpm2, .voxtral: return Self.mlxAudioPackages
        case .pockettts: return ["pocket-tts==4.0.1", "numpy", "scipy"]
        case .dia: return ["torch", "torchaudio", "nari-tts @ git+https://github.com/nari-labs/dia.git@2811af1c", "soundfile", "numpy"]
        case .bark: return ["suno-bark", "scipy", "numpy"]
        case .f5tts: return ["f5-tts-mlx"]
        case .outetts: return ["outetts==0.4.4"]
        case .melo: return ["melotts"]
        case .chatterbox: return ["setuptools", "resemble-perth", "chatterbox-tts==0.1.7"]
        // kittenml 0.9.8 only requires transformers>=4.55, but with transformers 5.x
        // it returns truncated or silent audio. Keep it on 4.x.
        case .kittentts: return ["kittenml[mlx]==0.9.8", "transformers<5"]
        case .vibevoice: return [
            "vibevoice[streamingtts] @ git+https://github.com/microsoft/VibeVoice.git@16fb2cb1217c9934a886e1948ffb06120caa2df5",
        ]
        }
    }

    /// Known voice options for this engine. Empty means free-form text input.
    var availableVoices: [(id: String, label: String)] {
        switch self {
        case .system: return [] // handled separately via AVSpeechSynthesisVoice
        case .supertonic: return [
            ("F1", "F1 (Female)"), ("F2", "F2 (Female)"), ("F3", "F3 (Female)"),
            ("F4", "F4 (Female)"), ("F5", "F5 (Female)"),
            ("M1", "M1 (Male)"), ("M2", "M2 (Male)"), ("M3", "M3 (Male)"),
            ("M4", "M4 (Male)"), ("M5", "M5 (Male)"),
        ]
        case .voxcpm2: return [
            // Keys are mapped to voice-design descriptions in the Python script.
            ("warm_female", "Warm, gentle woman"),
            ("narrator_female", "Clear female narrator"),
            ("calm_male", "Calm, deep-voiced man"),
            ("bright_male", "Energetic young man"),
            ("elderly_male", "Wise older man"),
        ]
        case .voxtral: return [
            ("casual_male", "Casual (Male)"),
            ("casual_female", "Casual (Female)"),
            ("cheerful_female", "Cheerful (Female)"),
            ("neutral_male", "Neutral (Male)"),
            ("neutral_female", "Neutral (Female)"),
        ]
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
        case .supertonic: return 0.2...0.8
        case .voxcpm2: return 0.6...1.0
        case .voxtral: return 0.7...1.0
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
