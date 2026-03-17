import SwiftUI

struct ContentView: View {
    var engine: SpeechEngine
    var hotKeyManager: GlobalHotKeyManager
    @State private var text = ""
    private let settings = TTSSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            // Main text editor area
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.visible)
                .padding(4)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    speakText()
                    return .handled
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
                Text("Generating…")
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
            Text("Paused")
                .foregroundStyle(.orange)
                .font(.caption)
        case .error(let msg):
            Text(msg)
                .foregroundStyle(.red)
                .font(.caption)
                .lineLimit(1)
                .help(msg)
        }
    }

    @ViewBuilder
    private var controlButtons: some View {
        if case .speaking = engine.state {
            pauseStopButtons
        } else if case .paused = engine.state {
            pauseStopButtons
        } else if case .generating = engine.state {
            Button(action: { engine.stop() }) {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.borderless)
            .help("Cancel")
        }

        // Voice & quality indicator
        Text(settings.activeVoiceName)
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private var pauseStopButtons: some View {
        Button(action: { engine.togglePause() }) {
            Image(systemName: engine.state == .paused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(.borderless)
        .help(engine.state == .paused ? "Resume" : "Pause")

        Button(action: { engine.stop() }) {
            Image(systemName: "stop.fill")
        }
        .buttonStyle(.borderless)
        .help("Stop")
    }

    // MARK: - Actions

    private func speakText() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.speak(trimmed, settings: settings)
    }
}

#Preview {
    ContentView(engine: SpeechEngine(), hotKeyManager: GlobalHotKeyManager())
}
