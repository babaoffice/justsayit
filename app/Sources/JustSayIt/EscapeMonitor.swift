import AppKit

/// Esc to cancel. Installed only while a dictation is recording or analysing, removed again the moment it ends, so
/// the rest of the time no key press is looked at by this class.
///
/// PRIVACY: this listens to every key press on the Mac while it is installed, so it is written to learn as little as
/// possible. It reads one thing from a key event: whether `keyCode` is 53 (Esc). It never reads `characters` or
/// `charactersIgnoringModifiers`, and keeps, logs and forwards nothing: no key data is stored anywhere. It does not
/// swallow Esc (the global monitor cannot, and the local one returns the event), so Esc still reaches the app in
/// front. Keep it that way: do not add `characters`, `charactersIgnoringModifiers` or any other key to this file.
@MainActor
final class EscapeMonitor {
  var onEscape: () -> Void = {}

  private let escapeKeyCode: UInt16 = 53
  private var monitors: [Any] = []

  var isActive: Bool { !monitors.isEmpty }

  func start() {
    guard monitors.isEmpty else { return }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
      let isEsc = e.keyCode == 53
      if isEsc { DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEscape() } } }
    }) {
      monitors.append(g)
    }
    // Our own windows (the card, the main window) are not covered by the global monitor.
    if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
      let isEsc = e.keyCode == 53
      if isEsc { MainActor.assumeIsolated { self?.onEscape() } }
      return e
    }) {
      monitors.append(l)
    }
  }

  func stop() {
    for m in monitors { NSEvent.removeMonitor(m) }
    monitors = []
  }
}
