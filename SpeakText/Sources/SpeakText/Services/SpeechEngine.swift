import AVFoundation
import Observation

/// Wraps AVSpeechSynthesizer to stream TTS with quality/speed settings.
/// On Apple Silicon Macs, macOS provides high-quality neural voices that run
/// locally via the Neural Engine — these are effectively on-device AI models.
@Observable
final class SpeechEngine: NSObject {
    enum State: Equatable {
        case idle
        case speaking
        case paused
    }

    private(set) var state: State = .idle
    private(set) var progress: Double = 0 // 0..1

    private let synthesizer = AVSpeechSynthesizer()
    private var totalLength: Int = 0
    private var spokenLength: Int = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Public API

    func speak(_ text: String, settings: TTSSettings) {
        stop()

        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = settings.speechRate
        utterance.pitchMultiplier = settings.pitchMultiplier
        utterance.prefersAssistiveTechnologySettings = false

        // Pick the best available English voice based on quality setting.
        utterance.voice = bestVoice(premium: settings.preferPremiumVoice)

        totalLength = text.count
        spokenLength = 0
        progress = 0

        synthesizer.speak(utterance)
        state = .speaking
    }

    func stop() {
        guard state != .idle else { return }
        synthesizer.stopSpeaking(at: .immediate)
        state = .idle
        progress = 0
    }

    func togglePause() {
        switch state {
        case .speaking:
            synthesizer.pauseSpeaking(at: .word)
            state = .paused
        case .paused:
            synthesizer.continueSpeaking()
            state = .speaking
        default:
            break
        }
    }

    // MARK: - Voice selection

    /// Finds the best locally-available English voice.
    /// Prefers premium (neural) voices on Apple Silicon when quality is desired;
    /// falls back to the default enhanced voice for speed.
    private func bestVoice(premium: Bool) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }

        if premium {
            // Premium quality voices (identifier contains "premium" or "enhanced")
            if let premiumVoice = voices.first(where: { $0.quality == .premium }) {
                return premiumVoice
            }
            if let enhanced = voices.first(where: { $0.quality == .enhanced }) {
                return enhanced
            }
        }

        // Default: pick the best available
        if let enhanced = voices.first(where: { $0.quality == .enhanced }) {
            return enhanced
        }

        return AVSpeechSynthesisVoice(language: "en-US")
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension SpeechEngine: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        spokenLength = characterRange.location + characterRange.length
        if totalLength > 0 {
            progress = Double(spokenLength) / Double(totalLength)
        }
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        state = .idle
        progress = 1
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        state = .idle
        progress = 0
    }
}
