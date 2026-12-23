import AVFoundation
import Foundation
import SwiftUI

/// Quality preset that trades speed for speech quality.
enum QualityPreset: String, CaseIterable, Identifiable {
    case fast = "Fast"
    case balanced = "Balanced"
    case quality = "Quality"

    var id: String { rawValue }
}

/// A discovered system voice available on this Mac.
struct VoiceModel: Identifiable, Hashable {
    let id: String
    let name: String
    let language: String
    let qualityTier: String
    let quality: AVSpeechSynthesisVoiceQuality

    var displayName: String {
        let locale = Locale.current
        let langName = locale.localizedString(forIdentifier: language) ?? language
        return "\(name) — \(langName) (\(qualityTier))"
    }

    var shortName: String {
        "\(name) (\(qualityTier))"
    }

    static func from(_ voice: AVSpeechSynthesisVoice) -> VoiceModel {
        let tier: String
        switch voice.quality {
        case .premium: tier = "Premium"
        case .enhanced: tier = "Enhanced"
        default: tier = "Default"
        }
        return VoiceModel(
            id: voice.identifier,
            name: voice.name,
            language: voice.language,
            qualityTier: tier,
            quality: voice.quality
        )
    }
}

@Observable
final class TTSSettings {
    static let shared = TTSSettings()

    // MARK: - Engine Selection

    /// The selected TTS engine/model.
    var selectedEngine: TTSEngineKind {
        didSet { UserDefaults.standard.set(selectedEngine.rawValue, forKey: "selectedEngine") }
    }

    // MARK: - System Voice Settings

    /// All English system voices discovered on this Mac.
    private(set) var availableVoices: [VoiceModel] = []

    /// The system voice identifier. Empty = auto-select.
    var selectedVoiceID: String {
        didSet { UserDefaults.standard.set(selectedVoiceID, forKey: "selectedVoiceID") }
    }

    // MARK: - Quality / Speed

    /// 0.0 = fastest/lowest quality, 1.0 = slowest/highest quality
    var qualitySlider: Double {
        didSet { UserDefaults.standard.set(qualitySlider, forKey: "qualitySlider") }
    }

    /// Speech rate for system voices. AVSpeechUtterance range: 0.0–1.0
    var speechRate: Float {
        Float(0.6 - 0.2 * qualitySlider)
    }

    /// Pitch multiplier for system voices (1.0 = normal)
    var pitchMultiplier: Float {
        Float(0.9 + 0.2 * qualitySlider)
    }

    /// Speed multiplier for local models. Maps quality slider inversely.
    var localModelSpeed: Float {
        // Quality 0→1 maps to speed 1.3→0.8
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

    var qualityPreset: QualityPreset {
        switch qualitySlider {
        case 0..<0.33: return .fast
        case 0.33..<0.66: return .balanced
        default: return .quality
        }
    }

    // MARK: - Resolved Values

    /// Resolves the selected system voice.
    var resolvedVoice: AVSpeechSynthesisVoice? {
        if !selectedVoiceID.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceID) {
            return voice
        }
        return bestAutoVoice()
    }

    /// Display name for the currently active engine/voice.
    var activeVoiceName: String {
        if selectedEngine.isLocalModel {
            let id = voice(for: selectedEngine)
            let label = selectedEngine.availableVoices.first { $0.id == id }?.label ?? id
            let name = label.components(separatedBy: " (").first ?? label
            return "\(selectedEngine.displayName) · \(name)"
        }
        if let model = availableVoices.first(where: { $0.id == selectedVoiceID }) {
            return model.shortName
        }
        if let auto = bestAutoVoice() {
            return "Auto — \(VoiceModel.from(auto).shortName)"
        }
        return "System (Auto)"
    }

    // MARK: - Init

    private init() {
        let storedQuality = UserDefaults.standard.double(forKey: "qualitySlider")
        self.qualitySlider = storedQuality == 0 ? 0.5 : storedQuality
        self.selectedVoiceID = UserDefaults.standard.string(forKey: "selectedVoiceID") ?? ""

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

        scanVoices()
    }

    // MARK: - Voice Discovery

    func scanVoices() {
        availableVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { lhs, rhs in
                if lhs.quality != rhs.quality {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }
            .map { VoiceModel.from($0) }
    }

    private func bestAutoVoice() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
        let wantPremium = qualitySlider > 0.3
        if wantPremium {
            if let v = voices.first(where: { $0.quality == .premium }) { return v }
            if let v = voices.first(where: { $0.quality == .enhanced }) { return v }
        }
        if let v = voices.first(where: { $0.quality == .enhanced }) { return v }
        return AVSpeechSynthesisVoice(language: "en-US")
    }
}
