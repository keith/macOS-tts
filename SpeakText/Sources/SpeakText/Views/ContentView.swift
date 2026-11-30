import SwiftUI

struct ContentView: View {
    var engine: SpeechEngine
    var hotKeyManager: GlobalHotKeyManager
    @State private var text = ""
    @State private var showLog = false
    private let settings = TTSSettings.shared
    private let pyEnv = PythonEnvironment.shared

    var body: some View {
        VStack(spacing: 0) {
            // Main text editor area; highlights the word being spoken.
            // Return speaks, Shift+Return inserts a newline.
            HighlightingTextEditor(
                text: $text,
                highlight: Self.highlightRange(in: text, engine: engine),
                onSubmit: speakText
            )
            .padding(4)

            // Log panel (collapsible)
            if showLog {
                Divider()
                logPanel
            }

            Divider()

            // Bottom status bar
            HStack(spacing: 12) {
                statusLabel

                if engine.state != .idle {
                    ProgressView(value: engine.progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 200)
                }

                Spacer()

                controlButtons
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(minWidth: 400, minHeight: 300)
        .onChange(of: engine.state) { _, newState in
            if case .error = newState, !pyEnv.installLog.isEmpty {
                showLog = true
            }
        }
        .onChange(of: pyEnv.status) { _, newStatus in
            switch newStatus {
            case .creatingVenv, .installing:
                showLog = true
            default:
                break
            }
        }
    }

    /// Maps pyEnv status to a user-facing label during setup phases.
    private var pyEnvStatusText: String? {
        switch pyEnv.status {
        case .creatingVenv: return "Creating Python environment…"
        case .installing(let name): return "Installing \(name)…"
        case .error(let msg): return msg
        default: return nil
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusLabel: some View {
        switch engine.state {
        case .idle:
            if let error = hotKeyManager.lastError {
                Text(error)
                    .foregroundStyle(.orange)
                    .font(.caption)
            } else {
                Text("Press Enter to speak")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
        case .generating:
            HStack(spacing: 4) {
                ProgressView()
                    .scaleEffect(0.5)
                Text(pyEnvStatusText ?? "Generating…")
                    .foregroundStyle(.blue)
                    .font(.caption)
            }
        case .speaking:
            HStack(spacing: 4) {
                Text("Speaking…")
                    .foregroundStyle(.green)
                    .font(.caption)
                if hotKeyManager.lastGrabbedText != nil {
                    Text("(from selection)")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
        case .paused:
            Text("Paused. Press Enter or Resume to continue")
                .foregroundStyle(.orange)
                .font(.caption)
        case .error(let msg):
            HStack(spacing: 4) {
                Text(msg)
                    .foregroundStyle(.red)
                    .font(.caption)
                    .lineLimit(1)
                    .help(msg)
                Button {
                    showLog.toggle()
                } label: {
                    Image(systemName: showLog ? "chevron.down" : "chevron.up")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help(showLog ? "Hide log" : "Show log")
            }
        }
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Log Output")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear") {
                    pyEnv.installLog = ""
                }
                .font(.caption)
                .buttonStyle(.borderless)
                Button {
                    showLog = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            ScrollViewReader { proxy in
                ScrollView {
                    Text(pyEnv.installLog.isEmpty ? "No output" : pyEnv.installLog)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                    Color.clear.frame(height: 1).id("logBottom")
                }
                .onChange(of: pyEnv.installLog) {
                    withAnimation {
                        proxy.scrollTo("logBottom", anchor: .bottom)
                    }
                }
            }
            .frame(maxHeight: 150)
            .background(.background.opacity(0.5))
        }
    }

    @ViewBuilder
    private var controlButtons: some View {
        Group {
            switch engine.state {
            case .speaking:
                Button { engine.togglePause() } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .help("Pause. Resume continues from the same spot.")
                stopButton(title: "Stop")
            case .paused:
                Button { engine.togglePause() } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .help("Continue from where it paused (or press Enter)")
                stopButton(title: "Stop")
            case .generating:
                stopButton(title: "Cancel")
            case .idle, .error:
                Button { speakText() } label: {
                    Label("Speak", systemImage: "play.fill")
                }
                .help("Speak the text (or press Enter)")
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .controlSize(.small)

        // Voice & quality indicator
        Text(settings.activeVoiceName)
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func stopButton(title: String) -> some View {
        Button { engine.stop() } label: {
            Label(title, systemImage: "stop.fill")
        }
        .help(title == "Cancel" ? "Cancel generating speech" : "Stop speaking")
    }

    // MARK: - Highlighting

    /// Where in the editor's text the word being spoken is, if the spoken text
    /// came from the editor (and hasn't been edited since). Text spoken from
    /// another app via the global hotkey isn't in the editor, so it isn't shown.
    static func highlightRange(in editorText: String, engine: SpeechEngine) -> NSRange? {
        guard let spoken = engine.spokenText,
              let word = engine.spokenRange,
              word.location != NSNotFound
        else { return nil }
        // The editor text is trimmed before speaking, so find where it starts.
        let base = (editorText as NSString).range(of: spoken)
        guard base.location != NSNotFound,
              NSMaxRange(word) <= base.length
        else { return nil }
        return NSRange(location: base.location + word.location, length: word.length)
    }

    // MARK: - Actions

    private func speakText() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Enter on paused, unchanged text resumes from the same spot.
        if engine.state == .paused && engine.spokenText == trimmed {
            engine.togglePause()
            return
        }
        engine.speak(trimmed, settings: settings)
    }
}

#Preview {
    ContentView(engine: SpeechEngine(), hotKeyManager: GlobalHotKeyManager())
}
