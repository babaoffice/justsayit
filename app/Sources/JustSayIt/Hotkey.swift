import AppKit

/// Push-to-talk on one modifier key (Right Option by default, keyCode 61; see `ModifierKey`). Press and hold = onPress,
/// release = onRelease. If any other key or modifier is used while it is held, onCancel fires instead, so ⌥-shortcuts
/// still work. (Custom combinations go through `CarbonHotkey` instead.)
///
/// PRIVACY: this listens to every key press on the Mac (that is what Input Monitoring allows), so it is written to
/// learn as little as possible. A `keyDown` event is used only as the fact "some key was pressed": nothing else of it
/// (key code, characters) is ever read, kept, logged or passed on. `flagsChanged` is read only for the key code and
/// the modifier flags. No event is stored anywhere. Keep it that way: do not add `characters`,
/// `charactersIgnoringModifiers` or a keyDown `keyCode` to this file.
final class HotkeyMonitor {
  var onPress: () -> Void = {}
  var onRelease: () -> Void = {}
  var onCancel: () -> Void = {}

  /// Which key is the dictation key. Change it only while stopped (`stop()`, set, `start()`).
  var key: ModifierKey = .rightOption
  private var held = false
  private var monitors: [Any] = []

  func start() {
    guard monitors.isEmpty else { return }
    let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
    if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.handle(e) }) {
      monitors.append(g)
    }
    if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
      self?.handle(e)
      return e
    }) {
      monitors.append(l)
    }
  }

  func stop() {
    for m in monitors { NSEvent.removeMonitor(m) }
    monitors = []
    held = false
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
