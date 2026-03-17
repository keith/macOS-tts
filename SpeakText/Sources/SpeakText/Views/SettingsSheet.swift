import AVFoundation
import KeyboardShortcuts
import SwiftUI

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let settings = TTSSettings.shared
    @State private var installedModels: [String: Bool] = [:]
    @State private var isCheckingModels = false
    @State private var accessibilityGranted = AccessibilityService.isAccessibilityEnabled

    /// Group system voices by quality tier.
    private var voicesByTier: [(tier: String, voices: [VoiceModel])] {
        let grouped = Dictionary(grouping: settings.availableVoices) { $0.qualityTier }
        return ["Premium", "Enhanced", "Default"].compactMap { tier in
            guard let voices = grouped[tier], !voices.isEmpty else { return nil }
            return (tier: tier, voices: voices)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Settings")
                .font(.title2.bold())
                .padding(.top, 24)
                .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    globalHotKeySection
                    Divider()
                    enginePickerSection
                    Divider()

                    if settings.selectedEngine == .system {
                        systemVoiceSection
                        Divider()
                    } else {
                        localModelInfoSection
                        Divider()
                    }

                    qualitySliderSection
                    Divider()
                    configSection
                    Divider()
                    aboutSection
                }
                .padding(.horizontal, 24)
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 700)
        .onAppear {
            settings.scanVoices()
            checkModels()
            accessibilityGranted = AccessibilityService.isAccessibilityEnabled
        }
    }

    // MARK: - Global Hotkey

    @ViewBuilder
    private var globalHotKeySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Global Hotkey")
                .font(.headline)

            HStack {
                Text("Speak selected text:")
                KeyboardShortcuts.Recorder("", name: .speakSelection)
            }

            Text("Press this shortcut from any app to speak the currently selected text. Works system-wide.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Accessibility permission status
            HStack(spacing: 6) {
                Image(systemName: accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(accessibilityGranted ? .green : .orange)

                if accessibilityGranted {
                    Text("Accessibility permission granted")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Accessibility permission required to read selected text from other apps")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if !accessibilityGranted {
                HStack {
                    Button("Grant Accessibility Permission") {
                        AccessibilityService.requestAccessibility()
                        // Recheck after a short delay
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            accessibilityGranted = AccessibilityService.isAccessibilityEnabled
                        }
                    }

                    Button("Open System Settings") {
                        AccessibilityService.openAccessibilitySettings()
                    }
                    .buttonStyle(.link)
                }
            }

            Button("Refresh Permission Status") {
                accessibilityGranted = AccessibilityService.isAccessibilityEnabled
            }
            .font(.caption)
            .buttonStyle(.link)
        }
    }

    // MARK: - Engine Picker

    @ViewBuilder
    private var enginePickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TTS Engine")
                .font(.headline)

            Picker("Engine", selection: Bindable(settings).selectedEngine) {
                Section("Built-in") {
                    Text(TTSEngineKind.system.displayName)
                        .tag(TTSEngineKind.system)
                }

                Section("Local AI Models") {
                    ForEach(TTSEngineKind.allCases.filter(\.isLocalModel), id: \.self) { engine in
                        HStack {
                            Text(engine.displayName)
                            if let installed = installedModels[engine.pythonModelID] {
                                Text(installed ? "Installed" : "Not Installed")
                                    .foregroundStyle(installed ? .green : .secondary)
                            }
                        }
                        .tag(engine)
                    }
                }
            }
            .pickerStyle(.radioGroup)

            Text(settings.selectedEngine.modelDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            if settings.selectedEngine.isLocalModel {
                let modelID = settings.selectedEngine.pythonModelID
                if installedModels[modelID] == false {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("This model is not installed. Run the setup script or install via pip.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .padding(.top, 2)
                }
            }

            HStack {
                Button("Check Installed Models") {
                    checkModels()
                }
                .disabled(isCheckingModels)

                if isCheckingModels {
                    ProgressView()
                        .scaleEffect(0.5)
                }
            }
            .padding(.top, 4)
        }
    }

    // MARK: - System Voice Picker

    @ViewBuilder
    private var systemVoiceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("System Voice")
                    .font(.headline)
                Spacer()
                Text("\(settings.availableVoices.count) voices")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Voice", selection: Bindable(settings).selectedVoiceID) {
                Text("Auto (best for quality setting)")
                    .tag("")

                ForEach(voicesByTier, id: \.tier) { group in
                    Section(header: Text(tierLabel(group.tier))) {
                        ForEach(group.voices) { voice in
                            Text(voice.displayName)
                                .tag(voice.id)
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    // MARK: - Local Model Info

    @ViewBuilder
    private var localModelInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Model Voice")
                .font(.headline)

            TextField("Voice variant", text: Bindable(settings).localModelVoice)
                .textFieldStyle(.roundedBorder)

            Text("Voice variant name passed to the model. Use \"default\" for the model's default voice. Available variants depend on the model.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !settings.selectedEngine.pipPackages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Install command:")
                        .font(.caption.bold())
                    Text("pip install \(settings.selectedEngine.pipPackages.joined(separator: " "))")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(6)
                        .background(.quaternary)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .padding(.top, 4)
            }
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
                    Text("Engine:")
                        .foregroundStyle(.secondary)
                    Text(settings.selectedEngine.displayName)
                }
                GridRow {
                    Text("Active voice:")
                        .foregroundStyle(.secondary)
                    Text(settings.activeVoiceName)
                }
                if settings.selectedEngine == .system {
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
                } else {
                    GridRow {
                        Text("Model speed:")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.2fx", settings.localModelSpeed))
                    }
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
                SpeakText supports both macOS built-in voices and local AI \
                models. Built-in voices use Apple's Neural Engine on Apple \
                Silicon. Local AI models run via Python and offer different \
                quality/speed characteristics.

                Use the global hotkey to speak selected text from any app. \
                Grant Accessibility permission so SpeakText can read the \
                selection.

                Tip: Use Shift+Enter to insert a newline without triggering speech.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private func tierLabel(_ tier: String) -> String {
        switch tier {
        case "Premium": return "Premium (Neural AI)"
        case "Enhanced": return "Enhanced"
        default: return "Default (Fastest)"
        }
    }

    private func checkModels() {
        isCheckingModels = true
        Task {
            let runner = LocalModelRunner()
            let result = await runner.checkAvailableModels()
            await MainActor.run {
                installedModels = result
                isCheckingModels = false
            }
        }
    }
}

#Preview {
    SettingsSheet()
}
