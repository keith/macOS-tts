import Foundation
import SwiftUI

/// Quality preset that trades speed for speech quality.
/// Maps to AVSpeechSynthesisVoice quality tiers and utterance parameters.
enum QualityPreset: String, CaseIterable, Identifiable {
    case fast = "Fast"
    case balanced = "Balanced"
    case quality = "Quality"

    var id: String { rawValue }
}

@Observable
final class TTSSettings {
    static let shared = TTSSettings()

    /// 0.0 = fastest/lowest quality, 1.0 = slowest/highest quality
    var qualitySlider: Double {
        didSet { UserDefaults.standard.set(qualitySlider, forKey: "qualitySlider") }
    }

    /// Speech rate multiplier. AVSpeechUtterance range: 0.0–1.0
    var speechRate: Float {
        // Map quality 0→1 to rate 0.6→0.4 (faster when quality is low)
        Float(0.6 - 0.2 * qualitySlider)
    }

    /// Pitch multiplier (1.0 = normal)
    var pitchMultiplier: Float {
        Float(0.9 + 0.2 * qualitySlider)
    }

    /// Whether to prefer the premium (neural) voice variant
    var preferPremiumVoice: Bool {
        qualitySlider > 0.3
    }

    var qualityPreset: QualityPreset {
        switch qualitySlider {
        case 0..<0.33: return .fast
        case 0.33..<0.66: return .balanced
        default: return .quality
        }
    }

    private init() {
        let stored = UserDefaults.standard.double(forKey: "qualitySlider")
        self.qualitySlider = stored == 0 ? 0.5 : stored
    }
}
