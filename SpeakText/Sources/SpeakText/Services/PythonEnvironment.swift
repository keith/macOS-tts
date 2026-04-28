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

    /// ~/Library/Application Support/SpeakText/venv/<engine>/
    func venvDir(for engine: TTSEngineKind) -> URL {
        appSupportDir.appendingPathComponent("venvs", isDirectory: true)
            .appendingPathComponent(engine.pythonModelID, isDirectory: true)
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

    /// Path to the generated tts_generate.py script in app support.
    var scriptPath: String {
        appSupportDir.appendingPathComponent("tts_generate.py").path
    }

    /// ~/Library/Application Support/SpeakText/models/
    var modelsDir: URL { appSupportDir.appendingPathComponent("models", isDirectory: true) }

    // MARK: - Setup

    private init() {}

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

    /// Install packages for a specific engine into its dedicated venv.
    func installPackages(for engine: TTSEngineKind) async throws {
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

        status = .ready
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
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx",
                filename: "kokoro-v1.0.onnx"
            ),
            (
                url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin",
                filename: "voices-v1.0.bin"
            ),
        ],
        .vibevoice: [
            (
                url: "https://raw.githubusercontent.com/vibevoice-community/VibeVoice/main/demo/voices/en-Alice_woman.wav",
                filename: "vibevoice_en-Alice_woman.wav"
            ),
            (
                url: "https://raw.githubusercontent.com/vibevoice-community/VibeVoice/main/demo/voices/en-Carter_man.wav",
                filename: "vibevoice_en-Carter_man.wav"
            ),
            (
                url: "https://raw.githubusercontent.com/vibevoice-community/VibeVoice/main/demo/voices/en-Frank_man.wav",
                filename: "vibevoice_en-Frank_man.wav"
            ),
            (
                url: "https://raw.githubusercontent.com/vibevoice-community/VibeVoice/main/demo/voices/en-Maya_woman.wav",
                filename: "vibevoice_en-Maya_woman.wav"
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
    func run(_ executable: String, args: [String], stdin: String? = nil,
             forEngine engine: TTSEngineKind? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args

            // Clean environment — don't inherit user's PYTHONPATH etc.
            var env = ProcessInfo.processInfo.environment
            let venv = engine.map { venvDir(for: $0) }
            if let venv {
                env["VIRTUAL_ENV"] = venv.path
                let venvBin = venv.appendingPathComponent("bin").path
                env["PATH"] = "\(venvBin):\(env["PATH"] ?? "/usr/bin")"
            }
            env.removeValue(forKey: "PYTHONPATH")
            env.removeValue(forKey: "PYTHONHOME")
            process.environment = env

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
    import json, sys, os, tempfile, importlib, traceback

    def check_available(model_name=None):
        models = {
            "kokoro": "kokoro_onnx",
            "dia": "dia",
            "bark": "bark",
            "f5tts": "f5_tts_mlx",
            "outetts": "outetts",
            "chatterbox": "chatterbox",
            "melo": "melotts",
            "kittentts": "kittentts",
            "vibevoice": "vibevoice",
        }
        if model_name:
            module = models.get(model_name, model_name)
            try:
                importlib.import_module(module.split(".")[0])
                print("true")
            except ImportError:
                print("false")
        else:
            available = {}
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

    def generate_dia(text, output, speed, voice, models_dir=""):
        from dia.model import Dia
        import soundfile as sf
        model = Dia.from_pretrained("nari-labs/Dia-1.6B", compute_dtype="float32")
        if voice == "default" or voice == "dialogue":
            if "[S1]" not in text and "[S2]" not in text:
                text = "[S1] " + text
        elif voice == "single":
            if "[S1]" not in text:
                text = "[S1] " + text
        audio = model.generate(text)
        sf.write(output, audio, 44100)

    def generate_bark(text, output, speed, voice, models_dir=""):
        os.environ["SUNO_ENABLE_MPS"] = "True"
        os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        import torch, numpy
        torch.serialization.add_safe_globals([numpy.core.multiarray.scalar, numpy.dtype])
        from bark import SAMPLE_RATE, generate_audio, preload_models
        from scipy.io.wavfile import write as write_wav
        import numpy as np
        preload_models()
        speaker = voice if voice != "default" else "v2/en_speaker_6"
        audio_array = generate_audio(text, history_prompt=speaker)
        audio_array = np.int16(audio_array * 32767)
        write_wav(output, SAMPLE_RATE, audio_array)

    def generate_f5tts(text, output, speed, voice, models_dir=""):
        import sys as _sys, contextlib, io
        from f5_tts_mlx.generate import generate as f5_generate
        # f5-tts-mlx prints progress to stdout which corrupts the output
        # path that the Swift host reads. Redirect stdout -> stderr while
        # the library runs.
        old_stdout = _sys.stdout
        _sys.stdout = _sys.stderr
        try:
            f5_generate(generation_text=text, output_path=output, speed=speed)
        finally:
            _sys.stdout = old_stdout

    def generate_outetts(text, output, speed, voice, models_dir=""):
        import outetts
        interface = outetts.InterfaceGGUF(model_version="0.3", backend="llama-cpp-python")
        speaker = interface.load_default_speaker(name="en_male_1" if voice == "default" else voice)
        gen = interface.generate(text=text, speaker=speaker, temperature=0.1, max_length=4096)
        gen.save(output)

    def generate_melo(text, output, speed, voice, models_dir=""):
        from melotts.api import TTS as MeloTTS
        model = MeloTTS(language="EN")
        speaker_ids = model.hps.data.spk2id
        speaker = list(speaker_ids.keys())[0] if voice == "default" else voice
        model.tts_to_file(text, speaker_ids[speaker], output, speed=speed)

    def generate_chatterbox(text, output, speed, voice, models_dir=""):
        import sys as _sys
        def _log(msg):
            print(msg, file=_sys.stderr, flush=True)
        _log("[Chatterbox] Importing torch...")
        import torch
        _log("[Chatterbox] Importing torchaudio...")
        import torchaudio as ta
        # perth watermarker doesn't load on macOS arm64 — its native
        # component isn't available, so PerthImplicitWatermarker is None.
        # Patch it with DummyWatermarker (a no-op) before chatterbox imports it.
        _log("[Chatterbox] Initialising perth watermarker...")
        import sys as _s
        for key in [k for k in _s.modules if k == "perth" or k.startswith("perth.")]:
            del _s.modules[key]
        import perth
        if perth.PerthImplicitWatermarker is None:
            _log("[Chatterbox] PerthImplicitWatermarker unavailable, using DummyWatermarker (no audio watermark)")
            perth.PerthImplicitWatermarker = perth.DummyWatermarker
        _log("[Chatterbox] Importing ChatterboxTTS...")
        from chatterbox.tts import ChatterboxTTS
        device = "mps" if torch.backends.mps.is_available() else "cpu"
        _log(f"[Chatterbox] Using device: {device}")
        _log("[Chatterbox] Loading model weights (this may take a moment on first run)...")
        model = ChatterboxTTS.from_pretrained(device=device)
        _log(f"[Chatterbox] Model loaded. Generating speech ({len(text)} chars, exaggeration={speed:.2f})...")
        exaggeration = speed  # repurpose speed slider as expressiveness
        wav = model.generate(text, exaggeration=exaggeration)
        _log(f"[Chatterbox] Saving audio to {output}...")
        ta.save(output, wav, model.sr)
        _log("[Chatterbox] Done.")

    def generate_kittentts(text, output, speed, voice, models_dir=""):
        import sys as _sys
        from kittentts import KittenTTS
        model = KittenTTS("KittenML/kitten-tts-mini-0.8")
        voice = voice if voice and voice != "default" else "expr-voice-5-f"
        old_stdout = _sys.stdout
        _sys.stdout = _sys.stderr
        try:
            model.generate_to_file(text, output, voice=voice, speed=speed)
        finally:
            _sys.stdout = old_stdout

    def generate_vibevoice(text, output, speed, voice, models_dir=""):
        import sys as _sys
        def _log(msg):
            print(msg, file=_sys.stderr, flush=True)
        _log("[VibeVoice] Importing torch...")
        import torch
        _log("[VibeVoice] Importing model classes...")
        from vibevoice.modular.modeling_vibevoice_inference import VibeVoiceForConditionalGenerationInference
        from vibevoice.processor.vibevoice_processor import VibeVoiceProcessor
        model_name = "microsoft/VibeVoice-1.5B"
        device = "mps" if torch.backends.mps.is_available() else "cpu"
        _log(f"[VibeVoice] Using device: {device}")
        old_stdout = _sys.stdout
        _sys.stdout = _sys.stderr
        try:
            processor = VibeVoiceProcessor.from_pretrained(model_name)
            _log("[VibeVoice] Loading model (this may take a moment on first run)...")
            model = VibeVoiceForConditionalGenerationInference.from_pretrained(
                model_name, torch_dtype=torch.float32,
                attn_implementation="sdpa", device_map=None,
            )
            model.to(device)
            model.eval()
            model.set_ddpm_inference_steps(num_steps=10)
            script = "Speaker 1: " + text
            voice_map = {
                "Alice": "vibevoice_en-Alice_woman.wav",
                "Carter": "vibevoice_en-Carter_man.wav",
                "Frank": "vibevoice_en-Frank_man.wav",
                "Maya": "vibevoice_en-Maya_woman.wav",
            }
            voice_name = voice if voice and voice != "default" else "Alice"
            voice_file = voice_map.get(voice_name, voice_map["Alice"])
            voice_path = os.path.join(models_dir, voice_file) if models_dir else voice_file
            inputs = processor(
                text=[script], voice_samples=[[voice_path]],
                padding=True, return_tensors="pt", return_attention_mask=True,
            )
            for k, v in inputs.items():
                if torch.is_tensor(v):
                    inputs[k] = v.to(device)
            _log("[VibeVoice] Generating speech...")
            outputs = model.generate(
                **inputs, max_new_tokens=None, cfg_scale=1.3,
                tokenizer=processor.tokenizer,
                generation_config={"do_sample": False},
                verbose=False, is_prefill=True,
            )
            processor.save_audio(outputs.speech_outputs[0], output_path=output)
            _log("[VibeVoice] Done.")
        finally:
            _sys.stdout = old_stdout

    GENERATORS = {
        "kokoro": generate_kokoro,
        "dia": generate_dia,
        "bark": generate_bark,
        "f5tts": generate_f5tts,
        "outetts": generate_outetts,
        "chatterbox": generate_chatterbox,
        "melo": generate_melo,
        "kittentts": generate_kittentts,
        "vibevoice": generate_vibevoice,
    }

    def main():
        if len(sys.argv) > 1 and sys.argv[1] == "--check":
            model_name = sys.argv[2] if len(sys.argv) > 2 else None
            check_available(model_name)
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
            traceback.print_exc(file=sys.stderr)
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
