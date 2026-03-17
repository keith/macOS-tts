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

/// A discovered voice available on this system.
struct VoiceModel: Identifiable, Hashable {
    let id: String          // AVSpeechSynthesisVoice.identifier
    let name: String        // e.g. "Ava"
    let language: String    // e.g. "en-US"
    let qualityTier: String // "Premium", "Enhanced", "Default"
    let quality: AVSpeechSynthesisVoiceQuality

    /// Human-readable label for the picker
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

    /// All English voices discovered on this system, sorted by quality (best first).
    private(set) var availableVoices: [VoiceModel] = []

    /// The identifier of the selected voice. Empty string = auto-select.
    var selectedVoiceID: String {
        didSet { UserDefaults.standard.set(selectedVoiceID, forKey: "selectedVoiceID") }
    }

    /// 0.0 = fastest/lowest quality, 1.0 = slowest/highest quality
    var qualitySlider: Double {
        didSet { UserDefaults.standard.set(qualitySlider, forKey: "qualitySlider") }
    }

    /// Speech rate. AVSpeechUtterance range: 0.0–1.0
    var speechRate: Float {
        Float(0.6 - 0.2 * qualitySlider)
    }

    /// Pitch multiplier (1.0 = normal)
    var pitchMultiplier: Float {
        Float(0.9 + 0.2 * qualitySlider)
    }

    var qualityPreset: QualityPreset {
        switch qualitySlider {
        case 0..<0.33: return .fast
        case 0.33..<0.66: return .balanced
        default: return .quality
        }
    }

    /// Resolves the selected voice, falling back to the best available.
    var resolvedVoice: AVSpeechSynthesisVoice? {
        if !selectedVoiceID.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceID) {
            return voice
        }
        // Auto: pick based on quality slider
        return bestAutoVoice()
    }

    /// The display name of the currently active voice.
    var activeVoiceName: String {
        if let model = availableVoices.first(where: { $0.id == selectedVoiceID }) {
            return model.shortName
        }
        if let auto = bestAutoVoice() {
            let model = VoiceModel.from(auto)
            return "Auto — \(model.shortName)"
        }
        return "Auto"
    }

    private init() {
        let stored = UserDefaults.standard.double(forKey: "qualitySlider")
        self.qualitySlider = stored == 0 ? 0.5 : stored
        self.selectedVoiceID = UserDefaults.standard.string(forKey: "selectedVoiceID") ?? ""
        scanVoices()
    }

    /// Rescans the system for available English voices.
    func scanVoices() {
        availableVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { lhs, rhs in
                // Sort by quality (premium > enhanced > default), then name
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
