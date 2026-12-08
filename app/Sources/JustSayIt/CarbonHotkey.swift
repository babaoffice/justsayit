import Carbon.HIToolbox
import Foundation

/// A system-wide shortcut through Carbon's `RegisterEventHotKey` (custom dictation shortcut, e.g. ⌃⌥Space).
/// The system delivers the press and the release to us and nobody else (the app in front never sees the keys), and
/// no Input Monitoring permission is needed. It is told nothing about any other key.
final class CarbonHotkey {
  var onPress: () -> Void = {}
  var onRelease: () -> Void = {}

  /// True between a press and its release: a repeated press event (key repeat) is not a new press.
  private var isDown = false
  private var hotKeyRef: EventHotKeyRef?
  private var handlerRef: EventHandlerRef?

  deinit { unregister() }

  var isRegistered: Bool { hotKeyRef != nil }

  /// False when the system refuses (for example another app already owns the combination).
  @discardableResult
  func register(keyCode: UInt16, mods: ShortcutMods) -> Bool {
    unregister()
    var types = [
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    let handler: EventHandlerUPP = { _, event, userData in
      guard let event, let userData else { return OSStatus(eventNotHandledErr) }
      let me = Unmanaged<CarbonHotkey>.fromOpaque(userData).takeUnretainedValue()
      switch GetEventKind(event) {
      case UInt32(kEventHotKeyPressed): if !me.isDown { me.isDown = true; me.onPress() }
      case UInt32(kEventHotKeyReleased): if me.isDown { me.isDown = false; me.onRelease() }
      default: return OSStatus(eventNotHandledErr)
      }
      return noErr
    }
    guard InstallEventHandler(GetApplicationEventTarget(), handler, 2, &types,
                              Unmanaged.passUnretained(self).toOpaque(), &handlerRef) == noErr else { return false }
    let id = EventHotKeyID(signature: OSType(0x4A53_4954), id: 1)   // 'JSIT'
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(UInt32(keyCode), mods.carbon, id, GetApplicationEventTarget(), 0, &ref)
    guard status == noErr, let ref else {
      if let h = handlerRef { RemoveEventHandler(h); handlerRef = nil }
      return false
    }
    hotKeyRef = ref
    return true
  }

  func unregister() {
    isDown = false
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    if let h = handlerRef { RemoveEventHandler(h); handlerRef = nil }
  }
}
