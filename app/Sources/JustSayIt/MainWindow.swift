import AppKit
import JSICore
import JSIEngine
import SwiftUI

// MARK: - model

enum MainPage: String, CaseIterable, Identifiable {
  case home, history, dictionary, models, settings
  var id: String { rawValue }
  var title: String {
    switch self {
    case .home: return "Home"
    case .history: return "History"
    case .dictionary: return "Dictionary"
    case .models: return "Models"
    case .settings: return "Settings"
    }
  }
  var symbol: String {
    switch self {
    case .home: return "house"
    case .history: return "clock.arrow.circlepath"
    case .dictionary: return "character.book.closed"
    case .models: return "brain"
    case .settings: return "gearshape"
    }
  }
}

/// The status line: whether the models are ready, refreshed twice a second while the window is open.
@MainActor
final class StatusModel: ObservableObject {
  @Published var text = ""
  @Published var ready = false
  private let provider: () -> (text: String, ready: Bool)

  init(provider: @escaping () -> (text: String, ready: Bool)) {
    self.provider = provider
    refresh()
  }

  func refresh() {
    let s = provider()
    if s.text != text { text = s.text }
    if s.ready != ready { ready = s.ready }
  }
}

/// Everything the window shows, so a preview can hand it in-memory copies of every store.
@MainActor
final class MainModel: ObservableObject {
  @Published var page: MainPage = .home
  let history: HistoryStore
  let stats: StatsStore
  let vocab: VocabularyStore
  let status: StatusModel
  let mode: ModeModel
  let keys: HotkeySettings
  /// Recognition mode, providers and cleanup choice (Models page). The preview hands in its own, kept in a separate
  /// UserDefaults suite, so nothing it does reaches the real settings or Keychain.
  let config: ModelConfig
  /// False in the preview: nothing it does may reach the real data.
  let live: Bool
  /// The one-time "Which languages do you speak?" card: shown until a choice (or Skip) is saved.
  @Published var showLanguageSetup: Bool
  /// Non-nil while the voice check is open: the languages it compares Auto with.
  @Published var voiceCheckLanguages: [String]?

  init(history: HistoryStore, stats: StatsStore, vocab: VocabularyStore, status: StatusModel,
       mode: ModeModel, keys: HotkeySettings, config: ModelConfig = .shared, live: Bool) {
    self.history = history
    self.stats = stats
    self.vocab = vocab
    self.status = status
    self.mode = mode
    self.keys = keys
    self.config = config
    self.live = live
    // The preview never reads the real defaults: `--preview-firstrun` shows the card, `--preview-voicecheck=…` the check.
    showLanguageSetup = live ? !LanguagePreference.isSet() : CommandLine.arguments.contains("--preview-firstrun")
    if !live, CommandLine.arguments.contains(where: { $0.hasPrefix("--preview-voicecheck=") }) {
      voiceCheckLanguages = LanguageSettingsView.currentPreferred(live: false).isEmpty ? ["yue", "en"] : LanguageSettingsView.currentPreferred(live: false)
    }
  }

  static func shared() -> MainModel {
    MainModel(history: .shared, stats: .shared, vocab: VocabularyStore(),
              status: StatusModel { AppBridge.status() }, mode: .shared, keys: .shared, live: true)
  }
}

// MARK: - window

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
  static let shared: MainWindowController = {
    let c = MainWindowController(makeModel: { MainModel.shared() })
    // A normal app (Dock icon, menu bar, ⌘W) while the window is open; back to menu bar only when it closes.
    c.onVisibilityChange = { visible in NSApp.setActivationPolicy(visible ? .regular : .accessory) }
    return c
  }()

  fileprivate(set) var window: NSWindow?
  private var model: MainModel?
  private let makeModel: () -> MainModel
  /// Called with true when the window opens and false when it closes.
  var onVisibilityChange: (Bool) -> Void = { _ in }

  init(makeModel: @escaping () -> MainModel) { self.makeModel = makeModel }

  var frame: NSRect? { window?.frame }
  var snapshotView: NSView? { window?.contentView }
  var windowNumber: Int? { window?.windowNumber }
  var isVisible: Bool { window?.isVisible ?? false }

  /// Opens the window (or brings it to the front) on `page`, Home by default, and activates the app.
  func show(page: MainPage = .home) {
    let m = model ?? makeModel()
    model = m
    m.page = page
    m.vocab.reloadIfChanged()
    m.history.pruneExpired()   // retention holds even if the window was last opened days ago
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                       styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                       backing: .buffered, defer: false)
      w.title = "JustSayIt"
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.contentViewController = NSHostingController(rootView: MainView(model: m))
      w.setContentSize(NSSize(width: 980, height: 680))
      w.contentMinSize = NSSize(width: 820, height: 560)
      w.center()
      window = w
    }
    onVisibilityChange(true)
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) { onVisibilityChange(false) }
}

// MARK: - views

struct MainView: View {
  @ObservedObject var model: MainModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 0) {
      SidebarView(model: model)
        .frame(width: 208)
      Rectangle().fill(Theme.divider).frame(width: 1)
      ZStack {
        Theme.page
        page
          .id(model.page)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)))
      }
      .animation(reduceMotion ? nil : Theme.selection, value: model.page)
      .overlay { overlays }
    }
    .frame(minWidth: 820, minHeight: 560)
    .background(Theme.page)
    .ignoresSafeArea()
    .environmentObject(model)
    .environmentObject(model.history)
    .environmentObject(model.stats)
    .environmentObject(model.vocab)
    .environmentObject(model.mode)
    .environmentObject(model.keys)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      model.vocab.reloadIfChanged()
    }
  }

  /// The one-time language card and the voice check, centred over the page with a soft backdrop.
  @ViewBuilder private var overlays: some View {
    if model.voiceCheckLanguages != nil || model.showLanguageSetup {
      ZStack {
        Color.black.opacity(0.28)
        if let langs = model.voiceCheckLanguages {
          VoiceCheckView(languages: langs, live: model.live).transition(.opacity)
        } else {
          LanguageSetupCard().transition(.opacity)
        }
      }
      .transition(.opacity)
    }
  }

  @ViewBuilder private var page: some View {
    switch model.page {
    case .home: HomeView()
    case .history: HistoryView()
    case .dictionary: DictionaryView()
    case .models: ModelsView()   // pass `onTest:` here to connect the engine's connection test
    case .settings: SettingsView()
    }
  }
}

struct SidebarView: View {
  @ObservedObject var model: MainModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        SidebarLogo(status: model.status)
        Text("JustSayIt").font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
      }
      .padding(.leading, 16)
      .padding(.top, 46)
      .padding(.bottom, 22)

      VStack(spacing: 2) {
        ForEach(MainPage.allCases) { p in SidebarItem(page: p, model: model) }
      }
      .padding(.horizontal, 10)

      Spacer(minLength: 12)
      SidebarFooter(status: model.status)
    }
    .frame(maxHeight: .infinity)
    .background(Theme.sidebar)
  }
}

/// The logo, blinking its caret once when the engine becomes Ready.
struct SidebarLogo: View {
  @ObservedObject var status: StatusModel
  var body: some View { LogoMark(size: 32, ready: status.ready) }
}

struct SidebarItem: View {
  let page: MainPage
  @ObservedObject var model: MainModel
  @State private var hovering = false
  @State private var tick = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selected: Bool { model.page == page }

  var body: some View {
    Button { model.page = page } label: {
      HStack(spacing: 10) {
        Image(systemName: page.symbol)
          .font(.system(size: 15, weight: .medium))
          .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : tick)
          .foregroundStyle(selected ? Theme.blueText : Theme.ink2)
          .frame(width: 22)
        Text(page.title)
          .font(Theme.font(14, selected ? .semibold : .medium))
          .foregroundStyle(selected ? Theme.ink : Theme.ink2)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .frame(height: 36)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(selected ? Theme.card : (hovering ? Theme.hover : .clear))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .stroke(selected ? Theme.border : .clear, lineWidth: 1)
      )
      .shadow(color: selected ? Theme.shadow : .clear, radius: 3, x: 0, y: 1)
      .offset(x: hovering && !selected && !reduceMotion ? 2 : 0)
      .contentShape(Rectangle())
    }
    .buttonStyle(PressScaleStyle())
    .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
    .animation(reduceMotion ? nil : Theme.selection, value: selected)
    .onHover { hovering = $0 }
    .onChange(of: selected) { _, now in if now { tick += 1 } }
  }
}

struct SidebarFooter: View {
  @ObservedObject var status: StatusModel
  private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "circle.fill")
          .font(.system(size: 8))
          .foregroundStyle(status.ready ? Theme.green : Theme.blue)
          .symbolEffect(.pulse, options: .repeating, isActive: !status.ready && !reduceMotion)   // only while models really load
          .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : status.ready)
          .padding(.top, 5)
        Text(status.text.isEmpty ? "Starting…" : status.text)
          .textRole(.support, color: Theme.ink2, weight: .medium)
          .fixedSize(horizontal: false, vertical: true)
          .lineLimit(3)
      }
      Text("Version \(AppBridge.version)")
        .textRole(.support, color: Theme.ink3)
        .padding(.leading, 16)
    }
    .padding(.horizontal, 16)
    .padding(.bottom, 18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .onReceive(timer) { _ in status.refresh() }
  }
}

/// The title block every page starts with.
struct PageHeader<Trailing: View>: View {
  let title: String
  var subtitle: String?
  @ViewBuilder var trailing: Trailing

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).textRole(.title)
        if let subtitle { Text(subtitle).textRole(.body, color: Theme.ink2) }
      }
      Spacer(minLength: 12)
      trailing
    }
  }
}

extension PageHeader where Trailing == EmptyView {
  init(title: String, subtitle: String? = nil) {
    self.init(title: title, subtitle: subtitle) { EmptyView() }
  }
}

// MARK: - preview

/// `JustSayIt --preview-window [home|history|dictionary|models|settings] [light|dark] [--snap=DIR] [--size=WxH]`
///
/// Opens the main window with made-up data held in memory only: the stores are in-memory copies, so
/// `history.json`, `stats.json` and `vocab.txt` are never read or written. With `--snap=DIR` the window renders itself
/// to `DIR/<appearance>-<page>.png` and the process exits. `--check-stores` runs the scripted checks of the word count
/// and the history / stats maths and exits with 0 (all good) or 1.
@MainActor
enum MainWindowPreview {
  private static var controller: MainWindowController?

  static func run(args: [String]) -> Never {
    if args.contains("--check-stores") {
      let fails = StoreChecks.run()
      if fails.isEmpty { print("store checks: all passed") } else { fails.forEach { print("FAILED: \($0)") } }
      exit(fails.isEmpty ? 0 : 1)
    }
    let page = args.compactMap { MainPage(rawValue: $0) }.first ?? .home
    let dark = args.contains("dark")
    let snapDir = args.first { $0.hasPrefix("--snap=") }.map { String($0.dropFirst(7)) }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

    let model = sampleModel()
    let c = MainWindowController(makeModel: { model })
    controller = c
    c.show(page: page)
    if let size = args.first(where: { $0.hasPrefix("--size=") })?.dropFirst(7).split(separator: "x").compactMap({ Double($0) }),
       size.count == 2 {
      c.resize(to: NSSize(width: size[0], height: size[1]))
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      if let f = c.frame, let screen = NSScreen.screens.first {
        print("FRAME \(Int(f.minX)) \(Int(screen.frame.height - f.maxY)) \(Int(f.width)) \(Int(f.height)) window \(c.windowNumber ?? 0)")
        fflush(stdout)
      }
    }
    if let snapDir {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
        let tag = args.first { $0.hasPrefix("--snap-name=") }.map { "-" + $0.dropFirst(12) } ?? ""
        snapshot(c, to: "\(snapDir)/\(dark ? "dark" : "light")-\(page.rawValue)\(tag).png")
        UserDefaults(suiteName: previewSuite)?.removePersistentDomain(forName: previewSuite)
        exit(0)
      }
    }
    app.run()
    exit(0)
  }

  private static func snapshot(_ c: MainWindowController, to path: String) {
    guard let view = c.snapshotView, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
      print("snapshot failed"); return
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? png.write(to: URL(fileURLWithPath: path))
    print("SNAP \(path)")
    fflush(stdout)
  }

  private static let previewSuite = "com.kennylim.justsayit.preview.\(getpid())"

  /// The Models page's settings for a preview: a UserDefaults suite of its own (removed again when the snapshot is done),
  /// never the real settings. `--preview-models=local|cloud|server`, `--preview-provider=groq`, `--preview-cleanup=local|gemini`.
  private static func previewConfig() -> ModelConfig {
    let d = UserDefaults(suiteName: previewSuite)!
    d.removePersistentDomain(forName: previewSuite)
    let c = ModelConfig(defaults: d)
    func arg(_ prefix: String) -> String? { CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) } }
    switch arg("--preview-models=") {
    case "cloud": c.mode = .cloudAPI
    case "server": c.mode = .server
    case "justsayit": c.mode = .justsayitCloud
    default: break
    }
    if let p = arg("--preview-provider=").flatMap({ ModelProvider(rawValue: $0) }) { c.speechProvider = p }
    if let raw = arg("--preview-cleanup=") {
      if raw == "local" { c.cleanup = .local } else if let p = ModelProvider(rawValue: raw) { c.cleanup = .provider(p) }
    }
    return c
  }

  private static func sampleModel() -> MainModel {
    let cal = Calendar.current
    let now = Date()
    func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    let items: [(String, String, String, Double, Double)] = [
      ("各位同事早晨，今日 meeting 會喺三點喺 Central 開，記得帶埋 Claude Code 嘅 demo。第一部分係 launch plan，之後再逐步開放俾所有 beta users。", "yue", "spoken", 4, 14),
      ("Please send me the launch checklist before Friday, and let me know if anything is blocked.", "en", "written", 38, 7),
      ("下週一嘅產品 demo 已經準備好。", "zh", "written", 190, 3),
      ("Hi Mei, the client meeting has moved to Friday at three o'clock. Please send me the updated proposal before then, and thanks for covering for me. I will review the pricing slide tonight and share notes in the morning.", "en", "spoken", 300, 21),
      ("ChatDaddy 會先 roll out 俾 beta users。", "yue", "spoken", 24 * 60 + 80, 5),
      ("Remember to book the flights to Tokyo before the price goes up.", "en", "raw", 24 * 60 + 400, 5),
      ("今個星期五之前將自己負責嗰部分嘅 checklist 更新晒。", "yue", "spoken", 3 * 24 * 60, 6),
      ("The invoice was sent on Monday; I will chase it again next week.", "en", "written", 9 * 24 * 60, 6),
    ]
    var rows = items.map { HistoryItem(date: ago($0.3), text: $0.0, lang: $0.1, mode: $0.2, speechSeconds: $0.4) }
    // One row with a note, so the preview shows the marker and "Export test set…" is enabled.
    rows[2].trueLang = "yue"; rows[2].correctText = rows[2].text; rows[2].note = "Heard as Mandarin"; rows[2].annotatedAt = now
    // Recordings: the first rows have one (made-up: ids only, no audio file), plus a "re-run" result of the first row.
    let withAudio = Set(rows.prefix(4).map(\.id)).union([rows[6].id])
    rows.append(HistoryItem(date: ago(1), text: "各位同事早晨，今日 meeting 會喺三點喺 Central 開，記得帶埋 Claude Code 嘅 demo。第一部分係 launch plan，之後再逐步開放俾所有 beta users。",
                            lang: "yue", mode: "written", speechSeconds: 14, rerunOf: rows[0].id))
    // Never created or written: only gives the preview a place the "Play" button can point at.
    let nowhere = RecordingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("jsi-preview-\(getpid())-no-recordings"))
    let history = HistoryStore(url: nil, retention: .forever, items: rows, recordings: nowhere, recordingIds: withAudio, keepRecordings: true)

    var days: [DayStat] = []
    for offset in 0..<175 {
      let h = UInt32(truncatingIfNeeded: (offset &* 2_654_435_761) ^ 0x9E3779B9)
      let r = Double((h >> 8) % 1000) / 1000
      guard r > (offset < 12 ? 0.05 : 0.38) else { continue }
      let words = Int(120 + r * r * 2600)
      let d = cal.date(byAdding: .day, value: -offset, to: now)!
      days.append(DayStat(day: StatsMath.dayKey(d, calendar: cal), words: words, speechSeconds: Double(words) / 2.4, count: 2 + Int(r * 9)))
    }
    let stats = StatsStore(url: nil, days: days.sorted { $0.day < $1.day })

    let modeModel = ModeModel()
    modeModel.persist = false
    return MainModel(history: history, stats: stats,
                     vocab: VocabularyStore(inMemory: ["JustSayIt", "Claude", "Claude Code", "ChatDaddy", "WhatsApp", "Dr.BaBa", "Kenny Lim", "Central", "BabaTerm"]),
                     status: StatusModel { ("Ready", true) }, mode: modeModel, keys: HotkeySettings(persist: false),
                     config: previewConfig(), live: false)
  }
}

extension MainWindowController {
  /// Preview helper: a window of exactly this content size.
  func resize(to size: NSSize) { window?.setContentSize(size) }
}
