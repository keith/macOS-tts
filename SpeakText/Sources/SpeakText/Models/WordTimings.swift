import Foundation

/// When each word of the spoken text is heard, for highlighting it as it is spoken.
///
/// Loaded from the `<audio>.words.json` file the inference script writes next to
/// the generated audio. Ranges are NSRange (UTF-16) offsets into the text that
/// was sent to the model.
struct WordTimings: Equatable {
    struct Word: Decodable, Equatable {
        let loc: Int
        let len: Int
        let start: Double
        let end: Double

        var range: NSRange { NSRange(location: loc, length: len) }
    }

    /// Sorted by start time.
    let words: [Word]

    init(words: [Word]) {
        self.words = words.sorted { $0.start < $1.start }
    }

    static func load(forAudioAt audioPath: String) -> WordTimings? {
        let url = URL(fileURLWithPath: audioPath + ".words.json")
        guard let data = try? Data(contentsOf: url),
              let words = try? JSONDecoder().decode([Word].self, from: data),
              !words.isEmpty
        else { return nil }
        return WordTimings(words: words)
    }

    /// The word being spoken at `time` (seconds into the audio). Through pauses
    /// between words the previous word stays highlighted; before the first word
    /// starts there is none.
    func range(at time: Double) -> NSRange? {
        var low = 0
        var high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid].start <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? words[low - 1].range : nil
    }
}
