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

    /// Voice variant for local models.
    var localModelVoice: String {
        didSet { UserDefaults.standard.set(localModelVoice, forKey: "localModelVoice") }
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
            return selectedEngine.displayName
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
        self.localModelVoice = UserDefaults.standard.string(forKey: "localModelVoice") ?? "default"

        if let engineRaw = UserDefaults.standard.string(forKey: "selectedEngine"),
           let engine = TTSEngineKind(rawValue: engineRaw) {
            self.selectedEngine = engine
        } else {
            self.selectedEngine = TTSEngineKind.recommendedDefault
        }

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
