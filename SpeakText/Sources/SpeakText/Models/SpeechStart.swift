import Foundation

/// What to speak from the editor, given where the user clicked (the caret) or
/// what they selected.
///
/// - A selection: just the selection.
/// - A caret partway through the text: from the start of the clicked word to
///   the end, so you can click a word and start (or restart) from there.
/// - A caret at the very start or end (the usual spot after typing or
///   pasting): the whole text.
struct SpeechStart: Equatable {
    /// The text to speak, trimmed of surrounding whitespace.
    let text: String
    /// Where `text` starts in the editor's text (UTF-16 offset, for NSRange).
    let offset: Int
    /// True when this is only part of the text (from a clicked word, or a selection).
    let isPartial: Bool

    static func resolve(in fullText: String, selection: NSRange) -> SpeechStart? {
        let ns = fullText as NSString
        let length = ns.length
        guard let whole = trimmed(ns, NSRange(location: 0, length: length)) else { return nil }

        var range: NSRange
        if selection.location != NSNotFound, selection.length > 0, NSMaxRange(selection) <= length {
            range = selection
        } else {
            var start = selection.location == NSNotFound ? 0 : min(selection.location, length)
            if start >= NSMaxRange(whole) {
                start = 0  // caret at the end (or in trailing whitespace): read everything
            }
            // Back up to the beginning of the clicked word.
            while start > 0 && !isWhitespace(ns.character(at: start - 1)) {
                start -= 1
            }
            range = NSRange(location: start, length: length - start)
        }
        guard let speak = trimmed(ns, range) else { return nil }
        return SpeechStart(
            text: ns.substring(with: speak),
            offset: speak.location,
            isPartial: speak != whole
        )
    }

    private static func isWhitespace(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }  // surrogate halves are not whitespace
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func trimmed(_ ns: NSString, _ range: NSRange) -> NSRange? {
        var low = range.location
        var high = NSMaxRange(range)
        while low < high && isWhitespace(ns.character(at: low)) { low += 1 }
        while high > low && isWhitespace(ns.character(at: high - 1)) { high -= 1 }
        return high > low ? NSRange(location: low, length: high - low) : nil
    }
}
