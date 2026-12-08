import Foundation
import JSIEngine

/// What the main window needs from the running app (the window does not know the engine).
@MainActor
enum AppBridge {
  /// Model readiness for the window's status dot and text ("Ready", "Downloading models… 42%", "Ready – cleanup loading").
  /// `ready` is true once dictation works. Set by the app at launch; the preview leaves this default.
  static var status: () -> (text: String, ready: Bool) = { ("Ready", true) }
  /// Transcribes saved audio again (History "Run again", the voice check). Set by the app once the engine exists; nil in the
  /// preview. `languages`: nil = saved choice, [] = Auto.
  static var transcribe: (([Float], Mode, [String]?) async throws -> TranscriptionResult)?
  static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.3.0"
}

/// The cleanup mode (Spoken / Written / Raw), shared by the menu and the window. Changing it saves it in
/// UserDefaults and reads the new mode's prompts into the model (`onChange`, set by the app).
@MainActor
final class ModeModel: ObservableObject {
  static let shared = ModeModel()

  @Published var mode: Mode {
    didSet {
      guard mode != oldValue else { return }
      if persist { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
      onChange(mode)
    }
  }
  var onChange: (Mode) -> Void = { _ in }
  var persist = true

  init() { mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .spoken }
}
