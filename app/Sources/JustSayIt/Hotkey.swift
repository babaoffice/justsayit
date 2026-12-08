import AppKit

/// Push-to-talk on Right Option (keyCode 61). Press and hold = onPress, release = onRelease.
/// If any other key or modifier is used while it is held, onCancel fires instead, so ⌥-shortcuts still work.
final class HotkeyMonitor {
  var onPress: () -> Void = {}
  var onRelease: () -> Void = {}
  var onCancel: () -> Void = {}

  private let rightOptionKeyCode: UInt16 = 61
  private let deviceRightOptionMask: UInt = 0x40   // NX_DEVICERALTKEYMASK
  private var held = false
  private var monitors: [Any] = []

  func start() {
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

  private func handle(_ e: NSEvent) {
    switch e.type {
    case .keyDown:
      if held { held = false; onCancel() }
    case .flagsChanged:
      if e.keyCode == rightOptionKeyCode {
        let down = e.modifierFlags.rawValue & deviceRightOptionMask != 0
        if down && !held {
          // Right Option pressed together with another modifier (e.g. ⌘) is a shortcut, not dictation.
          let others = e.modifierFlags.intersection([.command, .control, .shift])
          if others.isEmpty { held = true; onPress() }
        } else if !down && held {
          held = false
          onRelease()
        }
      } else if held {
        held = false
        onCancel()
      }
    default:
      break
    }
  }
}
