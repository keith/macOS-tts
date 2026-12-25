import AVFoundation
import Foundation

/// Speaks text with a local AI model.
///
/// Text goes to a long-running TTSWorker (one Python process per engine venv),
/// which keeps the model loaded and streams audio back one sentence at a time,
/// reusing cached audio for sentences it has spoken before. Sentences are
/// played back to back as they arrive, so playback starts after the first one.
@MainActor @Observable
final class LocalModelRunner: NSObject {

    enum RunnerState: Equatable {
        case idle
        /// Waiting for audio: model loading, first sentence generating, or
        /// playback caught up with generation.
        case generating
        case playing
        case error(String)
    }

    private(set) var state: RunnerState = .idle
    private(set) var progress: Double = 0
    /// Range (in the spoken text) of the word currently being heard.
    private(set) var currentWordRange: NSRange?
    /// Paused by the user; playback resumes from the same spot.
    private(set) var isPaused = false

    /// A worker with nothing to do is shut down after this long, freeing the
    /// model's memory; the next request loads it again.
    static let workerIdleTimeout: TimeInterval = 10 * 60

    private struct Chunk {
        let url: URL
        let timings: WordTimings?
        /// Where this chunk's text is in the spoken text (UTF-16).
        let range: NSRange
    }

    private let pyEnv = PythonEnvironment.shared

    /// Self-test only: use this Python, script and model ID (the script's
    /// dependency-free "selftest" engine) instead of the engine's installed venv.
    @ObservationIgnored var testOverride: (python: String, script: String, modelID: String)?

    // Worker
    @ObservationIgnored private var worker: TTSWorker?
    @ObservationIgnored private var workerStartup: (venvID: String, task: Task<TTSWorker, Error>)?
    @ObservationIgnored private var idleTimer: Timer?

    // Current request
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var requestID: String?
    @ObservationIgnored private var textLength = 0
    @ObservationIgnored private var plan: [NSRange] = []
    @ObservationIgnored private var readyChunks: [Int: Chunk] = [:]
    @ObservationIgnored private var nextIndex = 0
    @ObservationIgnored private var allChunksReceived = false

    // Playback
    @ObservationIgnored private var current: Chunk?
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var playbackTimer: Timer?

    // MARK: - Public API

    /// Check which models are installed in their venvs.
    func checkAvailableModels() async -> [String: Bool] {
        await pyEnv.checkInstalledModels()
    }

    /// Install the model if needed, then stream and play `text`.
    func speak(_ text: String, model: TTSEngineKind, speed: Float, quality: Double, voice: String) {
        stop()
        idleTimer?.invalidate()
        state = .generating
        textLength = (text as NSString).length

        let id = UUID().uuidString
        requestID = id
        let request: [String: Any] = [
            "model": testOverride?.modelID ?? model.pythonModelID,
            "text": text,
            "voice": voice,
            "speed": Double(speed),
            "quality": quality,
            "models_dir": pyEnv.modelsDir.path,
            "cache_dir": pyEnv.audioCacheDir.path,
            "cache_limit_mb": pyEnv.audioCacheLimitMB,
        ]

        setupTask = Task { @MainActor in
            do {
                let worker = try await self.startedWorker(for: model, voice: voice)
                // Stop (or a newer request) may have arrived during setup.
                guard self.requestID == id, !Task.isCancelled else { return }
                try worker.speak(id: id, request: request) { [weak self] event in
                    self?.handle(event, requestID: id)
                }
            } catch is CancellationError {
                // Stopped by the user.
            } catch {
                if self.requestID == id {
                    self.fail(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        setupTask?.cancel()
        setupTask = nil
        if let id = requestID {
            worker?.cancel(id: id)  // the worker stays up, with the model loaded
        }
        requestID = nil
        resetPlayback()
        state = .idle
        progress = 0
        scheduleIdleShutdown()
    }

    func togglePause() {
        guard requestID != nil else { return }
        if isPaused {
            isPaused = false
            if let player = audioPlayer {
                player.play()
                state = .playing
                startPlaybackTimer()
            } else {
                playNext()
            }
        } else {
            isPaused = true
            audioPlayer?.pause()
            playbackTimer?.invalidate()
        }
    }

    // MARK: - Worker

    /// The worker for `model`'s venv, starting it (and installing the model
    /// first, if needed) when necessary. Only one worker runs at a time, so only
    /// one model is held in memory.
    private func startedWorker(for model: TTSEngineKind, voice: String) async throws -> TTSWorker {
        if let test = testOverride {
            if let worker, worker.isRunning, worker.venvID == "selftest" { return worker }
            worker?.terminate()
            let started = try TTSWorker(
                python: test.python, script: test.script,
                environment: ProcessInfo.processInfo.environment, venvID: "selftest",
                log: { PythonEnvironment.shared.appendLog($0, timestamped: false) }
            )
            worker = started
            return started
        }
        if let worker, worker.isRunning, worker.venvID == model.venvID {
            return worker
        }
        if let startup = workerStartup, startup.venvID == model.venvID {
            return try await startup.task.value
        }
        worker?.terminate()
        worker = nil

        let pyEnv = pyEnv
        // Not tied to the caller's cancellation: if Stop is pressed during an
        // install, the install still finishes so the model is ready next time.
        let task = Task<TTSWorker, Error> { @MainActor in
            try await pyEnv.ensureVenv(for: model)
            try await pyEnv.installPackages(for: model, voices: [voice])
            return try TTSWorker(
                python: pyEnv.pythonPath(for: model),
                script: pyEnv.scriptPath,
                environment: pyEnv.processEnvironment(for: model),
                venvID: model.venvID,
                log: { pyEnv.appendLog($0, timestamped: false) }
            )
        }
        workerStartup = (model.venvID, task)
        do {
            let started = try await task.value
            guard workerStartup?.task == task else {
                // A different engine was requested meanwhile.
                started.terminate()
                throw CancellationError()
            }
            workerStartup = nil
            worker = started
            return started
        } catch {
            if workerStartup?.task == task {
                workerStartup = nil
            }
            throw error
        }
    }

    private func scheduleIdleShutdown() {
        idleTimer?.invalidate()
        guard worker != nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.workerIdleTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.requestID == nil else { return }
                self.worker?.terminate()
                self.worker = nil
            }
        }
    }

    // MARK: - Streaming

    private func handle(_ event: TTSWorker.Event, requestID id: String) {
        guard id == requestID else { return }
        switch event {
        case .plan(let chunks):
            plan = chunks
        case .chunk(let index, let url, let words, _):
            let range = index < plan.count ? plan[index] : NSRange(location: 0, length: 0)
            readyChunks[index] = Chunk(
                url: url,
                timings: words.isEmpty ? nil : WordTimings(words: words),
                range: range
            )
            if audioPlayer == nil && !isPaused {
                playNext()
            }
        case .done:
            allChunksReceived = true
            if audioPlayer == nil && !isPaused {
                playNext()
            }
        case .cancelled:
            break
        case .error(let message):
            fail(message)
        }
    }

    /// Play the next chunk if it is ready; otherwise wait for it, or finish.
    private func playNext() {
        guard let chunk = readyChunks.removeValue(forKey: nextIndex) else {
            if allChunksReceived && nextIndex >= plan.count {
                finish()
            } else {
                state = .generating  // playback caught up with generation
            }
            return
        }
        nextIndex += 1
        do {
            let player = try AVAudioPlayer(contentsOf: chunk.url)
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player
            current = chunk
            player.play()
            state = .playing
            startPlaybackTimer()
        } catch {
            fail("Could not play audio: \(error.localizedDescription)")
        }
    }

    private func finish() {
        requestID = nil
        resetPlayback()
        progress = 1
        state = .idle
        scheduleIdleShutdown()
    }

    private func fail(_ message: String) {
        if let id = requestID {
            worker?.cancel(id: id)
        }
        requestID = nil
        resetPlayback()
        state = .error(message)
        scheduleIdleShutdown()
    }

    private func resetPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playbackTimer?.invalidate()
        playbackTimer = nil
        current = nil
        plan = []
        readyChunks = [:]
        nextIndex = 0
        allChunksReceived = false
        currentWordRange = nil
        isPaused = false
    }

    private func startPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePlaybackPosition()
            }
        }
    }

    private func updatePlaybackPosition() {
        guard let player = audioPlayer, let chunk = current else { return }
        if textLength > 0, player.duration > 0 {
            let fraction = min(1, player.currentTime / player.duration)
            progress = (Double(chunk.range.location) + fraction * Double(chunk.range.length)) / Double(textLength)
        }
        let word = chunk.timings?.range(at: player.currentTime)
        if word != currentWordRange {
            currentWordRange = word
        }
    }
}

// MARK: - AVAudioPlayerDelegate

extension LocalModelRunner: @preconcurrency AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === audioPlayer else { return }
        playbackTimer?.invalidate()
        audioPlayer = nil
        if !isPaused {
            playNext()
        }
    }
}
