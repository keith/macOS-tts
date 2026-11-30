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

        report("passed")
        exit(0)
    }

    private static func report(_ message: String) {
        print("self-test: \(message)")
        fflush(stdout)
    }
}
