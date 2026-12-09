import JSICore
import SwiftUI

@main
struct JustSayItApp: App {
  @StateObject private var model = AppModel.shared
  @StateObject private var settings = Settings.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      RootView()
        .environmentObject(model)
        .environmentObject(settings)
        .onOpenURL { model.handle(url: $0) }
        .onChange(of: scenePhase) { _, phase in
          if phase == .active { model.refreshModelState() }
        }
    }
  }
}

/// Debug launch arguments (Debug builds only), used for screenshots and the recognition proof run:
///   -JSIDebugScreen onboarding|settings|download|handoff   start on that screen
///   -JSIDebugWav /path/file.wav                              run a WAV through on-device recognition, print + save the result
enum DebugArgs {
  #if DEBUG
  static var screen: String? { UserDefaults.standard.string(forKey: "JSIDebugScreen") }
  static var wav: String? { UserDefaults.standard.string(forKey: "JSIDebugWav") }
  /// -JSIDark YES: the whole app in dark mode (the keyboard follows).
  static var dark: Bool { UserDefaults.standard.bool(forKey: "JSIDark") }
  static var langs: [String] { (UserDefaults.standard.string(forKey: "JSIDebugLangs") ?? "yue,en").split(separator: ",").map(String.init) }
  #else
  static var screen: String? { nil }
  static var wav: String? { nil }
  static var dark: Bool { false }
  static var langs: [String] { [] }
  #endif
}

struct RootView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var settings: Settings
  @State private var showSettings = false
  @State private var showDownload = false

  var body: some View {
    ZStack {
      Theme.page.ignoresSafeArea()
      if !settings.onboarded || DebugArgs.screen == "onboarding" {
        OnboardingView()
      } else {
        HomeView(showSettings: $showSettings, showDownload: $showDownload)
      }
    }
    .tint(Theme.blue)
    .preferredColorScheme(DebugArgs.dark ? .dark : nil)
    .sheet(isPresented: $showSettings) {
      SettingsView().environmentObject(model).environmentObject(settings)
    }
    .sheet(isPresented: $showDownload) {
      ModelDownloadView().environmentObject(model)
    }
    .sheet(isPresented: $model.showLicence) {
      LicenceView().environmentObject(model).environmentObject(settings)
    }
    .fullScreenCover(isPresented: $model.showSessionHandoff) {
      SessionHandoffView().environmentObject(model)
    }
    .task {
      #if DEBUG
      switch DebugArgs.screen {
      case "settings": showSettings = true
      case "licence": model.showLicence = true
      case "download": showDownload = true
      case "handoff": model.handle(url: AppGroup.dictateURL)   // the real path: opens the mic session
      default: break
      }
      if UserDefaults.standard.bool(forKey: "JSIDebugSession") { await model.startSession() }   // a live session without the hand-off screen
      if let w = DebugArgs.wav {
        let out = await model.debugTranscribe(wav: URL(fileURLWithPath: w), languages: DebugArgs.langs)
        print("JSI-WAV-RESULT \(w.split(separator: "/").last ?? "") -> \(out)")
        try? out.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("wav-result.txt"),
                       atomically: true, encoding: .utf8)
      }
      #endif
    }
  }
}
