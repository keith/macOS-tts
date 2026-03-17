import SwiftUI

@main
struct SpeakTextApp: App {
    @State private var showSettings = false

    var body: some Scene {
        WindowGroup {
            ContentView()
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
