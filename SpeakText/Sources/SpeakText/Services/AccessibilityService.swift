import ApplicationServices
import AppKit

/// Reads selected text from any application using the macOS Accessibility API,
/// with a Cmd+C pasteboard fallback for apps that don't expose selection.
enum AccessibilityService {

    // MARK: - Permission

    /// Whether this process is trusted for Accessibility.
    static var isAccessibilityEnabled: Bool {
        AXIsProcessTrusted()
    }

    /// Prompt the user to grant Accessibility permission (opens System Settings).
    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }

    /// Open System Settings → Privacy & Security → Accessibility directly.
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Get Selected Text

    /// Returns the currently selected text from the frontmost application.
    /// Tries the Accessibility API first, falls back to simulating Cmd+C.
    static func getSelectedText() -> String? {
        if let text = getSelectedTextViaAccessibility(), !text.isEmpty {
            return text
        }
        return getSelectedTextViaPasteboard()
    }

    // MARK: - Accessibility API Approach

    private static func getSelectedTextViaAccessibility() -> String? {
        let systemWide = AXUIElementCreateSystemWide()

        var focusedApp: AnyObject?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedApplicationAttribute as CFString,
            &focusedApp
        ) == .success else {
            return nil
        }

        var focusedElement: AnyObject?
        guard AXUIElementCopyAttributeValue(
            focusedApp as! AXUIElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElement
        ) == .success else {
            return nil
        }

        var selectedText: AnyObject?
        if AXUIElementCopyAttributeValue(
            focusedElement as! AXUIElement,
            kAXSelectedTextAttribute as CFString,
            &selectedText
        ) == .success, let text = selectedText as? String {
            return text
        }

        return nil
    }

    // MARK: - Pasteboard Fallback (simulate Cmd+C)

    private static func getSelectedTextViaPasteboard() -> String? {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount

        // Simulate Cmd+C
        let source = CGEventSource(stateID: .hidSystemState)

        guard let cDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true),
              let cUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        else { return nil }

        cDown.flags = .maskCommand
        cUp.flags = .maskCommand

        cDown.post(tap: .cghidEventTap)
        cUp.post(tap: .cghidEventTap)

        // Wait briefly for the pasteboard to update
        usleep(100_000) // 100ms

        // Only read if the pasteboard actually changed
        guard pasteboard.changeCount != changeCount else { return nil }
        return pasteboard.string(forType: .string)
    }
}
