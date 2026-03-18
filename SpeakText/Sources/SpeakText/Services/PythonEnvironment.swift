import Foundation

/// Manages a dedicated Python virtual environment for local TTS models.
/// Uses vendored `uv` (bundled in the .app) to create venvs and install packages.
/// Venv lives at ~/Library/Application Support/SpeakText/venv/
@Observable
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

    /// ~/Library/Application Support/SpeakText/venv/
    var venvDir: URL { appSupportDir.appendingPathComponent("venv", isDirectory: true) }

    /// ~/Library/Application Support/SpeakText/models/
    var modelsDir: URL { appSupportDir.appendingPathComponent("models", isDirectory: true) }

    /// Python executable inside the venv.
    var pythonPath: String { venvDir.appendingPathComponent("bin/python3").path }

    /// Whether the venv exists and has a working Python.
    var isVenvReady: Bool {
        FileManager.default.fileExists(atPath: pythonPath)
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

    /// Path to the bundled tts_generate.py script.
    var scriptPath: String {
        let candidates: [String] = [
            // Inside .app bundle
            Bundle.main.resourceURL?.appendingPathComponent("Scripts/tts_generate.py").path,
            // Dev: next to executable
            Bundle.main.executableURL?
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/tts_generate.py").path,
            // SPM dev layout
            Bundle.main.executableURL?
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/tts_generate.py").path,
        ].compactMap { $0 }

        return candidates.first { FileManager.default.fileExists(atPath: $0) }
            ?? "Scripts/tts_generate.py"
    }

    // MARK: - Setup

    private init() {
        if isVenvReady {
            status = .ready
        }
    }

    /// Ensure the venv exists. Creates it if needed.
    func ensureVenv() async throws {
        if isVenvReady {
            status = .ready
            return
        }

        status = .creatingVenv
        appendLog("Creating Python virtual environment at \(venvDir.path)...")

        // Create app support directory
        try FileManager.default.createDirectory(
            at: appSupportDir, withIntermediateDirectories: true
        )

        // Create venv with uv
        try await run(uvPath, args: ["venv", "--python", "3.11", venvDir.path])
        appendLog("Virtual environment created.")

        guard isVenvReady else {
            let msg = "Failed to create venv — python3 not found at \(pythonPath)"
            status = .error(msg)
            throw PythonEnvError.venvCreationFailed(msg)
        }

        status = .ready
    }

    /// Install packages for a specific engine into the venv.
    func installPackages(for engine: TTSEngineKind) async throws {
        guard engine.isLocalModel else { return }

        try await ensureVenv()

        let packages = engine.pipPackages
        guard !packages.isEmpty else { return }

        status = .installing(engine.displayName)
        appendLog("Installing \(engine.displayName) packages: \(packages.joined(separator: ", "))...")

        // uv pip install --python <venv-python> <packages...>
        try await run(
            uvPath,
            args: ["pip", "install", "--python", pythonPath] + packages
        )

        appendLog("\(engine.displayName) installed successfully.")

        // Download model-specific files (e.g. voices.bin for Kokoro)
        try await downloadModelFiles(for: engine)

        status = .ready
    }

    /// Check which models have their packages installed in the venv.
    func checkInstalledModels() async -> [String: Bool] {
        guard isVenvReady else { return [:] }

        // Run the check script with our venv python
        do {
            let output = try await run(pythonPath, args: [scriptPath, "--check"])
            if let data = output.data(using: .utf8),
               let dict = try JSONSerialization.jsonObject(with: data) as? [String: Bool] {
                return dict
            }
        } catch {
            appendLog("Check failed: \(error.localizedDescription)")
        }
        return [:]
    }

    // MARK: - Model File Downloads

    /// URLs for model files that need to be downloaded per engine.
    private static let modelFileURLs: [TTSEngineKind: [(url: String, filename: String)]] = [
        .kokoro: [
            (
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v0_19.onnx",
                filename: "kokoro-v0_19.onnx"
            ),
            (
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin",
                filename: "voices.bin"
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
    }

    // MARK: - Process Runner

    @discardableResult
    func run(_ executable: String, args: [String], stdin: String? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args

            // Clean environment — don't inherit user's PYTHONPATH etc.
            var env = ProcessInfo.processInfo.environment
            env["VIRTUAL_ENV"] = venvDir.path
            env.removeValue(forKey: "PYTHONPATH")
            env.removeValue(forKey: "PYTHONHOME")
            // Prepend venv bin to PATH
            let venvBin = venvDir.appendingPathComponent("bin").path
            env["PATH"] = "\(venvBin):\(env["PATH"] ?? "/usr/bin")"
            process.environment = env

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

            process.terminationHandler = { [weak self] _ in
                let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderr = String(data: stderrData, encoding: .utf8) ?? ""

                if process.terminationStatus != 0 {
                    let code = process.terminationStatus
                    var logLines = "Process exited with code \(code)"
                    if !stderr.isEmpty {
                        logLines += "\nstderr: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
                    }
                    if !output.isEmpty {
                        logLines += "\nstdout: \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
                    }
                    DispatchQueue.main.async { self?.appendLog(logLines) }

                    let msg = stderr.isEmpty
                        ? "Process exited with code \(code)"
                        : stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: PythonEnvError.processFailed(msg))
                } else {
                    if !stderr.isEmpty {
                        DispatchQueue.main.async { self?.appendLog(stderr) }
                    }
                    continuation.resume(returning: output)
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Logging

    private func appendLog(_ text: String) {
        let line = "[\(Self.timeFormatter.string(from: Date()))] \(text)\n"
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
