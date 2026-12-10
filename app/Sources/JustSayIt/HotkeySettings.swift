import AppKit

/// The chosen dictation key: saved in UserDefaults (`dictationKey`), applied live by the app (no restart).
/// The settings page changes it through `select` / `reset` / the shortcut recorder; the app sets `apply`.
@MainActor
final class HotkeySettings: ObservableObject {
  static let shared = HotkeySettings()
  static let defaultsKey = "dictationKey"

  @Published private(set) var key: DictationKey
  /// The last problem to show under the picker (a refused shortcut, an inline validation error).
  @Published var error: String?
  @Published private(set) var recording = false
  /// Modifiers held right now while recording (live feedback).
  @Published private(set) var liveMods: ShortcutMods = []

  /// How the key starts / ends a recording (UserDefaults `recordingStyle`; default: tap to start, tap to finish).
  @Published var recordingStyle: RecordingStyle {
    didSet { if persist { UserDefaults.standard.set(recordingStyle.rawValue, forKey: RecordingStyle.defaultsKey) } }
  }

  /// A short ding when recording starts and the same sound backwards when it stops (UserDefaults `keySounds`; default on).
  @Published var keySounds: Bool {
    didSet { if persist { UserDefaults.standard.set(keySounds, forKey: Self.soundsKey) } }
  }
  static let soundsKey = "keySounds"

  /// The one line that tells how to dictate with the chosen key and style ("Tap ⌥ to start, tap again to finish · Esc cancels").
  /// The menu, the status line and Home's Shortcuts card all read this.
  var hintText: String { key.helpLine(style: recordingStyle) }

  /// Set by the app: makes a key live. Returns a sentence when the system refuses it.
  var apply: (DictationKey) -> String? = { _ in nil }
  /// Set by the app: pause / resume every dictation key while a new shortcut is being recorded.
  var onRecordingChange: (Bool) -> Void = { _ in }

  private let persist: Bool
  private var monitor: Any?

  init(persist: Bool = true) {
    self.persist = persist
    recordingStyle = persist ? (UserDefaults.standard.string(forKey: RecordingStyle.defaultsKey).flatMap(RecordingStyle.init(rawValue:)) ?? .default) : .default
    keySounds = persist ? (UserDefaults.standard.object(forKey: Self.soundsKey) as? Bool ?? true) : true
    key = persist ? (UserDefaults.standard.string(forKey: Self.defaultsKey).flatMap(DictationKey.init(storage:)) ?? .default) : .default
  }

  /// Makes `newKey` the dictation key. On a refusal the old key stays and `error` says why.
  func select(_ newKey: DictationKey) {
    error = nil
    let old = key
    if let refusal = apply(newKey) {
      error = refusal
      // While recording, every dictation key is paused (`onRecordingChange`): putting the old key back now would let
      // it start a dictation mid-recording. `stopRecording` re-applies the current key.
      if !recording { _ = apply(old) }
      return
    }
    key = newKey
    if persist { UserDefaults.standard.set(newKey.storage, forKey: Self.defaultsKey) }
  }

  func reset() {
    stopRecording()
    select(.default)
  }

  // MARK: recording a custom shortcut

  func startRecording() {
    guard !recording else { return }
    error = nil
    liveMods = []
    recording = true
    onRecordingChange(true)
    // Local only: sees key presses while this app's own window is in front, nothing else.
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
      guard let self else { return e }
      let isKeyDown = e.type == .keyDown, code = e.keyCode, flags = e.modifierFlags, repeated = e.type == .keyDown && e.isARepeat
      var swallow = false
      MainActor.assumeIsolated { swallow = self.handleRecorded(isKeyDown: isKeyDown, code: code, flags: flags, repeated: repeated) }
      return swallow ? nil : e
    }
  }

  func stopRecording() {
    guard recording else { return }
    if let m = monitor { NSEvent.removeMonitor(m) }
    monitor = nil
    recording = false
    liveMods = []
    onRecordingChange(false)
  }

  /// Returns true when the key press is ours (swallowed).
  private func handleRecorded(isKeyDown: Bool, code: UInt16, flags: NSEvent.ModifierFlags, repeated: Bool) -> Bool {
    let mods = Self.mods(from: flags)
    if !isKeyDown { liveMods = mods; return false }
    if repeated { return true }
    if code == 53 && mods.isEmpty { stopRecording(); return true }   // plain Esc: give up recording
    if let problem = DictationKey.validateCustom(keyCode: code, mods: mods) {
      error = problem
      return true
    }
    select(.custom(keyCode: code, mods: mods))
    if error == nil { stopRecording() }
    return true
  }

  static func mods(from flags: NSEvent.ModifierFlags) -> ShortcutMods {
    var m: ShortcutMods = []
    if flags.contains(.command) { m.insert(.command) }
    if flags.contains(.option) { m.insert(.option) }
    if flags.contains(.control) { m.insert(.control) }
    if flags.contains(.shift) { m.insert(.shift) }
    return m
  }
}
