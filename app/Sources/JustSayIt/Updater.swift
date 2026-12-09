import AppKit
import Combine
import JSICore
import Sparkle

/// In-app updates with Sparkle 2. Beta testers get new versions from the beta site's feed (`SUFeedURL` in Info.plist,
/// filled in by tools/build-app.sh); the download is checked against the EdDSA key in `SUPublicEDKey` before anything
/// is installed. Nothing is installed without a click: `SUAutomaticallyUpdate` is false.
///
/// The app is a menu-bar (agent) app: it has no Dock icon and is normally not the active app, so every Sparkle window
/// is preceded by `NSApp.activate`, or the update dialog would open behind whatever the user is working in.
@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
  static let shared = AppUpdater()

  /// A copy built for the update test (bundle ID ends in ".updatetest", tools/release.sh with JSI_BUNDLE_ID): it runs
  /// ONLY Sparkle, with no engine, hotkey, history or permission prompts, so it can never touch a real user's files,
  /// not even after Sparkle relaunches it as the new version. The real app (com.kennylim.justsayit) is never affected.
  static let isUpdateTestCopy = Bundle.main.bundleIdentifier?.hasSuffix(".updatetest") == true

  /// False in a build without a feed or key (a build made without ~/.config/justsayit/update.key): the menu item and
  /// the Settings section say so instead of offering a button that cannot work.
  static let isConfigured: Bool = {
    let info = Bundle.main.infoDictionary ?? [:]
    return !((info["SUFeedURL"] as? String) ?? "").isEmpty && !((info["SUPublicEDKey"] as? String) ?? "").isEmpty
  }()

  /// True from the moment Sparkle is about to install and relaunch: the quit it causes must not ask "Quit JustSayIt?".
  /// Written from Sparkle's callbacks, read by the app delegate's terminate check (both on the main thread).
  nonisolated(unsafe) static var isInstallingUpdate = false

  private var controller: SPUStandardUpdaterController?
  private var started = false
  private var cancellables = Set<AnyCancellable>()

  @Published private(set) var canCheck = false
  @Published private(set) var lastCheck: Date?
  /// Mirrors Sparkle's own setting (kept by Sparkle in the app's defaults as SUEnableAutomaticChecks).
  @Published var automaticChecks = true {
    didSet {
      guard started, let updater = controller?.updater, updater.automaticallyChecksForUpdates != automaticChecks else { return }
      updater.automaticallyChecksForUpdates = automaticChecks
    }
  }

  /// The "1.2.3" shown in Settings and the menu.
  static var versionText: String { AppDelegate.version }

  override private init() {
    super.init()
    guard Self.isConfigured else { return }
    controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
  }

  /// Starts Sparkle (its scheduled checks begin). Not called from the UI preview, so the preview never uses the network.
  func start() {
    guard !started, let controller else { return }
    started = true
    let updater = controller.updater
    controller.startUpdater()
    automaticChecks = updater.automaticallyChecksForUpdates
    lastCheck = updater.lastUpdateCheckDate
    updater.publisher(for: \.canCheckForUpdates).receive(on: DispatchQueue.main).sink { [weak self] in self?.canCheck = $0 }.store(in: &cancellables)
    updater.publisher(for: \.lastUpdateCheckDate).receive(on: DispatchQueue.main).sink { [weak self] in self?.lastCheck = $0 }.store(in: &cancellables)
    if Self.isUpdateTestCopy { updater.checkForUpdatesInBackground() }   // the test does not wait for the daily schedule
  }

  /// "Check for Updates…" (menu) and "Check now" (Settings): the user asked, so the answer is always shown, in front.
  func checkNow() {
    guard started, let controller else { return }
    NSApp.activate(ignoringOtherApps: true)
    controller.checkForUpdates(nil)
  }

  // MARK: bring Sparkle's windows to the front (an agent app is never the active app on its own)

  nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

  /// A scheduled check found an update: show it now, in front, like a user-started one (this is a small private beta).
  nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { true }

  nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
    MainActor.assumeIsolated { if handleShowingUpdate { NSApp.activate(ignoringOtherApps: true) } }
  }

  nonisolated func standardUserDriverWillShowModalAlert() {
    MainActor.assumeIsolated { NSApp.activate(ignoringOtherApps: true) }
  }

  // MARK: an update is being installed: the quit that follows is Sparkle's, not the user's

  nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { Self.isInstallingUpdate = true }
  nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) { Self.isInstallingUpdate = true }
  /// If the install is abandoned (an error after "will install"), a later user Quit must ask again.
  nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    Self.isInstallingUpdate = false
    // Sparkle reports "no update found" and "cancelled by the user" as errors too (SUSparkleErrorDomain 1001, 4007, 4008): not problems.
    let ns = error as NSError
    if ns.domain == "SUSparkleErrorDomain", [1001, 4007, 4008].contains(ns.code) {
      DiagnosticsLog.shared.info(.update, "update check finished without an update", error: error)
    } else if (error as? URLError) != nil || ns.domain == NSURLErrorDomain {
      DiagnosticsLog.shared.warn(.update, "update check could not reach the server", error: error)   // offline: not our bug
    } else {
      DiagnosticsLog.shared.error(.update, "the update stopped with an error", error: error)
    }
  }

  nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    DiagnosticsLog.shared.info(.update, "update found: version \(item.displayVersionString)")
  }

  // MARK: update test copy only

  /// With automatic updates switched on (only ever the case in the test copy), install the staged update right away
  /// and relaunch, so the whole find, verify, install, relaunch chain can run with no one clicking.
  nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    guard Bundle.main.bundleIdentifier?.hasSuffix(".updatetest") == true else { return false }
    NSLog("JustSayIt update test: installing \(item.displayVersionString) now")
    DispatchQueue.main.async { immediateInstallHandler() }
    return true
  }
}
