import AppKit
import JSICore
import ServiceManagement

/// "Run in background": a launch agent inside the app (Contents/Library/LaunchAgents/<bundle id>.agent.plist, written by
/// tools/build-app.sh) registered with SMAppService. launchd starts JustSayIt at login and starts it again if it crashes
/// (KeepAlive SuccessfulExit = false: a normal Quit exits 0 and stays quit). macOS lists it under System Settings →
/// General → Login Items & Extensions → Allow in the Background. Replaces the old "Launch at login" (SMAppService.mainApp).
@MainActor
enum BackgroundAgent {
  static let setUpKey = "backgroundAgentSetUp"

  static var service: SMAppService? {
    Bundle.main.bundleIdentifier.map { SMAppService.agent(plistName: "\($0).agent.plist") }
  }
  static var status: SMAppService.Status { service?.status ?? .notFound }
  static var isOn: Bool { status == .enabled || status == .requiresApproval }

  static func set(_ on: Bool) throws {
    guard let service else { return }
    if on { try service.register() } else { try service.unregister() }
  }

  /// Once per Mac, on the first launch of a version that has the agent: move an old "Launch at login" item over, and
  /// turn running in the background on (the person can turn it off in Settings or in System Settings).
  /// macOS shows its own "Background item added" notice. Only the real app calls this, never a preview or a check.
  static func setUpOnce(defaults: UserDefaults = .standard) {
    guard !defaults.bool(forKey: setUpKey), let service else { return }
    if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
    do {
      if service.status != .enabled { try service.register() }
      defaults.set(true, forKey: setUpKey)
    } catch {
      DiagnosticsLog.shared.warn(.app, "the background item could not be registered", error: error)
    }
  }

  /// Registering starts a second copy at once (RunAtLoad), and launchd starts the binary directly, so macOS's
  /// one-copy rule (LSMultipleInstancesProhibited) does not apply. A second copy brings the first forward and leaves
  /// with exit 0, which launchd treats as a normal quit. Called from main.swift before anything else starts.
  nonisolated static func isAnotherCopyRunning() -> Bool {
    guard let id = Bundle.main.bundleIdentifier else { return false }
    let me = ProcessInfo.processInfo.processIdentifier
    guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me && !$0.isTerminated })
    else { return false }
    other.activate()
    return true
  }
}
