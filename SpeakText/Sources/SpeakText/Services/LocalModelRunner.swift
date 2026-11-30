import AVFoundation
import Foundation

/// Runs local AI TTS models via a Python subprocess and plays the resulting audio.
/// Uses PythonEnvironment for the managed venv and uv-based package installation.
@MainActor @Observable
final class LocalModelRunner: NSObject {

    enum RunnerState: Equatable {
        case idle
        case generating
        case playing
        case error(String)
    }

    private(set) var state: RunnerState = .idle
    private(set) var progress: Double = 0
    /// Range (in the spoken text) of the word currently being heard.
    private(set) var currentWordRange: NSRange?

    private var wordTimings: WordTimings?
    private var audioPlayer: AVAudioPlayer?
    /// The in-flight install/generate/play job. Cancelling it terminates the
    /// Python process and guarantees its audio is never played.
    private var speakTask: Task<Void, Never>?
    private var playbackTimer: Timer?

    private let pyEnv = PythonEnvironment.shared

    // MARK: - Public API

    /// Check which models are installed in the managed venv.
    func checkAvailableModels() async -> [String: Bool] {
        await pyEnv.checkInstalledModels()
    }

    /// Ensure the model's packages are installed, then generate and play speech.
    func speak(_ text: String, model: TTSEngineKind, speed: Float, quality: Double, voice: String) {
        stop()
        state = .generating
        progress = 0

        speakTask = Task { @MainActor in
            do {
                // Auto-setup venv + install if needed. A Stop during an install
                // lets the install finish (so the model is ready next time) but
                // stops before generating.
                try await pyEnv.ensureVenv(for: model)
                try await pyEnv.installPackages(for: model)
                try Task.checkCancellation()

                let outputPath = try await generate(
                    text: text, model: model, speed: speed,
                    quality: quality, voice: voice
                )
                // Stop may have been pressed while the model was generating.
                try Task.checkCancellation()
                wordTimings = WordTimings.load(forAudioAt: outputPath)
                try playAudio(at: outputPath)
            } catch is CancellationError {
                // Stopped by the user; stop() already reset the state.
            } catch {
                if !Task.isCancelled {
                    state = .error(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        speakTask?.cancel()
        speakTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playbackTimer?.invalidate()
        playbackTimer = nil
        wordTimings = nil
        currentWordRange = nil
        state = .idle
        progress = 0
    }

    func togglePause() {
        guard let player = audioPlayer else { return }
        if player.isPlaying {
            player.pause()
            playbackTimer?.invalidate()
            state = .playing
        } else {
            player.play()
            startPlaybackTimer()
        }
    }

    var isPaused: Bool {
        if let player = audioPlayer, !player.isPlaying, state == .playing {
            return true
        }
        return false
    }

    // MARK: - Generation

    private func generate(
        text: String, model: TTSEngineKind, speed: Float,
        quality: Double, voice: String
    ) async throws -> String {
        let tempDir = FileManager.default.temporaryDirectory
        let outputPath = tempDir.appendingPathComponent("speaktext_\(UUID().uuidString).wav").path

        let request: [String: Any] = [
            "text": text,
            "model": model.pythonModelID,
            "speed": speed,
            "quality": quality,
            "voice": voice,
            "output": outputPath,
            "models_dir": pyEnv.modelsDir.path,
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: request)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"

        let output = try await pyEnv.run(
            pyEnv.pythonPath(for: model),
            args: [pyEnv.scriptPath],
            stdin: jsonString,
            forEngine: model,
            terminateOnCancel: true
        )
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("ERROR:") {
            throw LocalModelError.generationFailed(trimmed)
        }

        let resultPath = trimmed.isEmpty ? outputPath : trimmed
        guard FileManager.default.fileExists(atPath: resultPath) else {
            throw LocalModelError.outputNotFound(resultPath)
        }

        return resultPath
    }

    // MARK: - Audio Playback

    private func playAudio(at path: String) throws {
        let url = URL(fileURLWithPath: path)
        audioPlayer = try AVAudioPlayer(contentsOf: url)
        audioPlayer?.delegate = self
        audioPlayer?.play()
        state = .playing
        startPlaybackTimer()
    }

    private func startPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.audioPlayer else { return }
                if player.duration > 0 {
                    self.progress = player.currentTime / player.duration
                }
                let word = self.wordTimings?.range(at: player.currentTime)
                if word != self.currentWordRange {
                    self.currentWordRange = word
                }
            }
        }
    }
}

// MARK: - AVAudioPlayerDelegate

extension LocalModelRunner: @preconcurrency AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playbackTimer?.invalidate()
        currentWordRange = nil
        state = .idle
        progress = flag ? 1 : 0
    }
}

// MARK: - Errors

enum LocalModelError: LocalizedError {
    case generationFailed(String)
    case outputNotFound(String)

    var errorDescription: String? {
        switch self {
        case .generationFailed(let msg): return msg
        case .outputNotFound(let path): return "Output file not found: \(path)"
        }
    }
}
