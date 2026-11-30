import Foundation

/// A long-running `speaktext_tts.py --serve` process for one engine's venv.
///
/// Keeping the process alive keeps the model loaded, so only the first request
/// pays the load time. Requests and events are JSON lines (see the protocol
/// notes in python/speaktext_tts.py). Audio arrives one sentence at a time.
@MainActor
final class TTSWorker {
    enum Event {
        /// The text's chunks (UTF-16 ranges), in speaking order.
        case plan([NSRange])
        /// Chunk `index` is ready at `url`; `words` are ranges in the full text,
        /// with times relative to the start of this chunk's audio.
        case chunk(index: Int, url: URL, words: [WordTimings.Word], cached: Bool)
        case done
        case cancelled
        case error(String)
    }

    let venvID: String
    private(set) var isRunning = true
    private(set) var lastUsed = Date()

    private let process = Process()
    private let stdinHandle: FileHandle
    private var stdoutBuffer = Data()
    private var handlers: [String: (Event) -> Void] = [:]
    private let log: @MainActor (String) -> Void

    init(python: String, script: String, environment: [String: String], venvID: String,
         log: @escaping @MainActor (String) -> Void) throws {
        self.venvID = venvID
        self.log = log
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script, "--serve"]
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stdinHandle = stdinPipe.fileHandleForWriting

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(data) }
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { log(text) } }
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.didExit(status: status) }
            }
        }
        try process.run()
    }

    /// Start speaking `request` (merged with id/cmd); events go to `handler`
    /// on the main thread until `.done`, `.cancelled` or `.error`.
    func speak(id: String, request: [String: Any], handler: @escaping (Event) -> Void) throws {
        guard isRunning else { throw TTSWorkerError.notRunning }
        var message = request
        message["cmd"] = "speak"
        message["id"] = id
        handlers[id] = handler
        lastUsed = Date()
        try send(message)
    }

    /// Stop request `id` after the chunk being generated; no more events are delivered for it.
    func cancel(id: String) {
        guard handlers.removeValue(forKey: id) != nil else { return }
        try? send(["cmd": "cancel", "id": id])
    }

    func terminate() {
        guard isRunning else { return }
        isRunning = false
        try? stdinHandle.close()  // the worker exits when its stdin closes
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: - Private

    private func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func receive(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<newline]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            handleLine(Data(line))
        }
    }

    private func handleLine(_ line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String
        else {
            log("[worker] unexpected output: \(String(decoding: line, as: UTF8.self))\n")
            return
        }
        guard let id = json["id"] as? String, let handler = handlers[id] else { return }
        lastUsed = Date()

        let event: Event
        switch type {
        case "plan":
            let chunks = (json["chunks"] as? [[String: Any]] ?? []).map {
                NSRange(location: $0["loc"] as? Int ?? 0, length: $0["len"] as? Int ?? 0)
            }
            event = .plan(chunks)
        case "chunk":
            guard let index = json["index"] as? Int, let path = json["path"] as? String else { return }
            let words = (json["words"] as? [[String: Any]] ?? []).compactMap(Self.word)
            event = .chunk(index: index, url: URL(fileURLWithPath: path), words: words,
                           cached: json["cached"] as? Bool ?? false)
        case "done":
            event = .done
        case "cancelled":
            event = .cancelled
        case "error":
            event = .error(json["message"] as? String ?? "Speech generation failed")
        default:
            return
        }
        switch event {
        case .done, .cancelled, .error:
            handlers[id] = nil
        default:
            break
        }
        handler(event)
    }

    private static func word(_ json: [String: Any]) -> WordTimings.Word? {
        guard let loc = json["loc"] as? Int, let len = json["len"] as? Int,
              let start = (json["start"] as? NSNumber)?.doubleValue,
              let end = (json["end"] as? NSNumber)?.doubleValue
        else { return nil }
        return WordTimings.Word(loc: loc, len: len, start: start, end: end)
    }

    private func didExit(status: Int32) {
        isRunning = false
        let pending = handlers
        handlers.removeAll()
        for handler in pending.values {
            handler(.error("The speech engine stopped unexpectedly (exit code \(status)). See the log for details."))
        }
    }
}

enum TTSWorkerError: LocalizedError {
    case notRunning

    var errorDescription: String? {
        "The speech engine is not running."
    }
}
