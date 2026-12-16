import AVFoundation
import Observation

/// Orchestrates TTS across system voices and local AI models.
@MainActor @Observable
final class SpeechEngine: NSObject {
    enum State: Equatable {
        case idle
        case generating // local model is producing audio
        case speaking
        case paused
        case error(String)
    }

    private(set) var state: State = .idle
    private(set) var progress: Double = 0

    /// The text currently being spoken, and the range (UTF-16, within that text)
    /// of the word being heard right now. Used to highlight it in the editor.
    private(set) var spokenText: String?
    private(set) var spokenRange: NSRange?

    /// Mirrors the local runner's state while a local model is in use.
    private var localSyncTask: Task<Void, Never>?
    /// Whether the current speech came from a local model (vs the system voice).
    private var playingLocal = false

    // System voice backend
    private var synthesizer = AVSpeechSynthesizer()
    /// The utterance being spoken; callbacks for any other (stopped) one are ignored.
    private var currentUtterance: AVSpeechUtterance?
    /// Stopped synthesizers, kept alive briefly while they wind down.
    private var retiredSynthesizers: [AVSpeechSynthesizer] = []
    private var totalLength: Int = 0
    private var spokenLength: Int = 0

    // Local model backend
    let localRunner = LocalModelRunner()

    /// Which models are detected as installed.
    private(set) var installedModels: [String: Bool] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Public API

    func speak(_ text: String, settings: TTSSettings) {
        speak(text, using: settings.selectedEngine, settings: settings)
    }

    func speak(_ text: String, using engine: TTSEngineKind, settings: TTSSettings) {
        stop()
        spokenText = text
        playingLocal = engine.isLocalModel

        if playingLocal {
            speakLocal(text, engine: engine, settings: settings)
        } else {
            speakSystem(text, settings: settings)
        }
    }

    func stop() {
        // Stop system voice. A synthesizer isn't reliable after it has been
        // stopped (later speech can stay silent; see Apple's developer forums),
        // and here it may be stopped while paused, so switch to a fresh one.
        // The old one is detached first so its late "cancelled" callback can't
        // mark the next speech as finished.
        if synthesizer.isSpeaking || synthesizer.isPaused {
            let old = synthesizer
            old.delegate = nil
            old.stopSpeaking(at: .immediate)
            retiredSynthesizers.append(old)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    self?.retiredSynthesizers.removeAll { $0 === old }
                }
            }
            synthesizer = AVSpeechSynthesizer()
            synthesizer.delegate = self
        }
        currentUtterance = nil
        // Stop local model
        localSyncTask?.cancel()
        localSyncTask = nil
        localRunner.stop()

        state = .idle
        progress = 0
        spokenText = nil
        spokenRange = nil
    }

    func togglePause() {
        // Use the backend that is actually playing, not the current setting:
        // the engine may have been changed in Settings while paused.
        if playingLocal {
            localRunner.togglePause()
            syncLocalState()
        } else {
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
    }

    /// Detect which local models are installed.
    func detectInstalledModels() async {
        installedModels = await localRunner.checkAvailableModels()
    }

    private var settings: TTSSettings { TTSSettings.shared }

    // MARK: - System Voice

    private func speakSystem(_ text: String, settings: TTSSettings) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = settings.speechRate
        utterance.pitchMultiplier = settings.pitchMultiplier
        utterance.prefersAssistiveTechnologySettings = false
        utterance.voice = settings.resolvedVoice

        totalLength = text.count
        spokenLength = 0
        progress = 0

        currentUtterance = utterance
        synthesizer.speak(utterance)
        state = .speaking
    }

    // MARK: - Local Model

    private func speakLocal(_ text: String, engine: TTSEngineKind, settings: TTSSettings) {
        state = .generating

        localRunner.speak(
            text,
            model: engine,
            speed: settings.localModelSpeed,
            quality: settings.qualitySlider,
            voice: settings.voice(for: engine)
        )

        // Mirror the local runner's state, including through pauses (the loop
        // previously stopped at a pause, freezing progress after resuming).
        localSyncTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                self.syncLocalState()
                switch self.state {
                case .generating, .speaking, .paused:
                    try? await Task.sleep(for: .milliseconds(30))
                default:
                    return
                }
            }
        }
    }

    private func syncLocalState() {
        switch localRunner.state {
        case .idle:
            if state != .idle {
                state = .idle
                progress = localRunner.progress
            }
            spokenRange = nil
        case .generating:
            state = .generating
            progress = 0
        case .playing:
            state = localRunner.isPaused ? .paused : .speaking
            progress = localRunner.progress
            if spokenRange != localRunner.currentWordRange {
                spokenRange = localRunner.currentWordRange
            }
        case .error(let msg):
            state = .error(msg)
            spokenRange = nil
        }
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension SpeechEngine: @preconcurrency AVSpeechSynthesizerDelegate {
    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        guard utterance === currentUtterance else { return }
        spokenLength = characterRange.location + characterRange.length
        if totalLength > 0 {
            progress = Double(spokenLength) / Double(totalLength)
        }
        // The system voice reports each word exactly as it starts speaking it.
        spokenRange = characterRange
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        guard utterance === currentUtterance else { return }
        currentUtterance = nil
        state = .idle
        progress = 1
        spokenRange = nil
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        guard utterance === currentUtterance else { return }
        currentUtterance = nil
        state = .idle
        progress = 0
        spokenRange = nil
    }
}
