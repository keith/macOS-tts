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

        checkWordTimings()
        checkHighlighting()
        checkCancelTerminatesProcess()

        report("passed")
        exit(0)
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
