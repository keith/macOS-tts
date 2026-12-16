import AppKit
import KeyboardShortcuts
import SwiftUI

/// Launch smoke test, run by CI as `SpeakText.app/Contents/MacOS/SpeakText --self-test`.
///
/// It exercises code paths that only fail in a packaged app, then exits:
/// 0 on success, or crashes. The main one is resource bundles: KeyboardShortcuts
/// loads its localized strings through `Bundle.module`, which traps if the
/// resource bundle was not packaged where the generated accessor looks.
enum SelfTest {
    static var isRequested: Bool {
        CommandLine.arguments.contains("--self-test")
    }

    @MainActor
    static func run() -> Never {
        _ = NSApplication.shared

        // Creating the recorder reads KeyboardShortcuts' Bundle.module.
        let recorder = KeyboardShortcuts.RecorderCocoa(for: .speakSelection)
        report("shortcut recorder created, placeholder: \(recorder.placeholderString ?? "<none>")")

        // Render the whole Settings sheet offscreen, as opening Settings does.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 740),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: SettingsSheet())
        window.layoutIfNeeded()
        window.displayIfNeeded()
        report("settings sheet rendered")

        // Render the main window (editor + transport controls).
        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        mainWindow.contentView = NSHostingView(
            rootView: ContentView(engine: SpeechEngine(), hotKeyManager: GlobalHotKeyManager())
        )
        mainWindow.layoutIfNeeded()
        mainWindow.displayIfNeeded()
        report("main window rendered")

        checkVoiceDefaults()
        checkWordTimings()
        checkHighlighting()
        checkCancelTerminatesProcess()
        checkStreamingWorker()
        checkSpeechStart()
        checkSystemVoiceAfterPause()
        checkLocalPlaybackAfterPause()

        report("passed")
        exit(0)
    }

    /// Every local engine offers its recommended voice, first in the list.
    private static func checkVoiceDefaults() {
        for engine in TTSEngineKind.allCases where engine.isLocalModel {
            let ids = engine.availableVoices.map(\.id)
            expect(ids.first == engine.recommendedVoice,
                   "\(engine.rawValue): recommended voice \(engine.recommendedVoice) is listed first (got \(ids.first ?? "none"))")
            expect(Set(ids).count == ids.count, "\(engine.rawValue): no duplicate voices")
        }
        report("voice defaults OK")
    }

    /// The timings file written by the Python script parses, and times map to words.
    private static func checkWordTimings() {
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("speaktext-selftest-\(UUID().uuidString).wav").path
        let json = #"[{"loc":0,"len":5,"start":0.1,"end":0.4},{"loc":6,"len":5,"start":0.5,"end":0.9}]"#
        try? json.write(toFile: audio + ".words.json", atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: audio + ".words.json") }

        guard let timings = WordTimings.load(forAudioAt: audio) else {
            fail("word timings file did not load")
        }
        expect(timings.range(at: 0.0) == nil, "no word before speech starts")
        expect(timings.range(at: 0.2) == NSRange(location: 0, length: 5), "first word at 0.2s")
        expect(timings.range(at: 0.45) == NSRange(location: 0, length: 5), "first word held through the pause")
        expect(timings.range(at: 0.6) == NSRange(location: 6, length: 5), "second word at 0.6s")
        report("word timings OK")
    }

    /// The editor paints the highlight on exactly the requested range.
    private static func checkHighlighting() {
        let editor = HighlightingTextEditor(
            text: .constant("Hello world, again"),
            highlight: NSRange(location: 6, length: 5),
            onSubmit: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: editor)
        window.layoutIfNeeded()
        window.displayIfNeeded()

        guard let textView = findTextView(in: window.contentView),
              let layoutManager = textView.layoutManager
        else { fail("highlighting editor has no text view") }

        func highlighted(_ index: Int) -> Bool {
            layoutManager.temporaryAttribute(
                .backgroundColor, atCharacterIndex: index, effectiveRange: nil
            ) != nil
        }
        expect(textView.string == "Hello world, again", "editor shows the text")
        expect(!highlighted(0) && !highlighted(5), "text before the word is not highlighted")
        expect(highlighted(6) && highlighted(10), "the word is highlighted")
        expect(!highlighted(11), "text after the word is not highlighted")
        report("editor highlighting OK")
    }

    /// Stop must kill a running generation: cancelling the task that awaits
    /// PythonEnvironment.run(terminateOnCancel:) terminates the process.
    private static func checkCancelTerminatesProcess() {
        var finished = false
        var threw = false
        let started = Date()
        let task = Task { @MainActor in
            do {
                try await PythonEnvironment.shared.run("/bin/sleep", args: ["30"], terminateOnCancel: true)
            } catch {
                threw = true
            }
            finished = true
        }
        // Spin the main run loop so the task and process callbacks can run.
        let cancelAt = Date().addingTimeInterval(0.3)
        let deadline = Date().addingTimeInterval(10)
        while !finished && Date() < deadline {
            if Date() >= cancelAt && !task.isCancelled {
                task.cancel()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let elapsed = Date().timeIntervalSince(started)
        expect(finished, "cancelled process ended (waited \(Int(elapsed))s)")
        expect(threw, "cancelled run threw instead of returning output")
        expect(elapsed < 5, "cancelled process ended promptly (took \(String(format: "%.1f", elapsed))s)")
        report("cancel terminates process OK (\(String(format: "%.2f", elapsed))s)")
    }

    /// The embedded script runs as a streaming worker: sentences arrive one at a
    /// time with word ranges into the full text, repeats come from the cache, and
    /// the worker keeps serving after a cancel. Uses the system Python and the
    /// script's dependency-free "selftest" engine.
    @MainActor
    private static func checkStreamingWorker() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speaktext-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("speaktext_tts.py").path
        let cache = dir.appendingPathComponent("cache").path
        do {
            try PythonEnvironment.embeddedScript.write(toFile: script, atomically: true, encoding: .utf8)
        } catch {
            fail("could not write script: \(error)")
        }

        var log = ""
        let worker: TTSWorker
        do {
            worker = try TTSWorker(
                python: "/usr/bin/python3", script: script,
                environment: ProcessInfo.processInfo.environment, venvID: "selftest",
                log: { log += $0 }
            )
        } catch {
            fail("worker did not start: \(error)")
        }
        defer { worker.terminate() }

        func speak(_ id: String, _ text: String, voice: String = "default",
                   cancelAfterFirstChunk: Bool = false) -> [TTSWorker.Event] {
            var events: [TTSWorker.Event] = []
            var finished = false
            do {
                try worker.speak(id: id, request: [
                    "model": "selftest", "text": text, "voice": voice, "cache_dir": cache,
                ]) { event in
                    events.append(event)
                    switch event {
                    case .chunk where cancelAfterFirstChunk:
                        worker.cancel(id: id)
                        finished = true
                    case .done, .cancelled, .error:
                        finished = true
                    default:
                        break
                    }
                }
            } catch {
                fail("could not send request \(id): \(error)")
            }
            let deadline = Date().addingTimeInterval(30)
            while !finished && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            expect(finished, "worker answered request \(id). Log: \(log.suffix(800))")
            for case .error(let message) in events {
                fail("worker error for \(id): \(message). Log: \(log.suffix(800))")
            }
            return events
        }

        let text = "Streaming starts with the first sentence. Then the second sentence arrives."
        let first = speak("first", text)
        var plan: [NSRange] = []
        var chunks: [(url: URL, words: [WordTimings.Word], cached: Bool)] = []
        for event in first {
            if case .plan(let ranges) = event { plan = ranges }
            if case .chunk(_, let url, let words, let cached) = event { chunks.append((url, words, cached)) }
        }
        let ns = text as NSString
        expect(plan.count == 2, "text split into 2 sentences (got \(plan.count))")
        expect(chunks.count == 2, "2 sentences streamed (got \(chunks.count))")
        expect(chunks.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) }, "sentence audio files exist")
        expect(chunks.allSatisfy { !$0.cached }, "first request is generated, not cached")
        if chunks.count == 2, let firstWord = chunks[1].words.first {
            expect(ns.substring(with: firstWord.range) == "Then", "word ranges point into the full text")
        } else {
            fail("second sentence has word timings")
        }

        let again = speak("again", text)
        let cachedFlags = again.compactMap { event -> Bool? in
            if case .chunk(_, _, _, let cached) = event { return cached }
            return nil
        }
        expect(cachedFlags == [true, true], "repeat is served from the cache (got \(cachedFlags))")

        let slowText = (1...6).map { "This is slow sentence number \($0)." }.joined(separator: " ")
        _ = speak("slow", slowText, voice: "slow", cancelAfterFirstChunk: true)
        let after = speak("after", "The worker keeps serving after a cancel.")
        expect(after.contains { if case .done = $0 { return true } else { return false } },
               "worker still works after a cancel")
        report("streaming worker OK")
    }

    /// The macOS voice must still speak after a pause: pause, then start new
    /// speech (which stops the paused speech first), and the new speech must
    /// play to the end. Also pause then resume. Skipped where this machine
    /// can't synthesize speech at all.
    @MainActor
    private static func checkSystemVoiceAfterPause() {
        let engine = SpeechEngine()
        let settings = TTSSettings.shared

        /// Spin the run loop until `done` or the timeout; returns whether done.
        func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return done()
        }
        /// Speak `text` and wait until it has reported a word and finished.
        func speaksToTheEnd(_ text: String) -> Bool {
            engine.speak(text, using: .system, settings: settings)
            var sawWord = false
            return wait(30) {
                if engine.spokenRange != nil { sawWord = true }
                return sawWord && engine.state == .idle && engine.progress == 1
            }
        }

        guard speaksToTheEnd("Testing one two three.") else {
            report("system voice: skipped, this machine can't synthesize speech")
            return
        }

        let long = "This is a long sentence that keeps going so there is time to pause it partway through, well before it ends."
        engine.speak(long, using: .system, settings: settings)
        expect(wait(15) { engine.spokenRange != nil }, "system voice started speaking")
        engine.togglePause()
        _ = wait(0.5) { false }
        expect(engine.state == .paused, "system voice paused")
        expect(speaksToTheEnd("Four five six, after pausing."),
               "system voice speaks new text after a pause (it went silent: 'muted')")

        engine.speak(long, using: .system, settings: settings)
        expect(wait(15) { engine.spokenRange != nil }, "system voice started speaking again")
        engine.togglePause()
        _ = wait(0.5) { false }
        engine.togglePause()
        expect(wait(30) { engine.state == .idle && engine.progress == 1 },
               "system voice resumes after a pause and finishes")
        report("system voice pause/resume/restart OK")
    }

    /// Where Speak starts: the whole text, the clicked word, or the selection.
    private static func checkSpeechStart() {
        let text = "  Hello world. Second 👋 sentence here.  "
        let ns = text as NSString
        func start(caret: Int, length: Int = 0) -> SpeechStart? {
            SpeechStart.resolve(in: text, selection: NSRange(location: caret, length: length))
        }
        let whole = "Hello world. Second 👋 sentence here."
        expect(start(caret: 0)?.text == whole && start(caret: 0)?.isPartial == false, "caret at start reads everything")
        expect(start(caret: ns.length)?.text == whole, "caret at the end reads everything")
        expect(start(caret: ns.length - 1)?.text == whole, "caret in trailing whitespace reads everything")
        expect(start(caret: 2)?.offset == 2, "offset skips leading whitespace")
        let second = ns.range(of: "Second")
        let fromSecond = start(caret: second.location + 3)
        expect(fromSecond?.text == "Second 👋 sentence here." && fromSecond?.offset == second.location
               && fromSecond?.isPartial == true, "click inside a word starts at that word")
        let sentence = ns.range(of: "sentence")
        expect(start(caret: sentence.location + 2)?.offset == sentence.location, "click after an emoji starts at the word")
        let after = start(caret: ns.range(of: "world.").location + 6)  // right after "world."
        expect(after?.text.hasPrefix("world.") == true, "click at a word's end starts at that word")
        expect(start(caret: sentence.location, length: sentence.length)?.text == "sentence", "a selection reads just the selection")
        expect(SpeechStart.resolve(in: "   ", selection: NSRange(location: 1, length: 0)) == nil, "blank text: nothing to speak")
        report("speech start (click a word) OK")
    }

    /// The local-model player must keep playing after a pause: resume finishes
    /// from the same spot, and new speech (directly, or after Stop) plays to the
    /// end. Uses the real streaming worker with the test engine. Skipped where
    /// this machine can't play audio.
    @MainActor
    private static func checkLocalPlaybackAfterPause() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speaktext-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("speaktext_tts.py").path
        try? PythonEnvironment.embeddedScript.write(toFile: script, atomically: true, encoding: .utf8)

        let engine = SpeechEngine()
        engine.localRunner.testOverride = ("/usr/bin/python3", script, "selftest")
        defer { engine.stop() }
        let settings = TTSSettings.shared

        func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            return done()
        }
        func finishes(_ seconds: Double = 30) -> Bool {
            wait(seconds) { engine.state == .idle && engine.progress == 1 }
        }
        let text = "First sentence of the local test. Second sentence keeps it going. Third sentence ends it here."
        let third = (text as NSString).range(of: "Third")

        engine.speak(text, using: .kokoro, settings: settings)
        guard finishes() else {
            report("local playback: skipped, this machine can't play audio (state \(engine.state))")
            return
        }

        // Pause, then resume: progress freezes while paused, then reaches the end.
        engine.speak(text, using: .kokoro, settings: settings)
        expect(wait(20) { engine.state == .speaking && engine.spokenRange != nil }, "local speech started")
        engine.togglePause()
        _ = wait(0.2) { false }
        let pausedAt = engine.progress
        _ = wait(0.6) { false }
        expect(engine.state == .paused, "local speech paused (state \(engine.state))")
        expect(abs(engine.progress - pausedAt) < 0.001, "local playback stays still while paused")
        engine.togglePause()
        var reachedThird = false
        expect(wait(30) {
            if let word = engine.spokenRange, word.location >= third.location { reachedThird = true }
            return engine.state == .idle && engine.progress == 1
        }, "local speech resumes after a pause and finishes")
        expect(reachedThird, "resumed playback continued through later sentences")

        // Pause, then speak something new: it must play (not stay silent).
        engine.speak(text, using: .kokoro, settings: settings)
        expect(wait(20) { engine.state == .speaking }, "local speech started (2)")
        engine.togglePause()
        _ = wait(0.3) { false }
        engine.speak("A new request after pausing.", using: .kokoro, settings: settings)
        expect(finishes(), "new local speech after a pause plays to the end (state \(engine.state))")

        // Pause, Stop, then speak again.
        engine.speak(text, using: .kokoro, settings: settings)
        expect(wait(20) { engine.state == .speaking }, "local speech started (3)")
        engine.togglePause()
        _ = wait(0.3) { false }
        engine.stop()
        engine.speak("Speaking again after pause and stop.", using: .kokoro, settings: settings)
        expect(finishes(), "local speech after pause and stop plays to the end (state \(engine.state))")
        report("local playback pause/resume/restart OK")
    }

    private static func findTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = findTextView(in: subview) { return found }
        }
        return nil
    }

    private static func expect(_ condition: Bool, _ what: String) {
        if !condition { fail(what) }
    }

    private static func fail(_ what: String) -> Never {
        report("FAILED: \(what)")
        exit(1)
    }

    private static func report(_ message: String) {
        print("self-test: \(message)")
        fflush(stdout)
    }
}
