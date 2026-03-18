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

    /// Path to the generated tts_generate.py script in app support.
    var scriptPath: String {
        appSupportDir.appendingPathComponent("tts_generate.py").path
    }

    // MARK: - Setup

    private init() {
        if isVenvReady {
            status = .ready
        }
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

    /// Ensure the venv exists. Creates it if needed.
    func ensureVenv() async throws {
        // Always (re-)write the inference script so updates propagate
        try writeScript()

        if isVenvReady {
            status = .ready
            return
        }

        status = .creatingVenv
        appendLog("Creating Python virtual environment at \(venvDir.path)...")

        // Create app support directory and write the inference script
        try FileManager.default.createDirectory(
            at: appSupportDir, withIntermediateDirectories: true
        )
        try writeScript()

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
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx",
                filename: "kokoro-v1.0.onnx"
            ),
            (
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin",
                filename: "voices-v1.0.bin"
            ),
        ],
        .piper: [
            (
                url: "https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium/en_US-lessac-medium.onnx?download=true",
                filename: "en_US-lessac-medium.onnx"
            ),
            (
                url: "https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium/en_US-lessac-medium.onnx.json?download=true",
                filename: "en_US-lessac-medium.onnx.json"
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

            // Stream stderr line-by-line into the log as it arrives
            var stderrAccumulator = ""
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

    // MARK: - Embedded Python Script

    /// The TTS inference script, written to app support at runtime.
    // swiftlint:disable:next line_length
    static let embeddedScript = """
    #!/usr/bin/env python3
    import json, sys, os, tempfile, importlib

    def check_available():
        available = {}
        models = {
            "kokoro": "kokoro_onnx",
            "piper": "piper",
            "bark": "bark",
            "f5tts": "f5_tts_mlx",
            "outetts": "outetts",
            "cosyvoice": "cosyvoice",
            "melo": "melotts",
        }
        for name, module in models.items():
            try:
                importlib.import_module(module.split(".")[0])
                available[name] = True
            except ImportError:
                available[name] = False
        print(json.dumps(available))
        sys.exit(0)

    def generate_kokoro(text, output, speed, voice, models_dir=""):
        from kokoro_onnx import Kokoro
        import soundfile as sf
        import numpy as np
        model_path = os.path.join(models_dir, "kokoro-v1.0.onnx") if models_dir else "kokoro-v1.0.onnx"
        voices_path = os.path.join(models_dir, "voices-v1.0.bin") if models_dir else "voices-v1.0.bin"
        kokoro = Kokoro(model_path, voices_path)
        voice_name = voice if voice != "default" else "af_bella"
        samples, sample_rate = kokoro.create(text, voice=voice_name, speed=speed)
        sf.write(output, samples, sample_rate)

    def generate_piper(text, output, speed, voice, models_dir=""):
        import wave
        from piper import PiperVoice
        voice_name = voice if voice != "default" else "en_US-lessac-medium"
        model_path = os.path.join(models_dir, voice_name + ".onnx") if models_dir else voice_name
        piper_voice = PiperVoice.load(model_path)
        with wave.open(output, "wb") as wav_file:
            wav_file.setnchannels(1)
            wav_file.setsampwidth(2)
            wav_file.setframerate(piper_voice.config.sample_rate)
            for audio_bytes in piper_voice.synthesize_stream_raw(text, length_scale=1.0 / max(speed, 0.1)):
                wav_file.writeframes(audio_bytes)

    def generate_bark(text, output, speed, voice, models_dir=""):
        from bark import SAMPLE_RATE, generate_audio, preload_models
        from scipy.io.wavfile import write as write_wav
        import numpy as np
        preload_models()
        speaker = voice if voice != "default" else "v2/en_speaker_6"
        audio_array = generate_audio(text, history_prompt=speaker)
        audio_array = np.int16(audio_array * 32767)
        write_wav(output, SAMPLE_RATE, audio_array)

    def generate_f5tts(text, output, speed, voice, models_dir=""):
        from f5_tts_mlx.generate import generate as f5_generate
        f5_generate(generation_text=text, output_path=output, speed=speed)

    def generate_outetts(text, output, speed, voice, models_dir=""):
        import outetts
        interface = outetts.InterfaceGGUF(model_version="0.3", backend="llama-cpp-python")
        speaker = interface.load_default_speaker(name="en_male_1" if voice == "default" else voice)
        gen = interface.generate(text=text, speaker=speaker, temperature=0.1, max_length=4096)
        gen.save(output)

    def generate_cosyvoice(text, output, speed, voice, models_dir=""):
        from cosyvoice import CosyVoice
        import torchaudio
        model = CosyVoice("CosyVoice-300M-SFT")
        speech_type = voice if voice != "default" else "English Female"
        result = model.inference_sft(text, speech_type)
        torchaudio.save(output, result["tts_speech"], 22050)

    def generate_melo(text, output, speed, voice, models_dir=""):
        from melotts.api import TTS as MeloTTS
        model = MeloTTS(language="EN")
        speaker_ids = model.hps.data.spk2id
        speaker = list(speaker_ids.keys())[0] if voice == "default" else voice
        model.tts_to_file(text, speaker_ids[speaker], output, speed=speed)

    GENERATORS = {
        "kokoro": generate_kokoro,
        "piper": generate_piper,
        "bark": generate_bark,
        "f5tts": generate_f5tts,
        "outetts": generate_outetts,
        "cosyvoice": generate_cosyvoice,
        "melo": generate_melo,
    }

    def main():
        if len(sys.argv) > 1 and sys.argv[1] == "--check":
            check_available()
            return
        try:
            request = json.loads(sys.stdin.read())
        except json.JSONDecodeError as e:
            print(f"ERROR: Invalid JSON input: {e}", file=sys.stdout)
            sys.exit(1)
        text = request.get("text", "")
        model = request.get("model", "kokoro")
        speed = request.get("speed", 1.0)
        voice = request.get("voice", "default")
        output = request.get("output", "")
        models_dir = request.get("models_dir", "")
        if not text:
            print("ERROR: No text provided")
            sys.exit(1)
        if not output:
            fd, output = tempfile.mkstemp(suffix=".wav", prefix="speaktext_")
            os.close(fd)
        if model not in GENERATORS:
            print(f"ERROR: Unknown model '{model}'. Available: {list(GENERATORS.keys())}")
            sys.exit(1)
        try:
            GENERATORS[model](text, output, speed, voice, models_dir=models_dir)
            print(output)
        except ImportError as e:
            print(f"ERROR: Model '{model}' not installed. {e}")
            sys.exit(1)
        except Exception as e:
            print(f"ERROR: Generation failed: {e}")
            sys.exit(1)

    if __name__ == "__main__":
        main()
    """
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
