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
        // Pre-computed voice prompts for VibeVoice-Realtime-0.5B (pinned to the same
        // commit as the vibevoice package in TTSProvider.pipPackages).
        .vibevoice: [
            "en-Carter_man", "en-Davis_man", "en-Emma_woman", "en-Frank_man",
            "en-Grace_woman", "en-Mike_man", "in-Samuel_man",
        ].map { name in
            (
                url: "https://raw.githubusercontent.com/microsoft/VibeVoice/16fb2cb1217c9934a886e1948ffb06120caa2df5/demo/voices/streaming_model/\(name).pt",
                filename: "vibevoice_rt_\(name).pt"
            )
        },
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

    // MARK: - Embedded Python Script

    /// The TTS inference script, written to app support at runtime.
    // swiftlint:disable:next line_length
    static let embeddedScript = """
    #!/usr/bin/env python3
    import json, sys, os, tempfile, importlib, traceback, contextlib

    def _log(msg):
        print(msg, file=sys.stderr, flush=True)

    def _quiet_stdout():
        # The Swift host reads the output path from stdout, so anything a
        # library prints there would corrupt it. Send it to stderr instead.
        return contextlib.redirect_stdout(sys.stderr)

    def _pick_voice(voice, choices, fallback):
        if voice and voice != "default" and voice in choices:
            return voice
        if voice and voice != "default":
            _log(f"Voice '{voice}' is not available for this model, using '{fallback}'")
        return fallback

    def _write_wav(output, samples, sample_rate):
        import numpy as np
        from scipy.io.wavfile import write as write_wav
        audio = np.clip(np.asarray(samples, dtype=np.float32).reshape(-1), -1.0, 1.0)
        write_wav(output, int(sample_rate), (audio * 32767).astype(np.int16))

    # ---- Word timings (for highlighting the word being spoken) ----------------
    #
    # Written next to the audio as <output>.words.json: a list of
    # {"loc", "len", "start", "end"} with loc/len in UTF-16 units (NSRange) of the
    # request text and start/end in seconds. Kokoro reports exact timings; for
    # other engines they are estimated from the text and the audio's pauses.

    _WT_CLOSERS = ")]}'" + chr(34) + "”’»"
    _WT_PUNCT = set(".,!?;:—…()“”'" + chr(34))
    _WT_PAUSE = {0: 0.0, 1: 1.0, 2: 2.0}  # in syllable units; tuned on real audio

    def _wt_spans(text):
        spans, i, n = [], 0, len(text)
        while i < n:
            if text[i].isspace():
                i += 1
                continue
            j = i
            while j < n and not text[j].isspace():
                j += 1
            spans.append((i, j))
            i = j
        return spans

    def _wt_spoken_words(text):
        # Tokens that are spoken: skip tags like [laugh], <sigh>, [S1] and bare punctuation.
        out = []
        for a, b in _wt_spans(text):
            tok = text[a:b]
            if (tok[:1] == "[" and tok[-1:] == "]") or (tok[:1] == "<" and tok[-1:] == ">"):
                continue
            if any(c.isalnum() for c in tok):
                out.append((a, b))
        return out

    def _wt_syllables(tok):
        w = "".join(c for c in tok.lower() if c.isalpha())
        n, prev = 0, False
        for c in w:
            v = c in "aeiouy"
            if v and not prev:
                n += 1
            prev = v
        if w.endswith("e") and n > 1 and not w.endswith(("le", "ee")):
            n -= 1
        return max(1, n) if w else 0

    def _wt_weight(tok):
        return 0.5 + _wt_syllables(tok) + 1.2 * sum(c.isdigit() for c in tok)

    def _wt_break(text, tok, end):
        core = tok.rstrip(_WT_CLOSERS)
        if chr(10) in text[end:end + 3] or core[-1:] in ".!?":
            return 2
        if core[-1:] in ",;:—–" or tok in ("-", "--"):
            return 1
        return 0

    def _wt_load_mono(path):
        import wave
        import numpy as np
        try:
            with wave.open(path, "rb") as w:
                sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
                raw = w.readframes(w.getnframes())
            if sw == 2:
                a = np.frombuffer(raw, "<i2").astype(np.float32) / 32768.0
            elif sw == 4:
                a = np.frombuffer(raw, "<i4").astype(np.float32) / 2147483648.0
            elif sw == 1:
                a = (np.frombuffer(raw, np.uint8).astype(np.float32) - 128.0) / 128.0
            else:
                return None, 0
            if ch > 1:
                a = a.reshape(-1, ch).mean(axis=1)
            return a, sr
        except Exception:
            try:
                import soundfile as sf
                a, sr = sf.read(path, dtype="float32", always_2d=True)
                return a.mean(axis=1), sr
            except Exception:
                return None, 0

    def _wt_speech_and_pauses(audio, sr):
        # Start/end of speech and the silent gaps inside it, from a 10 ms RMS envelope.
        import numpy as np
        hop = max(1, int(sr * 0.01))
        n = len(audio) // hop
        if n < 3:
            return 0.0, len(audio) / sr, []
        rms = np.sqrt((audio[: n * hop].reshape(n, hop).astype(np.float64) ** 2).mean(axis=1))
        loud = np.percentile(rms, 95)
        if loud <= 0:
            return 0.0, len(audio) / sr, []
        voiced = rms > loud * (10 ** (-35 / 20))
        idx = np.nonzero(voiced)[0]
        if len(idx) == 0:
            return 0.0, len(audio) / sr, []
        first, last = int(idx[0]), int(idx[-1]) + 1
        pauses, run = [], None
        for f in range(first, last):
            if not voiced[f]:
                if run is None:
                    run = f
            elif run is not None:
                if f - run >= 8:
                    pauses.append((run * 0.01, f * 0.01))
                run = None
        return first * 0.01, last * 0.01, pauses

    def _wt_estimate(text, audio_path):
        # Weight words by syllables, then anchor sentence/clause breaks to real
        # pauses in the audio so the estimate does not drift on long text.
        audio, sr = _wt_load_mono(audio_path)
        if audio is None or not sr:
            return []
        start, end, pauses = _wt_speech_and_pauses(audio, sr)
        words = []
        for a, b in _wt_spoken_words(text):
            tok = text[a:b]
            words.append({"a": a, "b": b, "w": _wt_weight(tok), "brk": _wt_break(text, tok, b)})
        if not words:
            return []
        words[-1]["brk"] = 0

        def span(i, j):
            return sum(w["w"] for w in words[i:j + 1]) + sum(_WT_PAUSE[w["brk"]] for w in words[i:j])

        def place(i, j, t0, t1):
            total = span(i, j)
            r = (t1 - t0) / total if total > 0 else 0.0
            t = t0
            for k in range(i, j + 1):
                words[k]["s"] = t
                t += words[k]["w"] * r
                words[k]["e"] = t
                if k < j:
                    t += _WT_PAUSE[words[k]["brk"]] * r

        cur_i, cur_t, used = 0, start, 0
        for k in range(len(words) - 1):
            w = words[k]
            if k < cur_i or not w["brk"]:
                continue
            remaining = span(cur_i, len(words) - 1)
            rate = (end - cur_t) / remaining if remaining > 0 else 0.0
            expected = cur_t + rate * span(cur_i, k)
            seg = expected - cur_t
            tol = max(0.3, 0.35 * seg) if w["brk"] == 2 else max(0.2, 0.25 * seg)
            best = None
            for p in range(used, len(pauses)):
                ps, pe = pauses[p]
                if ps <= cur_t + 0.05:
                    continue
                if ps > expected + tol:
                    break
                d = abs(ps - expected)
                if d <= tol and (best is None or d < best[0]):
                    best = (d, p)
            if best is not None:
                ps, pe = pauses[best[1]]
                place(cur_i, k, cur_t, ps)
                cur_i, cur_t, used = k + 1, pe, best[1] + 1
        place(cur_i, len(words) - 1, cur_t, end)
        return [(w["a"], w["b"], w["s"], w["e"]) for w in words]

    def _wt_kokoro(text, tokenizer, timings, lang="en-us"):
        # Kokoro reports a duration per phoneme. Group phonemes into spoken words
        # (split at spaces), then map them back to the text's words. Numbers and
        # symbols can expand to several spoken words ("2026" -> four), so those
        # tokens are phonemized on their own to count them.
        groups, cur = [], []
        for t in timings:
            if t.phoneme == " ":
                if cur:
                    groups.append((cur[0].start, cur[-1].end))
                    cur = []
            elif t.phoneme not in _WT_PUNCT:
                cur.append(t)
        if cur:
            groups.append((cur[0].start, cur[-1].end))
        # Every token counts, since Kokoro also reads emoji ("waving hand") and
        # tags like [laugh]; tokens it doesn't speak (e.g. a dash) count 0.
        words, counts = [], []
        for a, b in _wt_spans(text):
            core = text[a:b].strip(".,!?;:—…()“”'’" + chr(34))
            if core and core.replace("'", "").replace("’", "").isalpha():
                n = 1
            else:
                ph = tokenizer.phonemize(text[a:b], lang)
                n = sum(1 for g in ph.split() if any(c not in _WT_PUNCT for c in g))
            if n:
                words.append((a, b))
                counts.append(n)
        if not groups or not words:
            return []
        n_groups, n_text = len(groups), sum(counts)
        if n_groups != n_text:
            _log(f"[timings] Kokoro word mapping approximate ({n_groups} spoken vs {n_text} expected)")
        out, gi = [], 0
        for (a, b), n in zip(words, counts):
            if n_groups == n_text:
                lo, hi = gi, gi + n
            else:
                lo = round(gi * n_groups / n_text)
                hi = max(lo + 1, round((gi + n) * n_groups / n_text))
            gi += n
            lo, hi = min(lo, n_groups - 1), min(hi, n_groups)
            out.append((a, b, groups[lo][0], groups[hi - 1][1]))
        return out

    def _wt_write(text, output, spans):
        def u16(i):
            return len(text[:i].encode("utf-16-le")) // 2
        data = [
            {"loc": u16(a), "len": u16(b) - u16(a), "start": round(s, 3), "end": round(e, 3)}
            for (a, b, s, e) in spans
        ]
        with open(output + ".words.json", "w") as f:
            json.dump(data, f)

    def check_available(model_name=None):
        models = {
            "supertonic": "supertonic",
            "voxcpm2": "mlx_audio",
            "voxtral": "mlx_audio",
            "kokoro": "kokoro_onnx",
            "qwen3tts": "mlx_audio",
            "pockettts": "pocket_tts",
            "dia": "dia",
            "bark": "bark",
            "f5tts": "f5_tts_mlx",
            "outetts": "outetts",
            "chatterbox": "chatterbox",
            "melo": "melotts",
            "kittentts": "kittenml",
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

    def generate_kokoro(text, output, speed, voice, models_dir="", **_):
        from kokoro_onnx import Kokoro
        import soundfile as sf
        import numpy as np
        # The "-timed" export (kokoro-onnx model-files-v1.1) reports phoneme
        # durations, which give exact word timings for highlighting.
        model_path = os.path.join(models_dir, "kokoro-v1.0-timed.onnx") if models_dir else "kokoro-v1.0-timed.onnx"
        voices_path = os.path.join(models_dir, "voices-v1.0.bin") if models_dir else "voices-v1.0.bin"
        kokoro = Kokoro(model_path, voices_path)
        voice_name = voice if voice != "default" else "af_bella"
        samples, sample_rate, timings = kokoro.create_timed(text, voice=voice_name, speed=speed)
        sf.write(output, samples, sample_rate)
        return _wt_kokoro(text, kokoro.tokenizer, timings) if timings else None

    def generate_dia(text, output, speed, voice, models_dir="", **_):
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

    def generate_bark(text, output, speed, voice, models_dir="", **_):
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

    def generate_f5tts(text, output, speed, voice, models_dir="", **_):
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

    def generate_outetts(text, output, speed, voice, models_dir="", **_):
        import outetts
        with _quiet_stdout():
            _log("[OuteTTS] Loading OuteTTS 1.0 1B (Q8_0, llama.cpp)...")
            interface = outetts.Interface(
                config=outetts.ModelConfig.auto_config(
                    model=outetts.Models.VERSION_1_0_SIZE_1B,
                    backend=outetts.Backend.LLAMACPP,
                    quantization=outetts.LlamaCppQuantization.Q8_0,
                )
            )
            speaker = interface.load_default_speaker(
                _pick_voice(voice, ["en-female-1-neutral"], "en-female-1-neutral")
            )
            _log("[OuteTTS] Generating speech...")
            gen = interface.generate(
                config=outetts.GenerationConfig(
                    text=text,
                    generation_type=outetts.GenerationType.CHUNKED,
                    speaker=speaker,
                    sampler_config=outetts.SamplerConfig(temperature=0.4),
                )
            )
        # ModelOutput.save() uses torchaudio.save, which in torchaudio >= 2.9 needs
        # torchcodec plus system FFmpeg. Write the WAV directly instead.
        _write_wav(output, gen.audio.detach().cpu().numpy(), gen.sr)

    def generate_melo(text, output, speed, voice, models_dir="", **_):
        from melotts.api import TTS as MeloTTS
        model = MeloTTS(language="EN")
        speaker_ids = model.hps.data.spk2id
        speaker = list(speaker_ids.keys())[0] if voice == "default" else voice
        model.tts_to_file(text, speaker_ids[speaker], output, speed=speed)

    def generate_chatterbox(text, output, speed, voice, models_dir="", **_):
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
        device = "mps" if torch.backends.mps.is_available() else "cpu"
        _log(f"[Chatterbox] Using device: {device}")
        variant = _pick_voice(voice, ["turbo", "original"], "turbo")
        with _quiet_stdout():
            if variant == "turbo":
                # Turbo (350M) ships a built-in voice, so no reference clip is needed.
                # It supports tags such as [laugh], [chuckle] and [cough] in the text.
                _log("[Chatterbox] Importing ChatterboxTurboTTS...")
                from chatterbox.tts_turbo import ChatterboxTurboTTS
                _log("[Chatterbox] Loading Turbo model weights (this may take a moment on first run)...")
                model = ChatterboxTurboTTS.from_pretrained(device=device)
                _log(f"[Chatterbox] Model loaded. Generating speech ({len(text)} chars)...")
                wav = model.generate(text)
            else:
                _log("[Chatterbox] Importing ChatterboxTTS...")
                from chatterbox.tts import ChatterboxTTS
                _log("[Chatterbox] Loading model weights (this may take a moment on first run)...")
                model = ChatterboxTTS.from_pretrained(device=device)
                _log(f"[Chatterbox] Model loaded. Generating speech ({len(text)} chars, exaggeration={speed:.2f})...")
                exaggeration = speed  # repurpose speed slider as expressiveness
                wav = model.generate(text, exaggeration=exaggeration)
        _log(f"[Chatterbox] Saving audio to {output}...")
        # Not torchaudio.save: newer torchaudio needs torchcodec + FFmpeg for it.
        _write_wav(output, wav.squeeze().detach().cpu().numpy(), model.sr)
        _log("[Chatterbox] Done.")

    def generate_kittentts(text, output, speed, voice, models_dir="", **_):
        import platform
        from kittenml import KittenTTS
        # The MLX backend runs the 1.7B model on the Apple Silicon GPU; PyTorch
        # on the CPU elsewhere (much slower than real time).
        on_apple_silicon = sys.platform == "darwin" and platform.machine() == "arm64"
        backend = "mlx" if on_apple_silicon else None
        with _quiet_stdout():
            _log(f"[KittenTTS] Loading KittenTTS 2 (backend={backend or 'torch'}; first run downloads about 1 GB)...")
            model = KittenTTS("KittenML/kitten-tts-2", backend=backend)
            name = _pick_voice(voice, model.available_voices, "Bella")
            _log(f"[KittenTTS] Generating speech with voice {name}...")
            model.generate_to_file(text, output, voice=name)
            _log("[KittenTTS] Done.")

    def generate_qwen3tts(text, output, speed, voice, models_dir="", quality=0.5, **_):
        import numpy as np
        from mlx_audio.tts.utils import load_model
        # The quality slider picks the model size: 1.7B at the "Quality" preset, 0.6B otherwise.
        if quality >= 0.66:
            model_id = "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit"
        else:
            model_id = "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
        speaker = _pick_voice(voice, ["Ryan", "Aiden", "Vivian", "Serena"], "Ryan")
        with _quiet_stdout():
            _log(f"[Qwen3-TTS] Loading {model_id} (first run downloads the model)...")
            model = load_model(model_id)
            _log(f"[Qwen3-TTS] Generating speech with speaker {speaker}...")
            # The default split pattern is a newline, so multi-line text yields one result per line.
            results = list(model.generate_custom_voice(text=text, speaker=speaker, language="auto"))
        _write_mlx_results(output, results, "Qwen3-TTS")

    def _write_mlx_results(output, results, label):
        # mlx-audio generators yield one GenerationResult per text segment.
        import numpy as np
        if not results:
            raise RuntimeError(f"{label} produced no audio")
        audio = np.concatenate([np.array(r.audio, dtype=np.float32).reshape(-1) for r in results])
        _write_wav(output, audio, results[0].sample_rate)
        _log(f"[{label}] Done.")

    def generate_supertonic(text, output, speed, voice, models_dir="", quality=0.5, **_):
        from supertonic import TTS
        name = _pick_voice(voice, ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"], "F1")
        # More diffusion steps = better quality. Never go below 5: at 2 steps the
        # output is badly degraded (UTMOS ~1.5 vs ~4.3 at 5 steps).
        steps = 5 if quality < 0.33 else (8 if quality < 0.66 else 12)
        with _quiet_stdout():
            _log("[Supertonic] Loading Supertonic 3 (first run downloads the model)...")
            tts = TTS(model="supertonic-3")
            style = tts.get_voice_style(name)
            _log(f"[Supertonic] Generating speech with voice {name}, {steps} steps...")
            wav, _duration = tts.synthesize(text, voice_style=style, total_steps=steps, speed=speed, lang="en")
        _write_wav(output, wav, tts.sample_rate)
        _log("[Supertonic] Done.")

    VOXCPM2_VOICES = {
        "warm_female": "A young woman with a warm, gentle voice, speaking naturally",
        "narrator_female": "A clear, articulate female narrator speaking at a measured pace",
        "calm_male": "A middle-aged man with a calm, deep and steady voice",
        "bright_male": "An energetic young man with a bright, friendly voice",
        "elderly_male": "A wise elderly man with a slow, warm and slightly raspy voice",
    }

    def generate_voxcpm2(text, output, speed, voice, models_dir="", quality=0.5, **_):
        from mlx_audio.tts.utils import load_model
        name = _pick_voice(voice, VOXCPM2_VOICES, "warm_female")
        steps = 6 if quality < 0.33 else (10 if quality < 0.66 else 16)
        model_id = "mlx-community/VoxCPM2-8bit"
        with _quiet_stdout():
            _log(f"[VoxCPM2] Loading {model_id} (first run downloads the model)...")
            model = load_model(model_id)
            _log(f"[VoxCPM2] Generating speech ({name}, {steps} steps)...")
            results = list(model.generate(
                text=text, instruct=VOXCPM2_VOICES[name], inference_timesteps=steps,
            ))
        _write_mlx_results(output, results, "VoxCPM2")

    def generate_voxtral(text, output, speed, voice, models_dir="", **_):
        from mlx_audio.tts.utils import load_model
        name = _pick_voice(voice, [
            "casual_male", "casual_female", "cheerful_female", "neutral_male", "neutral_female",
        ], "casual_male")
        model_id = "mlx-community/Voxtral-4B-TTS-2603-mlx-bf16"
        with _quiet_stdout():
            _log(f"[Voxtral] Loading {model_id} (first run downloads about 8 GB)...")
            model = load_model(model_id)
            _log(f"[Voxtral] Generating speech with voice {name}...")
            results = list(model.generate(text=text, voice=name))
        _write_mlx_results(output, results, "Voxtral")

    def generate_pockettts(text, output, speed, voice, models_dir="", **_):
        from pocket_tts import TTSModel
        name = _pick_voice(voice, [
            "alba", "anna", "azelma", "charles", "cosette", "eponine", "eve",
            "fantine", "george", "jane", "javert", "jean", "marius", "mary",
            "michael", "paul", "vera", "bill_boerst", "caro_davy",
            "peter_yearsley", "stuart_bell",
        ], "alba")
        with _quiet_stdout():
            _log("[Pocket TTS] Loading model (first run downloads the weights)...")
            model = TTSModel.load_model()
            _log(f"[Pocket TTS] Loading voice {name}...")
            state = model.get_state_for_audio_prompt(name)
            _log("[Pocket TTS] Generating speech...")
            audio = model.generate_audio(state, text)
        _write_wav(output, audio.detach().cpu().numpy(), model.sample_rate)
        _log("[Pocket TTS] Done.")

    def generate_vibevoice(text, output, speed, voice, models_dir="", **_):
        import copy, hashlib
        _log("[VibeVoice] Importing torch...")
        import torch
        _log("[VibeVoice] Importing model classes...")
        from vibevoice.modular.modeling_vibevoice_streaming_inference import VibeVoiceStreamingForConditionalGenerationInference
        from vibevoice.processor.vibevoice_streaming_processor import VibeVoiceStreamingProcessor
        model_name = "microsoft/VibeVoice-Realtime-0.5B"
        device = "mps" if torch.backends.mps.is_available() else "cpu"
        _log(f"[VibeVoice] Using device: {device}")
        voice_map = {
            "Carter": "en-Carter_man",
            "Davis": "en-Davis_man",
            "Emma": "en-Emma_woman",
            "Frank": "en-Frank_man",
            "Grace": "en-Grace_woman",
            "Mike": "en-Mike_man",
            "Samuel": "in-Samuel_man",
        }
        voice_name = _pick_voice(voice, voice_map, "Carter")
        voice_file = "vibevoice_rt_" + voice_map[voice_name] + ".pt"
        voice_path = os.path.join(models_dir, voice_file) if models_dir else voice_file
        # Normalise typographic quotes, as the upstream demo does.
        text = text.replace("’", "'").replace("“", '"').replace("”", '"')
        with _quiet_stdout():
            processor = VibeVoiceStreamingProcessor.from_pretrained(model_name)
            _log("[VibeVoice] Loading model (this may take a moment on first run)...")
            # MPS needs float32; flash attention is CUDA-only, so use SDPA.
            model = VibeVoiceStreamingForConditionalGenerationInference.from_pretrained(
                model_name, torch_dtype=torch.float32,
                attn_implementation="sdpa", device_map=None,
            )
            model.to(device)
            model.eval()
            model.set_ddpm_inference_steps(num_steps=5)
            _log(f"[VibeVoice] Loading voice {voice_name}...")
            # The voice prompts pickle transformers output objects, which current
            # PyTorch refuses to load with weights_only=True. Load them fully, but
            # only after checking the file is byte-for-byte the pinned upstream one.
            with open(voice_path, "rb") as fh:
                digest = hashlib.sha256(fh.read()).hexdigest()
            if digest != VIBEVOICE_VOICE_SHA256[voice_map[voice_name]]:
                raise RuntimeError(
                    f"Voice file {voice_path} failed its integrity check. Delete it so the app downloads it again."
                )
            prefilled = torch.load(voice_path, map_location=device, weights_only=False)
            inputs = processor.process_input_with_cached_prompt(
                text=text, cached_prompt=prefilled,
                padding=True, return_tensors="pt", return_attention_mask=True,
            )
            for k, v in inputs.items():
                if torch.is_tensor(v):
                    inputs[k] = v.to(device)
            _log("[VibeVoice] Generating speech...")
            outputs = model.generate(
                **inputs, max_new_tokens=None, cfg_scale=1.5,
                tokenizer=processor.tokenizer,
                generation_config={"do_sample": False},
                verbose=False,
                all_prefilled_outputs=copy.deepcopy(prefilled),
            )
            if not outputs.speech_outputs or outputs.speech_outputs[0] is None:
                raise RuntimeError("VibeVoice produced no audio")
            processor.save_audio(outputs.speech_outputs[0], output_path=output)
        _log("[VibeVoice] Done.")

    # SHA-256 of the VibeVoice voice prompts at the commit pinned in
    # PythonEnvironment.modelFileURLs. Update both together.
    VIBEVOICE_VOICE_SHA256 = {
        "en-Carter_man": "a7bfdf1cd4939c22469bcfc6f427ae9c4467b3df46c2c14303a39c294cfc6897",
        "en-Davis_man": "67561d63bfa2153616e4c02fd967007c182593fc53738a6ad94bf5f84e8832ac",
        "en-Emma_woman": "75b15c481e0d848991f1789620aa9929c583ec2c5f701f8152362cf74498bbf8",
        "en-Frank_man": "acaa8f1a4f46a79f8f5660cfb7a3af06ef473389319df7debc07376fdc840e47",
        "en-Grace_woman": "5f0ef02a3f3cace04cf721608b65273879466bb15fe4044e46ec6842190f6bb1",
        "en-Mike_man": "afb64b580fbc6fab09af04572bbbd2b3906ff8ed35a28731a90b8681e47bdc89",
        "in-Samuel_man": "b6ec5e8cde4006aa3f26fde0422124f3296f83f5738b5b4506268855a305cb06",
    }

    GENERATORS = {
        "supertonic": generate_supertonic,
        "voxcpm2": generate_voxcpm2,
        "voxtral": generate_voxtral,
        "kokoro": generate_kokoro,
        "qwen3tts": generate_qwen3tts,
        "pockettts": generate_pockettts,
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
        quality = request.get("quality", 0.5)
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
            exact = GENERATORS[model](text, output, speed, voice, models_dir=models_dir, quality=quality)
            # Highlighting is best-effort: never fail the speech because of it.
            try:
                spans = exact if exact else _wt_estimate(text, output)
                _wt_write(text, output, spans)
                _log(f"[timings] {len(spans)} words ({'exact' if exact else 'estimated'})")
            except Exception as e:
                _log(f"[timings] skipped: {e}")
            print(output)
        except ImportError as e:
            traceback.print_exc(file=sys.stderr)
            print(f"ERROR: Missing Python module for '{model}' (try reinstalling it in Settings): {e}")
            sys.exit(1)
        except Exception as e:
            traceback.print_exc(file=sys.stderr)
            print(f"ERROR: Generation failed: {e}")
            sys.exit(1)

    if __name__ == "__main__":
        main()
    """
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
