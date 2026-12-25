import Foundation

/// Manages a dedicated Python virtual environment for local TTS models.
/// Uses vendored `uv` (bundled in the .app) to create venvs and install packages.
/// Venv lives at ~/Library/Application Support/SpeakText/venv/
@MainActor @Observable
final class PythonEnvironment {
    static let shared = PythonEnvironment()

    enum Status: Equatable {
        case notSetup
        case creatingVenv
        case installing(String) // package name
        case ready
        case error(String)
    }

    private(set) var status: Status = .notSetup
    var installLog: String = ""

    // MARK: - Paths

    /// ~/Library/Application Support/SpeakText/
    var appSupportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpeakText", isDirectory: true)
    }

    /// ~/Library/Application Support/SpeakText/venvs/<venvID>/
    func venvDir(for engine: TTSEngineKind) -> URL {
        appSupportDir.appendingPathComponent("venvs", isDirectory: true)
            .appendingPathComponent(engine.venvID, isDirectory: true)
    }

    /// Python executable inside a per-model venv.
    func pythonPath(for engine: TTSEngineKind) -> String {
        venvDir(for: engine).appendingPathComponent("bin/python3").path
    }

    /// Whether a per-model venv exists and has a working Python.
    func isVenvReady(for engine: TTSEngineKind) -> Bool {
        FileManager.default.fileExists(atPath: pythonPath(for: engine))
    }

    /// Path to the vendored uv binary.
    /// Searches: app bundle Resources, next to executable, fallback to PATH.
    var uvPath: String {
        let candidates: [String] = [
            // Inside .app bundle: SpeakText.app/Contents/Resources/uv
            Bundle.main.resourceURL?.appendingPathComponent("uv").path,
            // Next to the executable (dev builds)
            Bundle.main.executableURL?
                .deletingLastPathComponent()
                .appendingPathComponent("uv").path,
            // SPM dev: next to .build
            Bundle.main.executableURL?
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("uv").path,
        ].compactMap { $0 }

        if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            return found
        }

        // Fallback: check common install locations
        let systemPaths = [
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
        ]
        if let found = systemPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            return found
        }

        return "uv" // hope it's on PATH
    }

    /// Path of the TTS backend script (written from `embeddedScript`).
    var scriptPath: String {
        appSupportDir.appendingPathComponent("speaktext_tts.py").path
    }

    /// ~/Library/Application Support/SpeakText/models/
    var modelsDir: URL { appSupportDir.appendingPathComponent("models", isDirectory: true) }

    /// ~/Library/Caches/SpeakText/audio/ — generated speech, one file per
    /// sentence, reused when the same text is spoken again. The worker keeps it
    /// under `audioCacheLimitMB`, dropping least recently used files first.
    var audioCacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpeakText/audio", isDirectory: true)
    }

    let audioCacheLimitMB = 1024

    // MARK: - Setup

    private init() {}

    /// At launch: write the current script (Settings' "installed" check runs it
    /// before anything is spoken) and clean up files from removed engines.
    func prepare() {
        do {
            try writeScript()
        } catch {
            appendLog("Could not write TTS script: \(error.localizedDescription)")
        }
        removeObsoleteFiles()
    }

    /// Delete venvs of engines that were removed from the app (each can be
    /// several GB), plus files left by older versions. Runs in the background.
    func removeObsoleteFiles() {
        let venvsDir = appSupportDir.appendingPathComponent("venvs", isDirectory: true)
        let keep = TTSEngineKind.activeVenvIDs
        let leftovers = [
            appSupportDir.appendingPathComponent("tts_generate.py"),
        ] + Self.obsoleteModelFiles.map { modelsDir.appendingPathComponent($0) }
            + Self.obsoleteHuggingFaceModels.map { Self.huggingFaceHubDir.appendingPathComponent($0) }
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let venvs = (try? fm.contentsOfDirectory(at: venvsDir, includingPropertiesForKeys: nil)) ?? []
            for venv in venvs where !keep.contains(venv.lastPathComponent) {
                try? fm.removeItem(at: venv)
            }
            for file in leftovers where fm.fileExists(atPath: file.path) {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// Hugging Face downloads of every engine SpeakText used to offer (from
    /// under 1 GB to about 6 GB each). Only these exact folders are deleted;
    /// the rest of the shared cache is left alone, and a missing one is skipped.
    private static let obsoleteHuggingFaceModels = [
        "Ekam/Libra-TTS",
        "KittenML/kitten-tts-2", "KittenML/kitten-tts-mini-0.8",
        "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit",
        "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit",
        "mlx-community/VoxCPM2-8bit", "mlx-community/Voxtral-4B-TTS-2603-mlx-bf16",
        "microsoft/VibeVoice-Realtime-0.5B", "microsoft/VibeVoice-1.5B",
        "nari-labs/Dia-1.6B",
        "ResembleAI/chatterbox", "ResembleAI/chatterbox-turbo",
        "suno/bark", "SWivid/F5-TTS", "myshell-ai/MeloTTS-English",
        "Supertone/supertonic-3", "kyutai/pocket-tts",
    ].map { "models--" + $0.replacingOccurrences(of: "/", with: "--") }

    /// Where huggingface_hub keeps downloads: $HF_HUB_CACHE, $HF_HOME/hub, or
    /// ~/.cache/huggingface/hub.
    private static var huggingFaceHubDir: URL {
        let env = ProcessInfo.processInfo.environment
        if let hub = env["HF_HUB_CACHE"], !hub.isEmpty {
            return URL(fileURLWithPath: (hub as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let home = env["HF_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
                .appendingPathComponent("hub", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
    }

    /// Model files only used by removed engines.
    private static let obsoleteModelFiles = [
        "vibevoice_rt_en-Carter_man.pt", "vibevoice_rt_en-Davis_man.pt",
        "vibevoice_rt_en-Emma_woman.pt", "vibevoice_rt_en-Frank_man.pt",
        "vibevoice_rt_en-Grace_woman.pt", "vibevoice_rt_en-Mike_man.pt",
        "vibevoice_rt_in-Samuel_man.pt",
        "vibevoice_en-Alice_woman.wav", "vibevoice_en-Carter_man.wav",
        "vibevoice_en-Frank_man.wav", "vibevoice_en-Maya_woman.wav",
    ]

    /// Environment for running Python in an engine's venv: the venv's bin first
    /// on PATH, and none of the user's PYTHONPATH/PYTHONHOME.
    func processEnvironment(for engine: TTSEngineKind?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let engine {
            let venv = venvDir(for: engine)
            env["VIRTUAL_ENV"] = venv.path
            env["PATH"] = "\(venv.appendingPathComponent("bin").path):\(env["PATH"] ?? "/usr/bin")"
        }
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "PYTHONHOME")
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    /// Write the embedded TTS inference script to app support directory.
    func writeScript() throws {
        try FileManager.default.createDirectory(
            at: appSupportDir, withIntermediateDirectories: true
        )
        try Self.embeddedScript.write(
            toFile: scriptPath, atomically: true, encoding: .utf8
        )
    }

    /// Ensure the per-model venv exists. Creates it if needed.
    func ensureVenv(for engine: TTSEngineKind) async throws {
        // Always (re-)write the inference script so updates propagate
        try writeScript()

        let venv = venvDir(for: engine)
        let python = pythonPath(for: engine)

        if isVenvReady(for: engine) {
            status = .ready
            return
        }

        status = .creatingVenv
        appendLog("Creating Python virtual environment for \(engine.displayName) at \(venv.path)...")

        // Create app support directory and write the inference script
        try FileManager.default.createDirectory(
            at: appSupportDir, withIntermediateDirectories: true
        )
        try writeScript()

        // Create venv with uv
        try await run(uvPath, args: ["venv", "--python", "3.11", venv.path])
        appendLog("Virtual environment created for \(engine.displayName).")

        guard isVenvReady(for: engine) else {
            let msg = "Failed to create venv — python3 not found at \(python)"
            status = .error(msg)
            throw PythonEnvError.venvCreationFailed(msg)
        }

        status = .ready
    }

    /// Install packages for a specific engine into its dedicated venv, then
    /// run it once (see `warmUp`). `voices` are the voices to fetch now, besides
    /// the engine's recommended one (e.g. the voice picked in Settings).
    func installPackages(for engine: TTSEngineKind, voices: [String] = []) async throws {
        guard engine.isLocalModel else { return }

        try await ensureVenv(for: engine)

        let packages = engine.pipPackages
        guard !packages.isEmpty else { return }

        let python = pythonPath(for: engine)

        status = .installing(engine.displayName)
        appendLog("Installing \(engine.displayName) packages: \(packages.joined(separator: ", "))...")

        // uv pip install --python <venv-python> <packages...>
        try await run(
            uvPath,
            args: ["pip", "install", "--python", python] + packages
        )

        appendLog("\(engine.displayName) installed successfully.")

        // Download model-specific files (e.g. voices.bin for Kokoro)
        try await downloadModelFiles(for: engine)

        try await warmUp(engine, voices: voices)

        status = .ready
    }

    /// Speak one short sentence per voice and discard it, so an install also
    /// fetches everything a first real use would (model weights, voice files)
    /// and the first sentence afterwards starts as fast as any other. Runs once
    /// per install, and again only when an update changes the engine's packages.
    private func warmUp(_ engine: TTSEngineKind, voices: [String]) async throws {
        let marker = venvDir(for: engine).appendingPathComponent(".speaktext-warmed-up")
        let key = engine.pipPackages.joined(separator: " ") + "\n"
        if (try? String(contentsOf: marker, encoding: .utf8)) == key { return }

        var seen = Set<String>()
        let unique = ([engine.recommendedVoice] + voices).filter { !$0.isEmpty && seen.insert($0).inserted }
        status = .installing("Downloading \(engine.displayName) model")
        appendLog("Running \(engine.displayName) once to download its model and voices (\(unique.joined(separator: ", ")))...")
        let output = try await run(
            pythonPath(for: engine),
            args: [scriptPath, "--warmup", engine.pythonModelID, modelsDir.path] + unique,
            forEngine: engine
        )
        guard output.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("ok") else {
            let msg = "Test run of \(engine.displayName) failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
            status = .error(msg)
            throw PythonEnvError.processFailed(msg)
        }
        try? key.write(to: marker, atomically: true, encoding: .utf8)
        appendLog("\(engine.displayName) is ready.")
    }

    /// Check which models have their packages installed by probing each per-model venv.
    func checkInstalledModels() async -> [String: Bool] {
        var results: [String: Bool] = [:]
        for engine in TTSEngineKind.allCases where engine.isLocalModel {
            let python = pythonPath(for: engine)
            guard isVenvReady(for: engine) else {
                results[engine.pythonModelID] = false
                continue
            }
            do {
                let output = try await run(python, args: [scriptPath, "--check", engine.pythonModelID],
                                           forEngine: engine)
                results[engine.pythonModelID] = output.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            } catch {
                results[engine.pythonModelID] = false
            }
        }
        return results
    }

    // MARK: - Model File Downloads

    /// URLs for model files that need to be downloaded per engine.
    private static let modelFileURLs: [TTSEngineKind: [(url: String, filename: String)]] = [
        .kokoro: [
            (
                // The v1.1 release re-exports the model with phoneme durations
                // (same voice weights), which gives exact word timings for highlighting.
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.1/kokoro-v1.0.onnx",
                filename: "kokoro-v1.0-timed.onnx"
            ),
            (
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin",
                filename: "voices-v1.0.bin"
            ),
        ],
    ]

    /// Download any model-specific files that haven't been fetched yet.
    private func downloadModelFiles(for engine: TTSEngineKind) async throws {
        guard let files = Self.modelFileURLs[engine] else { return }

        // Ensure models directory exists
        try FileManager.default.createDirectory(
            at: modelsDir, withIntermediateDirectories: true
        )

        for file in files {
            let dest = modelsDir.appendingPathComponent(file.filename)
            if FileManager.default.fileExists(atPath: dest.path) {
                appendLog("Model file \(file.filename) already exists, skipping download.")
                continue
            }

            guard let url = URL(string: file.url) else { continue }

            appendLog("Downloading \(file.filename)...")
            status = .installing("Downloading \(file.filename)")

            let (tempURL, response) = try await URLSession.shared.download(from: url)

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                let msg = "Failed to download \(file.filename): HTTP \(httpResponse.statusCode)"
                appendLog(msg)
                throw PythonEnvError.processFailed(msg)
            }

            try FileManager.default.moveItem(at: tempURL, to: dest)
            appendLog("\(file.filename) downloaded successfully.")
        }

        // Remove files that newer downloads replaced, once their replacement exists.
        for (obsolete, replacement) in Self.replacedModelFiles {
            let old = modelsDir.appendingPathComponent(obsolete)
            let new = modelsDir.appendingPathComponent(replacement)
            if FileManager.default.fileExists(atPath: old.path),
               FileManager.default.fileExists(atPath: new.path) {
                try? FileManager.default.removeItem(at: old)
                appendLog("Removed \(obsolete) (replaced by \(replacement)).")
            }
        }
    }

    /// Old model files and the files that replace them.
    private static let replacedModelFiles: [(String, String)] = [
        ("kokoro-v1.0.onnx", "kokoro-v1.0-timed.onnx"),
    ]

    // MARK: - Process Runner

    /// Runs a process to completion and returns its stdout.
    ///
    /// With `terminateOnCancel`, cancelling the calling task terminates the
    /// process (used for generation, so Stop really stops it). Installs leave it
    /// off: an interrupted install is wasted work, and it finishes in the background.
    @discardableResult
    func run(_ executable: String, args: [String], stdin: String? = nil,
             forEngine engine: TTSEngineKind? = nil,
             terminateOnCancel: Bool = false) async throws -> String {
        if terminateOnCancel {
            try Task.checkCancellation()
        }
        let process = Process()
        let handle = ProcessHandle(process)
        return try await withTaskCancellationHandler {
            try await runProcess(process, handle: handle, executable: executable,
                                 args: args, stdin: stdin, forEngine: engine)
        } onCancel: {
            if terminateOnCancel {
                handle.terminate()
            }
        }
    }

    private func runProcess(_ process: Process, handle: ProcessHandle, executable: String,
                            args: [String], stdin: String?,
                            forEngine engine: TTSEngineKind?) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args

            process.environment = processEnvironment(for: engine)

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            // Stream stderr line-by-line into the log as it arrives.
            // nonisolated(unsafe) silences Swift 6 concurrency warnings —
            // access is serialised by the readabilityHandler / terminationHandler
            // lifecycle (handler is nil'd before the termination handler reads).
            nonisolated(unsafe) var stderrAccumulator = ""
            stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                stderrAccumulator += chunk
                DispatchQueue.main.async {
                    self?.appendLog(chunk, timestamped: false)
                }
            }

            if let input = stdin {
                let stdinPipe = Pipe()
                process.standardInput = stdinPipe
                stdinPipe.fileHandleForWriting.write(input.data(using: .utf8) ?? Data())
                stdinPipe.fileHandleForWriting.closeFile()
            }

            process.terminationHandler = { [weak self] _ in
                // Stop streaming handler before final read
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""

                // Pick up any remaining stderr not yet delivered
                let remainingData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                if let remaining = String(data: remainingData, encoding: .utf8), !remaining.isEmpty {
                    stderrAccumulator += remaining
                    DispatchQueue.main.async { self?.appendLog(remaining, timestamped: false) }
                }

                let stderr = stderrAccumulator

                if process.terminationStatus != 0 {
                    let code = process.terminationStatus
                    if !output.isEmpty {
                        DispatchQueue.main.async {
                            self?.appendLog("stdout: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
                        }
                    }
                    DispatchQueue.main.async {
                        self?.appendLog("Process exited with code \(code)")
                    }

                    let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: PythonEnvError.processFailed(
                        msg.isEmpty ? "Process exited with code \(code)" : msg
                    ))
                } else {
                    continuation.resume(returning: output)
                }
            }

            do {
                try process.run()
                handle.didLaunch()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Logging

    func appendLog(_ text: String, timestamped: Bool = true) {
        let line = timestamped
            ? "[\(Self.timeFormatter.string(from: Date()))] \(text)\n"
            : text
        Task { @MainActor in
            installLog += line
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// Lets a task-cancellation handler (which may run on any thread) terminate a process.
final class ProcessHandle: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var cancelled = false

    init(_ process: Process) {
        self.process = process
    }

    func terminate() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if process.isRunning {
            process.terminate()
        }
    }

    /// Call right after launching: terminates at once if cancelled before launch.
    func didLaunch() {
        lock.lock()
        defer { lock.unlock() }
        if cancelled && process.isRunning {
            process.terminate()
        }
    }
}

enum PythonEnvError: LocalizedError {
    case venvCreationFailed(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .venvCreationFailed(let msg): return "Venv creation failed: \(msg)"
        case .processFailed(let msg): return msg
        }
    }
}
