import KeyboardShortcuts
import AppKit

// Register the shortcut name with KeyboardShortcuts.
// Default: Ctrl+Opt+S (user can change in Settings).
extension KeyboardShortcuts.Name {
    static let speakSelection = Self("speakSelection", default: .init(.s, modifiers: [.control, .option]))
}

/// Listens for the global hotkey and speaks the currently selected text.
@Observable
final class GlobalHotKeyManager {
    private(set) var lastGrabbedText: String?
    private(set) var lastError: String?

    private var engine: SpeechEngine?
    private var settings: TTSSettings?

    func configure(engine: SpeechEngine, settings: TTSSettings) {
        self.engine = engine
        self.settings = settings

        KeyboardShortcuts.onKeyUp(for: .speakSelection) { [weak self] in
            self?.handleHotKey()
        }
    }

    private func handleHotKey() {
        guard let engine, let settings else { return }

        lastError = nil

        guard AccessibilityService.isAccessibilityEnabled else {
            lastError = "Accessibility permission required"
            AccessibilityService.requestAccessibility()
            return
        }

        // Grab selected text on a background thread (pasteboard fallback may block)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = AccessibilityService.getSelectedText()

            DispatchQueue.main.async {
                guard let self else { return }

                guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.lastError = "No text selected"
                    return
                }

                self.lastGrabbedText = text
                engine.speak(text.trimmingCharacters(in: .whitespacesAndNewlines), settings: settings)
            }
        }
    }
}
