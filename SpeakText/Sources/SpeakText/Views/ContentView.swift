import SwiftUI

struct ContentView: View {
    var engine: SpeechEngine
    var hotKeyManager: GlobalHotKeyManager
    @State private var text = ""
    @State private var showLog = false
    /// The editor's caret or selection: where "Speak from here" starts.
    @State private var selection = NSRange(location: 0, length: 0)
    /// What is being spoken from the editor, and where it starts in the text.
    @State private var origin: SpeechOrigin?
    /// The user clicked somewhere else while paused: Play starts from there
    /// instead of resuming.
    @State private var movedWhilePaused = false
    private let settings = TTSSettings.shared
    private let pyEnv = PythonEnvironment.shared

    /// Speech started from the editor: the spoken text, where it starts in the
    /// editor text, and the editor text at that moment.
    struct SpeechOrigin: Equatable {
        let spoken: String
        let offset: Int
        let editorText: String
    }

    /// Where Speak would start right now (whole text, a clicked word, or a selection).
    private var start: SpeechStart? {
        SpeechStart.resolve(in: text, selection: selection)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Main text editor area; highlights the word being spoken.
            // Return speaks (from the clicked word, if any), Shift+Return
            // inserts a newline.
            HighlightingTextEditor(
                text: $text,
                highlight: Self.highlightRange(in: text, origin: origin, engine: engine),
                onSubmit: speakText,
                onSelectionChange: { range in
                    selection = range
                    if engine.state == .paused { movedWhilePaused = true }
                }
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
            if newState != .paused {
                movedWhilePaused = false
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
                Text("Press Return to speak. Click a word to start from it.")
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
            Text(playFromClick
                 ? "Paused. Play starts from the word you clicked"
                 : "Paused. Press Return or Resume to continue")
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
                if playFromClick {
                    Button { speakText() } label: {
                        Label("Play from here", systemImage: "play.fill")
                    }
                    .help("Start from the word you clicked (or press Return)")
                } else {
                    Button { engine.togglePause() } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .help("Continue from where it paused (or press Return)")
                }
                stopButton(title: "Stop")
            case .generating:
                stopButton(title: "Cancel")
            case .idle, .error:
                Button { speakText() } label: {
                    Label(start?.isPartial == true ? "Speak from here" : "Speak", systemImage: "play.fill")
                }
                .help(start?.isPartial == true
                      ? "Speak from the word you clicked, or the selection (or press Return)"
                      : "Speak the text (or press Return). Click a word first to start from it.")
                .disabled(start == nil)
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

    /// Where in the editor's text the word being spoken is. Speech started from
    /// the editor knows its own offset (it may start mid-text, from a clicked
    /// word) and is shown only while the text is unchanged. Other speech (the
    /// global hotkey) is shown if the same text happens to be in the editor.
    static func highlightRange(in editorText: String, origin: SpeechOrigin?,
                               engine: SpeechEngine) -> NSRange? {
        guard let spoken = engine.spokenText,
              let word = engine.spokenRange,
              word.location != NSNotFound,
              NSMaxRange(word) <= (spoken as NSString).length
        else { return nil }
        let base: Int
        if let origin, origin.spoken == spoken {
            guard origin.editorText == editorText else { return nil }  // edited since
            base = origin.offset
        } else {
            let found = (editorText as NSString).range(of: spoken)
            guard found.location != NSNotFound else { return nil }
            base = found.location
        }
        return NSRange(location: base + word.location, length: word.length)
    }

    // MARK: - Actions

    /// Paused, and the user has since clicked somewhere: Play starts there.
    private var playFromClick: Bool {
        engine.state == .paused && movedWhilePaused && start != nil
    }

    private func speakText() {
        guard let start else { return }
        // Return on paused, unchanged text without a new click resumes from
        // the same spot.
        if engine.state == .paused && !movedWhilePaused && origin?.editorText == text {
            engine.togglePause()
            return
        }
        origin = SpeechOrigin(spoken: start.text, offset: start.offset, editorText: text)
        movedWhilePaused = false
        engine.speak(start.text, settings: settings)
    }
}

#Preview {
    ContentView(engine: SpeechEngine(), hotKeyManager: GlobalHotKeyManager())
}
