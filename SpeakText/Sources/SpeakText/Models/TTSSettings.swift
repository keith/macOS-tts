import Foundation
import SwiftUI

@Observable
final class TTSSettings {
    static let shared = TTSSettings()

    // MARK: - Engine Selection

    /// The selected TTS engine/model.
    var selectedEngine: TTSEngineKind {
        didSet { UserDefaults.standard.set(selectedEngine.rawValue, forKey: "selectedEngine") }
    }

    // MARK: - Speed

    /// How fast the voice speaks, stored as 0.0 (fastest) to 1.0 (slowest).
    /// The name and the direction are from when this slider also chose between
    /// macOS voices; they are kept so that a stored setting keeps its meaning.
    var qualitySlider: Double {
        didSet { UserDefaults.standard.set(qualitySlider, forKey: "qualitySlider") }
    }

    /// The speed the model is asked to speak at: 1.3x at one end of the slider,
    /// 0.8x at the other, 1.05x in the middle.
    var localModelSpeed: Float {
        Float(1.3 - 0.5 * qualitySlider)
    }

    /// The voice picked for each local engine (TTSEngineKind.rawValue → voice id).
    /// Engines without a pick use their recommended voice.
    private var localModelVoices: [String: String] {
        didSet { UserDefaults.standard.set(localModelVoices, forKey: "localModelVoices") }
    }

    /// The voice `engine` speaks with: the user's pick for that engine if it is
    /// still offered, otherwise the engine's recommended (best-sounding) voice.
    func voice(for engine: TTSEngineKind) -> String {
        if let picked = localModelVoices[engine.rawValue],
           engine.availableVoices.contains(where: { $0.id == picked }) {
            return picked
        }
        return engine.recommendedVoice
    }

    func setVoice(_ voice: String, for engine: TTSEngineKind) {
        localModelVoices[engine.rawValue] = voice
    }

    /// What the status bar shows: the model and its voice, e.g. "Kokoro · Heart".
    var activeVoiceName: String {
        let id = voice(for: selectedEngine)
        let label = selectedEngine.availableVoices.first { $0.id == id }?.label ?? id
        let name = label.components(separatedBy: " (").first ?? label
        return "\(selectedEngine.displayName) · \(name)"
    }

    // MARK: - Init

    private init() {
        let storedQuality = UserDefaults.standard.double(forKey: "qualitySlider")
        self.qualitySlider = storedQuality == 0 ? 0.5 : storedQuality
        // The macOS voices are no longer offered: forget the one that was picked.
        UserDefaults.standard.removeObject(forKey: "selectedVoiceID")

        let engine: TTSEngineKind
        if let engineRaw = UserDefaults.standard.string(forKey: "selectedEngine"),
           let stored = TTSEngineKind(rawValue: engineRaw) ?? TTSEngineKind.migrated(from: engineRaw) {
            engine = stored
        } else {
            engine = TTSEngineKind.recommendedDefault
        }
        self.selectedEngine = engine

        // Older versions kept one voice for all engines ("default" unless the
        // user picked one). Keep a real pick for the engine it was made for;
        // "default" now means the engine's recommended voice.
        var voices = UserDefaults.standard.dictionary(forKey: "localModelVoices") as? [String: String] ?? [:]
        if let legacy = UserDefaults.standard.string(forKey: "localModelVoice") {
            if legacy != "default", voices[engine.rawValue] == nil,
               engine.availableVoices.contains(where: { $0.id == legacy }) {
                voices[engine.rawValue] = legacy
            }
            UserDefaults.standard.removeObject(forKey: "localModelVoice")
        }
        self.localModelVoices = voices
        UserDefaults.standard.set(voices, forKey: "localModelVoices")
    }
}
