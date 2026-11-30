import SwiftUI

@main
struct SpeakTextApp: App {
    @State private var showSettings = false
    @State private var engine = SpeechEngine()
    @State private var hotKeyManager = GlobalHotKeyManager()

    init() {
        // Writing to a TTS worker that has just exited must fail with an error,
        // not kill the app with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        if SelfTest.isRequested {
            SelfTest.run()
        }
        PythonEnvironment.shared.prepare()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine, hotKeyManager: hotKeyManager)
                .sheet(isPresented: $showSettings) {
                    SettingsSheet()
                }
                .toolbar {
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
            CommandGroup(after: .appSettings) {
                Button("Settings…") { showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
