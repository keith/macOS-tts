import SwiftUI

@main
struct SpeakTextApp: App {
    @State private var showSettings = false
    @State private var engine: SpeechEngine
    @State private var hotKeyManager = GlobalHotKeyManager()
    @State private var updater = AppUpdater.shared

    init() {
        // Writing to a TTS worker that has just exited must fail with an error,
        // not kill the app with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        if SelfTest.isRequested {
            SelfTest.run()
        }
        PythonEnvironment.shared.prepare()

        let speech = SpeechEngine()
        _engine = State(initialValue: speech)
        // Started here, not when the window appears: a launch can restore no
        // windows at all, and updates must still be checked.
        // Paused counts as busy too: don't interrupt someone mid-text.
        let updates = AppUpdater.shared
        updates.isBusy = {
            switch speech.state {
            case .generating, .speaking, .paused: return true
            case .idle, .error: return false
            }
        }
        updates.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine, hotKeyManager: hotKeyManager)
                .sheet(isPresented: $showSettings) {
                    SettingsSheet()
                }
                .toolbar {
                    if let version = updater.readyVersion {
                        ToolbarItem(placement: .automatic) {
                            Button("Restart to Update") { updater.restartToUpdate() }
                                .help("SpeakText \(version) is downloaded. Restart to install it (it also installs when you quit).")
                        }
                    }
                    ToolbarItem(placement: .automatic) {
                        Button(action: { showSettings.toggle() }) {
                            Image(systemName: "gearshape")
                        }
                        .keyboardShortcut(",", modifiers: .command)
                        .help("Settings (⌘,)")
                    }
                }
                .onAppear {
                    hotKeyManager.configure(
                        engine: engine,
                        settings: TTSSettings.shared
                    )
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 640, height: 480)
        .commands {
            CommandGroup(after: .appInfo) {
                if updater.readyVersion != nil {
                    Button("Restart to Install Update…") { updater.restartToUpdate() }
                } else {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") { showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
