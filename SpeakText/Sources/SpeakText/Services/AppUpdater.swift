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

    /// Logs to stderr and the system log (subsystem com.speaktext.app).
    nonisolated static func log(_ message: String) {
        NSLog("SpeakText updater: %@", message)
        FileHandle.standardError.write(Data("SpeakText updater: \(message)\n".utf8))
    }

    func start() {
        guard updater == nil else { return }
        guard Self.isConfigured else {
            Self.log("off (this build has no update feed or public key)")
            return
        }
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        // Always on, whatever an older version or `defaults write` stored.
        updater.automaticallyChecksForUpdates = true
        updater.automaticallyDownloadsUpdates = true
        do {
            try updater.start()
        } catch {
            Self.log("failed to start: \(error.localizedDescription)")
            return
        }
        self.updater = updater
        isEnabled = true
        Self.log("started; feed \(updater.feedURL?.absoluteString ?? "none")")
        // Sparkle checks on its own when a check is due (hourly, via
        // SUScheduledCheckInterval). Also check at every launch, once its own
        // start-up cycle has had a chance to begin.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak updater] in
            guard let updater, !updater.sessionInProgress else { return }
            updater.checkForUpdatesInBackground()
        }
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
            Self.log("self-test: installing \(version) now")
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

    nonisolated func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        Self.log("loaded the appcast (\(appcast.items.count) item(s))")
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Self.log("found \(item.displayVersionString) (build \(item.versionString))")
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        Self.log("no update: \((error as NSError).localizedDescription)")
    }

    nonisolated func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        Self.log("downloaded \(item.displayVersionString)")
    }

    nonisolated func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        Self.log("download of \(item.displayVersionString) failed: \(error.localizedDescription)")
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map { " (\($0.domain) \($0.code): \($0.localizedDescription))" } ?? ""
        Self.log("aborted: \(nsError.localizedDescription)\(underlying)")
    }
}
