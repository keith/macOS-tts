import AppKit
import Observation
import Sparkle

/// Automatic updates from the private update server (see update-server/).
///
/// Policy: checking and downloading are always on and never ask permission.
/// Once an update is downloaded, the user is asked before the app restarts;
/// if they choose "Later", it installs the next time the app quits.
///
/// The updater only runs in builds that carry both `SUFeedURL` and
/// `SUPublicEDKey` in Info.plist (bundle.sh adds them from the
/// SPEAKTEXT_FEED_URL and SPEAKTEXT_ED_PUBLIC_KEY variables); local and
/// unconfigured builds never check.
@MainActor
@Observable
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    /// The updater is configured and running.
    private(set) var isEnabled = false
    /// A downloaded update waiting for a restart, e.g. "1.4.0".
    private(set) var readyVersion: String?

    /// Whether speech is playing; the restart prompt waits until it isn't.
    @ObservationIgnored var isBusy: @MainActor () -> Bool = { false }

    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var installNow: (() -> Void)?
    @ObservationIgnored private var promptTimer: Timer?
    @ObservationIgnored private var promptOpen = false

    /// `--update-self-test`: install and relaunch as soon as an update is
    /// downloaded, without asking. Used by CI's end-to-end update test.
    private static let installWithoutAsking = CommandLine.arguments.contains("--update-self-test")

    /// How long "Later" waits before asking again (the update also installs on quit).
    private static let remindAfter: TimeInterval = 24 * 60 * 60

    static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        return !feed.isEmpty && !key.isEmpty && Bundle.main.bundleURL.pathExtension == "app"
    }

    func start() {
        guard updater == nil, Self.isConfigured else { return }
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try updater.start()
        } catch {
            NSLog("SpeakText updater failed to start: \(error.localizedDescription)")
            return
        }
        // Always on, whatever an older version or `defaults write` stored.
        updater.automaticallyChecksForUpdates = true
        updater.automaticallyDownloadsUpdates = true
        self.updater = updater
        isEnabled = true
        // Sparkle schedules hourly checks (SUScheduledCheckInterval); also check now.
        updater.checkForUpdatesInBackground()
    }

    /// "Check for Updates…": a user-initiated check, with Sparkle's own window.
    func checkForUpdates() {
        if readyVersion != nil {
            askToRestart()
        } else {
            updater?.checkForUpdates()
        }
    }

    var canCheckForUpdates: Bool { isEnabled }

    /// Installs the downloaded update and relaunches.
    func restartToUpdate() {
        guard let installNow else { return }
        promptTimer?.invalidate()
        installNow()
    }

    // MARK: - Restart prompt

    private func updateIsReady(version: String, install: @escaping () -> Void) {
        readyVersion = version
        installNow = install
        if Self.installWithoutAsking {
            NSLog("SpeakText update self-test: installing \(version) now")
            install()
            return
        }
        askToRestart()
    }

    /// Asks once nothing is being spoken; re-checks every 30 seconds until then.
    private func askToRestart() {
        promptTimer?.invalidate()
        guard readyVersion != nil, !promptOpen else { return }
        if isBusy() {
            schedulePrompt(after: 30)
            return
        }
        showPrompt()
    }

    private func schedulePrompt(after seconds: TimeInterval) {
        promptTimer?.invalidate()
        promptTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.askToRestart() }
        }
    }

    private func showPrompt() {
        guard let version = readyVersion else { return }
        let alert = NSAlert()
        alert.messageText = "SpeakText \(version) is ready to install"
        alert.informativeText = "SpeakText needs to restart to finish updating. If you choose Later, the update installs the next time you quit."
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")
        promptOpen = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.promptOpen = false
                if response == .alertFirstButtonReturn {
                    self.restartToUpdate()
                } else {
                    self.schedulePrompt(after: Self.remindAfter)
                }
            }
        }
        if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            finish(alert.runModal())
        }
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// Called once an automatically downloaded update is ready. Returning true
    /// takes over the install: Sparkle shows nothing, and the app decides when
    /// to call the handler (it still installs on quit regardless).
    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            self.updateIsReady(version: version, install: immediateInstallHandler)
        }
        return true
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let message = error.localizedDescription
        NSLog("SpeakText updater: \(message)")
    }
}
