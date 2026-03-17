import AVFoundation
import Foundation

/// Runs local AI TTS models via a Python subprocess and plays the resulting audio.
@Observable
final class LocalModelRunner: NSObject {

    enum RunnerState: Equatable {
        case idle
        case generating
        case playing
        case error(String)
    }

    private(set) var state: RunnerState = .idle
    private(set) var progress: Double = 0

    private var audioPlayer: AVAudioPlayer?
    private var currentProcess: Process?
    private var playbackTimer: Timer?

    /// Path to the bundled Python inference script.
    private var scriptPath: String {
        // Look next to the executable first, then fall back to known paths
        let execURL = Bundle.main.executableURL ?? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
        let candidates = [
            execURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/tts_generate.py").path,
            execURL.deletingLastPathComponent()
                .appendingPathComponent("Scripts/tts_generate.py").path,
            // SPM build layout: .build/debug/SpeakText -> ../../Scripts/
            execURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/tts_generate.py").path,
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
            ?? "Scripts/tts_generate.py"
    }

    /// The Python 3 executable to use.
    private var pythonPath: String {
        // Prefer python3 from common locations
        let candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
            ?? "python3"
    }

    // MARK: - Public API

    /// Check which models are installed on this system.
    func checkAvailableModels() async -> [String: Bool] {
        do {
            let output = try await runPython(args: ["--check"])
            if let data = output.data(using: .utf8),
               let dict = try JSONSerialization.jsonObject(with: data) as? [String: Bool] {
                return dict
            }
        } catch {
            // Ignore — will return empty
        }
        return [:]
    }

    /// Generate speech from text using the specified model and play it.
    func speak(_ text: String, model: TTSEngineKind, speed: Float, quality: Double, voice: String) {
        stop()
        state = .generating
        progress = 0

        Task { @MainActor in
            do {
                let outputPath = try await generate(
                    text: text, model: model, speed: speed,
                    quality: quality, voice: voice
                )
                try playAudio(at: outputPath)
            } catch {
                if state != .idle { // not cancelled
                    state = .error(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        currentProcess?.terminate()
        currentProcess = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playbackTimer?.invalidate()
        playbackTimer = nil
        state = .idle
        progress = 0
    }

    func togglePause() {
        guard let player = audioPlayer else { return }
        if player.isPlaying {
            player.pause()
            playbackTimer?.invalidate()
            state = .playing // keep state but pause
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
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: request)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"

        let output = try await runPython(args: [], stdin: jsonString)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("ERROR:") {
            throw LocalModelError.generationFailed(trimmed)
        }

        // The script prints the output path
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
            guard let self, let player = self.audioPlayer else { return }
            if player.duration > 0 {
                self.progress = player.currentTime / player.duration
            }
        }
    }

    // MARK: - Process Management

    private func runPython(args: [String], stdin: String? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: pythonPath)
            process.arguments = [scriptPath] + args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            if let input = stdin {
                let stdinPipe = Pipe()
                process.standardInput = stdinPipe
                stdinPipe.fileHandleForWriting.write(input.data(using: .utf8) ?? Data())
                stdinPipe.fileHandleForWriting.closeFile()
            }

            process.terminationHandler = { _ in
                let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderr = String(data: stderrData, encoding: .utf8) ?? ""

                if process.terminationStatus != 0 && !output.hasPrefix("ERROR:") {
                    continuation.resume(
                        throwing: LocalModelError.processFailed(
                            stderr.isEmpty ? "Process exited with code \(process.terminationStatus)" : stderr
                        )
                    )
                } else {
                    continuation.resume(returning: output)
                }
            }

            do {
                self.currentProcess = process
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

// MARK: - AVAudioPlayerDelegate

extension LocalModelRunner: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playbackTimer?.invalidate()
        state = .idle
        progress = flag ? 1 : 0
    }
}

// MARK: - Errors

enum LocalModelError: LocalizedError {
    case generationFailed(String)
    case outputNotFound(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .generationFailed(let msg): return msg
        case .outputNotFound(let path): return "Output file not found: \(path)"
        case .processFailed(let msg): return "Python process failed: \(msg)"
        }
    }
}
