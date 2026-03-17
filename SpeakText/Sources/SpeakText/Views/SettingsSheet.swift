import AVFoundation
import SwiftUI

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let settings = TTSSettings.shared

    /// Group voices by quality tier for the picker sections.
    private var voicesByTier: [(tier: String, voices: [VoiceModel])] {
        let grouped = Dictionary(grouping: settings.availableVoices) { $0.qualityTier }
        let order = ["Premium", "Enhanced", "Default"]
        return order.compactMap { tier in
            guard let voices = grouped[tier], !voices.isEmpty else { return nil }
            return (tier: tier, voices: voices)
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("Settings")
                .font(.title2.bold())

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    voicePickerSection
                    Divider()
                    qualitySliderSection
                    Divider()
                    configSection
                    Divider()
                    aboutSection
                }
            }

            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 480, height: 560)
        .onAppear { settings.scanVoices() }
    }

    // MARK: - Voice Picker

    @ViewBuilder
    private var voicePickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Voice Model")
                    .font(.headline)
                Spacer()
                Text("\(settings.availableVoices.count) voices available")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Voice", selection: Bindable(settings).selectedVoiceID) {
                Text("Auto (best for quality setting)")
                    .tag("")

                ForEach(voicesByTier, id: \.tier) { group in
                    Section(header: Text(tierDescription(group.tier))) {
                        ForEach(group.voices) { voice in
                            Text(voice.displayName)
                                .tag(voice.id)
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()

            Text("Premium voices use Apple's neural TTS engine on Apple Silicon for the most natural speech. Enhanced voices are high-quality but faster. Default voices are lightweight and fastest.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Quality Slider

    @ViewBuilder
    private var qualitySliderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Speed / Quality")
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
    }

    // MARK: - Config Details

    @ViewBuilder
    private var configSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Current Configuration")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Active voice:")
                        .foregroundStyle(.secondary)
                    Text(settings.activeVoiceName)
                }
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
            }
            .font(.caption)
        }
    }

    // MARK: - About

    @ViewBuilder
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("About")
                .font(.headline)

            Text("""
                SpeakText uses macOS text-to-speech voices that run entirely \
                on-device. On Apple Silicon, premium and enhanced voices use the \
                Neural Engine for natural-sounding AI-generated speech with no \
                internet connection required.

                Tip: Use Shift+Enter to insert a newline without triggering speech.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private func tierDescription(_ tier: String) -> String {
        switch tier {
        case "Premium": return "Premium (Neural AI)"
        case "Enhanced": return "Enhanced"
        default: return "Default (Fastest)"
        }
    }
}

#Preview {
    SettingsSheet()
}
