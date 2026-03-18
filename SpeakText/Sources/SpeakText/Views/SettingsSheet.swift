import AVFoundation
import KeyboardShortcuts
import SwiftUI

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let settings = TTSSettings.shared
    private let pyEnv = PythonEnvironment.shared
    @State private var installedModels: [String: Bool] = [:]
    @State private var isCheckingModels = false
    @State private var isInstallingModel = false
    @State private var accessibilityGranted = AccessibilityService.isAccessibilityEnabled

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
                    pythonEnvSection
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
        .frame(width: 540, height: 740)
        .onAppear {
            settings.scanVoices()
            accessibilityGranted = AccessibilityService.isAccessibilityEnabled
            checkModels()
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

            Text("Press this shortcut from any app to speak the currently selected text.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Image(systemName: accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(accessibilityGranted ? Color.green : Color.orange)
                Text(accessibilityGranted
                     ? "Accessibility permission granted"
                     : "Accessibility permission required")
                    .font(.caption)
                    .foregroundStyle(accessibilityGranted ? Color.secondary : Color.orange)
            }

            if !accessibilityGranted {
                HStack {
                    Button("Grant Permission") {
                        AccessibilityService.requestAccessibility()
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
                                    .foregroundStyle(installed ? Color.green : Color.secondary)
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

            if settings.selectedEngine.isLocalModel {
                let modelID = settings.selectedEngine.pythonModelID
                let isInstalled = installedModels[modelID] == true

                if !isInstalled {
                    HStack(spacing: 8) {
                        Button("Install \(settings.selectedEngine.displayName)") {
                            installSelectedModel()
                        }
                        .disabled(isInstallingModel)

                        if isInstallingModel {
                            ProgressView()
                                .scaleEffect(0.5)
                            Text("Installing…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            HStack {
                Button("Check Installed Models") { checkModels() }
                    .disabled(isCheckingModels)
                if isCheckingModels {
                    ProgressView().scaleEffect(0.5)
                }
            }
            .padding(.top, 2)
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
        let voices = settings.selectedEngine.availableVoices
        VStack(alignment: .leading, spacing: 8) {
            Text("Model Voice")
                .font(.headline)

            if voices.isEmpty {
                TextField("Voice variant", text: Bindable(settings).localModelVoice)
                    .textFieldStyle(.roundedBorder)

                Text("Voice variant name passed to the model. Use \"default\" for the model's default voice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Voice", selection: Bindable(settings).localModelVoice) {
                    Text("Default").tag("default")
                    Divider()
                    ForEach(voices, id: \.id) { voice in
                        Text(voice.label).tag(voice.id)
                    }
                }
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

    // MARK: - Python Environment

    @ViewBuilder
    private var pythonEnvSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Python Environment")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("uv:")
                        .foregroundStyle(.secondary)
                    Text(FileManager.default.fileExists(atPath: pyEnv.uvPath)
                         ? pyEnv.uvPath : "Not found")
                }
                GridRow {
                    Text("Venv:")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        let ready = pyEnv.isVenvReady(for: settings.selectedEngine)
                        Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(ready ? Color.green : Color.secondary)
                        Text(ready ? "Ready" : "Not created")
                    }
                }
                GridRow {
                    Text("Path:")
                        .foregroundStyle(.secondary)
                    Text(pyEnv.venvDir(for: settings.selectedEngine).path)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.caption)

            // Status
            switch pyEnv.status {
            case .notSetup:
                EmptyView()
            case .creatingVenv:
                HStack(spacing: 4) {
                    ProgressView().scaleEffect(0.5)
                    Text("Creating virtual environment…")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            case .installing(let name):
                HStack(spacing: 4) {
                    ProgressView().scaleEffect(0.5)
                    Text("Installing \(name)…")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            case .ready:
                EmptyView()
            case .error(let msg):
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }

            // Install log (collapsible)
            if !pyEnv.installLog.isEmpty {
                DisclosureGroup("Install Log") {
                    ScrollView {
                        Text(pyEnv.installLog)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 120)
                    .background(.quaternary)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .font(.caption)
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
                SpeakText uses a bundled copy of uv to manage a dedicated \
                Python virtual environment for local AI models. Packages \
                are installed automatically when you select a model. The \
                venv is stored in ~/Library/Application Support/SpeakText/.

                Use the global hotkey to speak selected text from any app.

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
            let result = await pyEnv.checkInstalledModels()
            await MainActor.run {
                installedModels = result
                isCheckingModels = false
            }
        }
    }

    private func installSelectedModel() {
        isInstallingModel = true
        let engine = settings.selectedEngine
        Task {
            do {
                try await pyEnv.installPackages(for: engine)
                let result = await pyEnv.checkInstalledModels()
                await MainActor.run {
                    installedModels = result
                    isInstallingModel = false
                }
            } catch {
                await MainActor.run {
                    isInstallingModel = false
                }
            }
        }
    }
}

#Preview {
    SettingsSheet()
}
