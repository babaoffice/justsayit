import AppKit

/// Push-to-talk on one modifier key (Right Option by default, keyCode 61; see `ModifierKey`). Press and hold = onPress,
/// release = onRelease. If any other key or modifier is used while it is held, onCancel fires instead, so ⌥-shortcuts
/// still work. (Custom combinations go through `CarbonHotkey` instead.)
///
/// PRIVACY: this listens to every key press on the Mac (that is what Input Monitoring allows), so it is written to
/// learn as little as possible. `keyDown` is listened to only while the dictation key is held down. A `keyDown` event is used only as the fact "some key was pressed": nothing else of it
/// (key code, characters) is ever read, kept, logged or passed on. `flagsChanged` is read only for the key code and
/// the modifier flags. No event is stored anywhere. Keep it that way: do not add `characters`,
/// `charactersIgnoringModifiers` or a keyDown `keyCode` to this file.
final class HotkeyMonitor {
  var onPress: () -> Void = {}
  var onRelease: () -> Void = {}
  var onCancel: () -> Void = {}

  /// Which key is the dictation key. Change it only while stopped (`stop()`, set, `start()`).
  var key: ModifierKey = .rightOption
  private var held = false { didSet { if held != oldValue { watchKeys(held) } } }
  /// While idle only `flagsChanged` is watched (modifier changes carry no typed character). The `keyDown` monitors
  /// exist only while the dictation key is held, so at all other times no key press reaches this class.
  private var flagMonitors: [Any] = []
  private var keyMonitors: [Any] = []

  func start() {
    guard flagMonitors.isEmpty else { return }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in self?.handle(e) }) {
      flagMonitors.append(g)
    }
    if let l = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in
      self?.handle(e)
      return e
    }) {
      flagMonitors.append(l)
    }
  }

  func stop() {
    for m in flagMonitors { NSEvent.removeMonitor(m) }
    flagMonitors = []
    held = false   // also removes the keyDown monitors
    watchKeys(false)
  }

  /// Adds (true) or removes (false) the `keyDown` monitors. Called when the key goes down / up, is cancelled or stopped.
  private func watchKeys(_ on: Bool) {
    if !on {
      for m in keyMonitors { NSEvent.removeMonitor(m) }
      keyMonitors = []
      return
    }
    guard keyMonitors.isEmpty else { return }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in self?.handle(e) }) {
      keyMonitors.append(g)
    }
    if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
      self?.handle(e)
      return e
    }) {
      keyMonitors.append(l)
    }
  }

  private func handle(_ e: NSEvent) {
    switch e.type {
    case .keyDown:
      keyPressed()   // the event itself goes no further
    case .flagsChanged:
      modifiersChanged(keyCode: e.keyCode, flags: e.modifierFlags)
    default:
      break
    }
  }

  private func keyPressed() {
    if held { held = false; onCancel() }
  }

  private func modifiersChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
    if keyCode == key.keyCode {
      let down = flags.rawValue & key.deviceMask != 0
      if down && !held {
        // The key pressed together with another modifier (e.g. ⌘) is a shortcut, not dictation.
        var others = flags.intersection([.command, .control, .shift, .option])
        switch key {
        case .rightOption, .leftOption: others.remove(.option)
        case .rightCommand: others.remove(.command)
        case .rightControl: others.remove(.control)
        case .rightShift: others.remove(.shift)
        case .fn: break
        }
        if others.isEmpty { held = true; onPress() }
      } else if !down && held {
        held = false
        onRelease()
      }
    } else if held {
      held = false
      onCancel()
    }
  }
}
