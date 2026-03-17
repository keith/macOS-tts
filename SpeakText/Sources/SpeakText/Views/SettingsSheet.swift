import SwiftUI
import AVFoundation

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let settings = TTSSettings.shared

    var body: some View {
        VStack(spacing: 20) {
            Text("Settings")
                .font(.title2.bold())

            // Quality / Speed slider
            VStack(alignment: .leading, spacing: 8) {
                Text("Voice Quality")
                    .font(.headline)

                HStack {
                    Image(systemName: "hare.fill")
                        .foregroundStyle(.secondary)
                    Slider(value: Bindable(settings).qualitySlider, in: 0...1, step: 0.01)
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Faster")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(settings.qualityPreset.rawValue)
                        .font(.caption.bold())
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("Higher Quality")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Technical details for current setting
            VStack(alignment: .leading, spacing: 6) {
                Text("Current Configuration")
                    .font(.headline)

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("Speech rate:")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.2f", settings.speechRate))
                    }
                    GridRow {
                        Text("Pitch:")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.2f", settings.pitchMultiplier))
                    }
                    GridRow {
                        Text("Voice tier:")
                            .foregroundStyle(.secondary)
                        Text(settings.preferPremiumVoice ? "Premium (Neural)" : "Standard")
                    }
                }
                .font(.caption)
            }

            Divider()

            // Available voices info
            VStack(alignment: .leading, spacing: 6) {
                Text("About")
                    .font(.headline)

                Text("""
                    SpeakText uses macOS neural text-to-speech voices that run \
                    locally on your Apple Silicon Mac. These voices are powered by \
                    on-device AI models and require no internet connection.

                    Higher quality settings use premium neural voices with slower \
                    speech rates for more natural-sounding output. Lower quality \
                    settings prioritize speed with faster speech rates.

                    Tip: Use Shift+Enter to insert a newline without triggering speech.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 420, height: 460)
    }
}

#Preview {
    SettingsSheet()
}
