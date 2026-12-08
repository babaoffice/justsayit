import Foundation

/// A single modifier key that can be the dictation key. Detected through `flagsChanged` key codes.
enum ModifierKey: String, CaseIterable {
  case rightOption, leftOption, rightCommand, rightControl, rightShift, fn

  var keyCode: UInt16 {
    switch self {
    case .rightOption: return 61
    case .leftOption: return 58
    case .rightCommand: return 54
    case .rightControl: return 62
    case .rightShift: return 60
    case .fn: return 63
    }
  }

  /// The device-dependent bit of the modifier flags that says this particular key is down.
  var deviceMask: UInt {
    switch self {
    case .rightOption: return 0x40       // NX_DEVICERALTKEYMASK
    case .leftOption: return 0x20        // NX_DEVICELALTKEYMASK
    case .rightCommand: return 0x10      // NX_DEVICERCMDKEYMASK
    case .rightControl: return 0x2000    // NX_DEVICERCTLKEYMASK
    case .rightShift: return 0x04        // NX_DEVICERSHIFTKEYMASK
    case .fn: return 0x800000            // NSEvent.ModifierFlags.function
    }
  }

  var name: String {
    switch self {
    case .rightOption: return "Right ⌥ Option"
    case .leftOption: return "Left ⌥ Option"
    case .rightCommand: return "Right ⌘ Command"
    case .rightControl: return "Right ⌃ Control"
    case .rightShift: return "Right ⇧ Shift"
    case .fn: return "Fn / Globe"
    }
  }

  var symbol: String {
    switch self {
    case .rightOption, .leftOption: return "⌥"
    case .rightCommand: return "⌘"
    case .rightControl: return "⌃"
    case .rightShift: return "⇧"
    case .fn: return "fn"
    }
  }
}

/// Modifiers of a custom shortcut (independent of AppKit and Carbon, converted at the edges).
struct ShortcutMods: OptionSet, Equatable {
  let rawValue: UInt8
  static let command = ShortcutMods(rawValue: 1)
  static let option = ShortcutMods(rawValue: 2)
  static let control = ShortcutMods(rawValue: 4)
  static let shift = ShortcutMods(rawValue: 8)

  /// In the order macOS writes them: ⌃⌥⇧⌘.
  var symbols: String {
    var s = ""
    if contains(.control) { s += "⌃" }
    if contains(.option) { s += "⌥" }
    if contains(.shift) { s += "⇧" }
    if contains(.command) { s += "⌘" }
    return s
  }

  /// Carbon's modifier bits (cmdKey 256, shiftKey 512, optionKey 2048, controlKey 4096).
  var carbon: UInt32 {
    var m: UInt32 = 0
    if contains(.command) { m |= 256 }
    if contains(.shift) { m |= 512 }
    if contains(.option) { m |= 2048 }
    if contains(.control) { m |= 4096 }
    return m
  }
}

/// What starts and ends a dictation: one modifier key (hold / tap, as before) or a custom combination such as ⌃⌥Space.
/// Pure Swift, so `--selftest-ui` can check storage, hints and validation.
enum DictationKey: Equatable {
  case modifier(ModifierKey)
  case custom(keyCode: UInt16, mods: ShortcutMods)

  static let `default` = DictationKey.modifier(.rightOption)

  var isCustom: Bool { if case .custom = self { return true } else { return false } }

  /// "⌥", "⌘", "fn", "⌃⌥Space": what the hints show.
  var symbol: String {
    switch self {
    case .modifier(let m): return m.symbol
    case .custom(let code, let mods): return mods.symbols + Self.keyName(code)
    }
  }

  /// The full name, for the settings list.
  var name: String {
    switch self {
    case .modifier(let m): return m.name
    case .custom: return "Custom shortcut (\(symbol))"
    }
  }

  /// "Hold ⌥ or tap ⌥ · Esc cancels".
  var helpLine: String {
    switch self {
    case .modifier: return "Hold \(symbol) or tap \(symbol) · Esc cancels"
    case .custom: return "Hold or tap \(symbol) · Esc cancels"
    }
  }

  /// The hint for the chosen recording style: menu, status line, Home. `helpLine` is the `.both` wording.
  func helpLine(style: RecordingStyle) -> String {
    switch style {
    case .both: return helpLine
    case .tap: return "Tap \(symbol) to start, tap again to finish · Esc cancels"
    case .hold: return "Hold \(symbol) to talk · Esc cancels"
    }
  }

  /// The overlay's second line while recording.
  func finishHint(handsFree: Bool) -> String {
    handsFree ? "Tap \(symbol) to finish · Esc to cancel" : "Release \(symbol) to finish · Esc to cancel"
  }

  // MARK: storage ("mod:61" or "custom:49:5")

  var storage: String {
    switch self {
    case .modifier(let m): return "mod:\(m.keyCode)"
    case .custom(let code, let mods): return "custom:\(code):\(mods.rawValue)"
    }
  }

  init?(storage: String) {
    let p = storage.split(separator: ":").map(String.init)
    if p.count == 2, p[0] == "mod", let code = UInt16(p[1]), let m = ModifierKey.allCases.first(where: { $0.keyCode == code }) {
      self = .modifier(m)
    } else if p.count == 3, p[0] == "custom", let code = UInt16(p[1]), let raw = UInt8(p[2]),
              Self.validateCustom(keyCode: code, mods: ShortcutMods(rawValue: raw)) == nil {
      self = .custom(keyCode: code, mods: ShortcutMods(rawValue: raw))
    } else {
      return nil
    }
  }

  // MARK: validation

  /// nil when the combination may be used, else the sentence to show.
  static func validateCustom(keyCode: UInt16, mods: ShortcutMods) -> String? {
    if keyCode == 53 { return "Esc cancels a dictation, so it can't be the shortcut." }
    if !mods.contains(.command) && !mods.contains(.option) && !mods.contains(.control) {
      return mods.isEmpty ? "Hold ⌘, ⌥ or ⌃ and press a key." : "Add ⌘, ⌥ or ⌃: Shift alone would block normal typing."
    }
    let hasOnlyCommand = mods.contains(.command) && !mods.contains(.option) && !mods.contains(.control)
    let reservedCommand: [UInt16: String] = [12: "Q", 13: "W", 8: "C", 9: "V", 7: "X", 6: "Z", 49: "Space", 48: "Tab", 4: "H", 46: "M", 0: "A"]
    if hasOnlyCommand, let k = reservedCommand[keyCode] {
      return "⌘\(k) is used by macOS and most apps. Pick another combination."
    }
    if mods == [.control] && keyCode == 49 { return "⌃Space switches the input language. Pick another combination." }
    return nil
  }

  /// US-layout names for the common keys (key codes do not change with the layout).
  static func keyName(_ code: UInt16) -> String {
    let table: [UInt16: String] = [
      0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E",
      15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-",
      28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
      42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`", 49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
      53: "Esc", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
      103: "F11", 111: "F12", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    return table[code] ?? "Key \(code)"
  }
}
