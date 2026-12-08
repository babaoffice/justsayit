import Foundation

/// Why macOS asked the app to quit, read from the `quit` Apple event's reason (`kAEQuitReason`, 'why?').
public enum QuitReason: Equatable, Sendable {
  /// ⌘Q, the menu item, the Dock: the user asked. (No reason attached, or `kAEQuitAll`.)
  case user
  /// Log out, restart or shut down: the system is going down and will not wait for a dialog.
  case system

  /// `code` is the four-character code of the reason, or nil when the event carries none.
  public init(appleEventReason code: UInt32?) {
    guard let code else { self = .user; return }
    switch code {
    case QuitReason.fourCC("logo"),   // kAELogOut
         QuitReason.fourCC("rlgo"),   // kAEReallyLogOut
         QuitReason.fourCC("rrst"),   // kAEShowRestartDialog
         QuitReason.fourCC("rsdn"),   // kAEShowShutdownDialog
         QuitReason.fourCC("rest"),   // kAERestart
         QuitReason.fourCC("shut"):   // kAEShutDown
      self = .system
    default:
      self = .user   // kAEQuitAll ('quia') and anything unknown: treat as the user's own quit
    }
  }

  static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
}

/// When the app may ask "Quit JustSayIt?" and what counts as confirming it. Pure, so it is unit-tested.
public enum QuitPolicy {
  /// A second ⌘Q within this many seconds of the first, while the alert is up, counts as "Quit".
  public static let doublePressWindow: TimeInterval = 1.5

  /// The confirm alert is for the user's own quit only. Never while Sparkle installs an update and relaunches, and
  /// never for logout / restart / shutdown (the system would kill the app anyway, and a dialog would block it).
  public static func shouldPrompt(reason: QuitReason, updating: Bool) -> Bool {
    reason == .user && !updating
  }

  /// True when the second ⌘Q (`now`) came soon enough after the first (`firstPress`) to count as confirming.
  public static func isDoubleQuit(firstPress: Date, now: Date) -> Bool {
    let dt = now.timeIntervalSince(firstPress)
    return dt >= 0 && dt <= doublePressWindow
  }
}
