import AppKit
import SwiftUI

/// A plain-text editor that can highlight one range, used to mark the word
/// being spoken. SwiftUI's TextEditor can't style ranges on macOS 14.
///
/// The highlight is a TextKit 1 temporary attribute, so it never edits the
/// text or touches undo. Return calls `onSubmit`; Return with a modifier
/// (e.g. Shift) inserts a newline.
struct HighlightingTextEditor: NSViewRepresentable {
    @Binding var text: String
    var highlight: NSRange?
    var font: NSFont = .systemFont(ofSize: 15)
    var onSubmit: () -> Void
    /// Called when the user moves the caret or changes the selection
    /// (e.g. clicks a word), with the new selected range.
    var onSelectionChange: ((NSRange) -> Void)? = nil

    static let highlightColor = NSColor.findHighlightColor

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        // Build a TextKit 1 stack explicitly: temporary attributes live on
        // NSLayoutManager, and touching layoutManager on a TextKit 2 view would
        // force a slow compatibility switch.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = font
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.string = text

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView

        context.coordinator.textView = textView
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        if textView.string != text {
            textView.string = text
        }
        if textView.font != font {
            textView.font = font
        }
        context.coordinator.applyHighlight(highlight)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: HighlightingTextEditor
        weak var textView: NSTextView?
        private var currentHighlight: NSRange?

        init(_ parent: HighlightingTextEditor) {
            self.parent = parent
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, let onSelectionChange = parent.onSelectionChange else { return }
            let range = textView.selectedRange()
            // Async: this also fires while SwiftUI is updating the view (when
            // the text is set), where changing state is not allowed.
            DispatchQueue.main.async { onSelectionChange(range) }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            // Let an in-progress IME composition take the Return key.
            if textView.hasMarkedText() { return false }
            let modifiers = (NSApp.currentEvent?.modifierFlags ?? [])
                .intersection([.shift, .option, .control, .command])
            if !modifiers.isEmpty { return false }  // e.g. Shift+Return: newline
            parent.onSubmit()
            return true
        }

        /// Highlights `range` (clamped to the text) and scrolls it into view.
        func applyHighlight(_ range: NSRange?) {
            guard let textView, let layoutManager = textView.layoutManager else { return }
            let length = (textView.string as NSString).length
            var target: NSRange?
            if let range, range.location != NSNotFound, range.location < length {
                target = NSRange(
                    location: range.location,
                    length: min(range.length, length - range.location)
                )
            }
            guard target != currentHighlight else { return }

            if let old = currentHighlight, NSMaxRange(old) <= length {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
            } else {
                layoutManager.removeTemporaryAttribute(
                    .backgroundColor, forCharacterRange: NSRange(location: 0, length: length)
                )
            }
            if let target {
                layoutManager.addTemporaryAttribute(
                    .backgroundColor, value: HighlightingTextEditor.highlightColor,
                    forCharacterRange: target
                )
                textView.scrollRangeToVisible(target)
            }
            currentHighlight = target
        }
    }
}
