import Foundation
import Observation

/// What the app's controls drive: speaks text with the selected voice model
/// and reports the state, the progress and the word being heard.
@MainActor @Observable
final class SpeechEngine {
    enum State: Equatable {
        case idle
        case generating // the model is producing audio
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

    /// Mirrors the runner's state while it works.
    private var localSyncTask: Task<Void, Never>?

    // Local model backend
    let localRunner = LocalModelRunner()

    /// Which models are detected as installed.
    private(set) var installedModels: [String: Bool] = [:]

    // MARK: - Public API

    func speak(_ text: String, settings: TTSSettings) {
        speak(text, using: settings.selectedEngine, settings: settings)
    }

    func speak(_ text: String, using engine: TTSEngineKind, settings: TTSSettings) {
        stop()
        spokenText = text
        speakLocal(text, engine: engine, settings: settings)
    }

    func stop() {
        localSyncTask?.cancel()
        localSyncTask = nil
        localRunner.stop()

        state = .idle
        progress = 0
        spokenText = nil
        spokenRange = nil
    }

    func togglePause() {
        localRunner.togglePause()
        syncLocalState()
    }

    /// Detect which local models are installed.
    func detectInstalledModels() async {
        installedModels = await localRunner.checkAvailableModels()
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
