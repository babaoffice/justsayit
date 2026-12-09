import AVFoundation
import AppKit
import JSICore
import SwiftUI

// First run: a card over the window with six short steps (Welcome, Permissions, Your key, Languages, Try it, Your plan).
// Shown once, to a fresh install only (FirstRun, News.swift). Skippable at any step; "Show onboarding again" is in
// Settings > About. `live` false (the preview) never reads or writes the real defaults, asks for no permission and opens
// no System Settings pane.

// MARK: - rules

@MainActor
enum OnboardingRules {
  static let stepCount = 6
  static let doneKey = "onboardingDone"

  /// The tour shows for a fresh install that has not finished or skipped it.
  static func shouldShow(_ d: UserDefaults) -> Bool {
    d.object(forKey: doneKey) == nil && FirstRun.isFresh(d)
  }

  /// "Downloading models… 42%" gives 0.42 (nil when the text has no percentage).
  static func downloadProgress(from text: String) -> Double? {
    guard let r = text.range(of: #"\d{1,3}\s*%"#, options: .regularExpression),
          let n = Double(text[r].filter(\.isNumber)) else { return nil }
    return min(max(n / 100, 0), 1)
  }

  /// True when the models are still being downloaded or loaded (the status line is not "Ready…").
  static func modelsBusy(statusText: String, ready: Bool) -> Bool { !ready }
}

// MARK: - the tour's state

@MainActor
final class OnboardingCenter: ObservableObject {
  @Published var visible: Bool
  @Published var step: Int
  /// Which way the last move went, so the next step slides in from the right side.
  @Published private(set) var forward = true

  let live: Bool
  private let defaults: UserDefaults?

  /// - Parameters:
  ///   - defaults: where "done" and the language choice are kept (nil: memory only, the preview).
  ///   - visible: the preview forces it; the real app asks `OnboardingRules.shouldShow`.
  init(live: Bool, defaults: UserDefaults? = nil, visible: Bool? = nil, step: Int = 0) {
    self.live = live
    let d = live ? (defaults ?? .standard) : defaults
    self.defaults = d
    self.visible = visible ?? (d.map { OnboardingRules.shouldShow($0) } ?? false)
    self.step = min(max(step, 0), OnboardingRules.stepCount - 1)
  }

  var isLast: Bool { step == OnboardingRules.stepCount - 1 }

  func next() {
    guard step < OnboardingRules.stepCount - 1 else { return }
    forward = true
    step += 1
  }

  func back() {
    guard step > 0 else { return }
    forward = false
    step -= 1
  }

  /// The tour is over (finished or skipped): never shown again on its own. A language not chosen yet stays on Auto, so the
  /// one-time language card does not come up right after.
  func finish() {
    visible = false
    guard let d = defaults else { return }
    d.set(true, forKey: OnboardingRules.doneKey)
    if !LanguagePreference.isSet(d) { LanguagePreference.save([], to: d) }
  }

  func skip() { finish() }

  /// "Show onboarding again" (Settings > About).
  func restart() {
    step = 0
    forward = true
    visible = true
  }

  func saveLanguages(_ codes: [String]) {
    guard let d = defaults else { return }
    LanguagePreference.save(codes, to: d)
  }
}

// MARK: - permissions

enum MicPermission: Equatable { case notDetermined, granted, denied }

struct PermissionSnapshot: Equatable {
  var mic: MicPermission
  var accessibility: Bool
  var allGranted: Bool { mic == .granted && accessibility }
}

/// The two permissions and whether they are on, polled while the Permissions step is on screen so a tick shows up by itself.
@MainActor
final class PermissionModel: ObservableObject {
  @Published private(set) var snapshot: PermissionSnapshot
  /// After the first "Allow" for Accessibility (macOS showed its prompt) the button opens the System Settings pane instead.
  @Published private(set) var askedAccessibility = false
  private let live: Bool
  private let read: () -> PermissionSnapshot
  private var timer: Timer?

  init(live: Bool, preview: PermissionSnapshot = PermissionSnapshot(mic: .granted, accessibility: false)) {
    self.live = live
    read = live ? { PermissionModel.readLive() } : { preview }
    snapshot = live ? PermissionModel.readLive() : preview
  }

  static func readLive() -> PermissionSnapshot {
    let mic: MicPermission
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: mic = .granted
    case .notDetermined: mic = .notDetermined
    default: mic = .denied
    }
    return PermissionSnapshot(mic: mic, accessibility: AXIsProcessTrusted())
  }

  func start() {
    stop()
    refresh()
    guard live else { return }
    let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  func refresh() {
    let s = read()
    if s != snapshot { snapshot = s }
  }

  private func openPane(_ anchor: String) {
    guard live, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
    NSWorkspace.shared.open(url)
  }

  func allowMicrophone() {
    guard live else { return }
    if snapshot.mic == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { openPane("Privacy_Microphone") }
  }

  func allowAccessibility() {
    guard live else { return }
    if askedAccessibility { openPane("Privacy_Accessibility") } else {
      askedAccessibility = true
      _ = Paster.isTrusted(prompt: true)
    }
  }
}

// MARK: - the layer over the window

/// The dimmed backdrop and the card; nothing is drawn while the tour is not visible.
struct OnboardingLayer: View {
  @ObservedObject var model: MainModel
  @ObservedObject var center: OnboardingCenter
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if center.visible {
        Color.black.opacity(0.34).ignoresSafeArea().transition(.opacity)
        OnboardingCard(model: model, center: center)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
      }
    }
    .animation(reduceMotion ? nil : Theme.panel, value: center.visible)
  }
}

// MARK: - the card

struct OnboardingCard: View {
  @ObservedObject var model: MainModel
  @ObservedObject var center: OnboardingCenter
  @ObservedObject private var status: StatusModel
  @ObservedObject private var keys: HotkeySettings
  @StateObject private var perms: PermissionModel
  @State private var languages: [String] = []
  @State private var languagesLoaded = false
  @State private var moreLanguages = false
  @State private var changingKey = false
  @State private var practice = ""
  @State private var celebrated = false
  @FocusState private var boxFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(model: MainModel, center: OnboardingCenter) {
    self.model = model
    self.center = center
    _status = ObservedObject(wrappedValue: model.status)
    _keys = ObservedObject(wrappedValue: model.keys)
    _perms = StateObject(wrappedValue: PermissionModel(live: model.live, preview: Self.previewPermissions()))
  }

  /// The card: the page grey in light mode, a touch lighter than the window in dark mode so its edge reads.
  private static let surface = Color(light: 0xF7F7F7, dark: 0x131824)
  static let width: CGFloat = 640
  static let height: CGFloat = 520

  private static func previewPermissions() -> PermissionSnapshot {
    switch LanguageSettingsView.previewArg("--preview-perms=") {
    case "both": return PermissionSnapshot(mic: .granted, accessibility: true)
    case "none": return PermissionSnapshot(mic: .notDetermined, accessibility: false)
    case "ax": return PermissionSnapshot(mic: .denied, accessibility: true)
    default: return PermissionSnapshot(mic: .granted, accessibility: false)
    }
  }

  private var holdStyle: Bool { keys.recordingStyle != .tap }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      VStack(spacing: 0) {
        ZStack {
          stepContent
            .id(center.step)
            .transition(reduceMotion ? .opacity : .asymmetric(
              insertion: .opacity.combined(with: .offset(x: center.forward ? 28 : -28)), removal: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        footer
      }
      Button("Skip") { center.skip() }
        .buttonStyle(SkipStyle(onHero: center.step == 0))
        .padding(.top, 14)
        .padding(.trailing, 16)
        .accessibilityLabel("Skip the tour")
    }
    .frame(width: Self.width, height: Self.height)
    .background(Self.surface)
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
    .shadow(color: Theme.shadow.opacity(3), radius: 30, x: 0, y: 12)
    .animation(reduceMotion ? nil : Theme.panel, value: center.step)
    .onAppear {
      loadLanguages()
      // Preview only (`--preview-practice=done`): the practice box already holds a dictated sentence.
      if !model.live, CommandLine.arguments.contains("--preview-changekey") { changingKey = true }
      if !model.live, LanguageSettingsView.previewArg("--preview-practice=") == "done" {
        practice = "Hello, this is my first note."
        celebrated = true
      }
    }
    .onDisappear { perms.stop(); keys.stopRecording() }
    .onChange(of: center.step) { _, s in
      if s == 1 { perms.start() } else { perms.stop() }
      if s != 2 { keys.stopRecording(); changingKey = false }
      if s == 4 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { boxFocused = true } }
    }
    .onChange(of: practice) { _, t in
      if !celebrated, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { celebrated = true }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Welcome to JustSayIt, step \(center.step + 1) of \(OnboardingRules.stepCount)")
  }

  @ViewBuilder private var stepContent: some View {
    switch center.step {
    case 0: welcome
    case 1: permissions
    case 2: yourKey
    case 3: languagesStep
    case 4: tryIt
    default: yourPlan
    }
  }

  // MARK: footer

  private var footer: some View {
    ZStack {
      HStack {
        if center.step > 0 {
          Button { center.back() } label: { Label("Back", systemImage: "chevron.left") }
            .buttonStyle(PillButtonStyle(kind: .neutral))
            .accessibilityLabel("Back")
        }
        Spacer()
        primaryButtons
      }
      ProgressDots(count: OnboardingRules.stepCount, current: center.step)
    }
    .padding(.horizontal, 24)
    .frame(height: 76)
  }

  @ViewBuilder private var primaryButtons: some View {
    if center.isLast {
      HStack(spacing: 10) {
        Button("See plans") { finish(openPlans: true) }
          .buttonStyle(PillButtonStyle(kind: .primary))
        Button { finish(openPlans: false) } label: { Text("Start free").frame(width: 120) }
          .buttonStyle(BigButtonStyle())
          .keyboardShortcut(.defaultAction)
          .accessibilityLabel("Start free")
      }
    } else {
      Button {
        if center.step == 3 { center.saveLanguages(languages) }
        center.next()
      } label: { Text(center.step == 0 ? "Get started" : "Continue").frame(width: 120) }
        .buttonStyle(BigButtonStyle())
        .keyboardShortcut(.defaultAction)
    }
  }

  private func finish(openPlans: Bool) {
    center.finish()
    if openPlans { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.plan.showUpgrade() } }
  }

  // MARK: step 1, welcome

  private var welcome: some View {
    VStack(spacing: 0) {
      ZStack {
        HeroBackground(greenOffset: CGSize(width: 210, height: 40), whiteOffset: CGSize(width: -190, height: -80))
        VStack(spacing: 22) {
          WelcomeMic()
          HeroWave().frame(height: 52).padding(.horizontal, 64)
        }
        .padding(.top, 6)
      }
      .frame(height: 266)
      .clipped()
      VStack(spacing: 10) {
        Text("Say it. Don't type.")
          .font(Theme.font(34, .bold))
          .foregroundStyle(Theme.ink)
        Text("Press a key, talk, and your words appear in any app.")
          .textRole(.body, color: Theme.ink2)
          .multilineTextAlignment(.center)
      }
      .padding(.top, 30)
      .padding(.horizontal, 40)
      Spacer(minLength: 0)
    }
  }

  // MARK: step 2, permissions

  private var permissions: some View {
    VStack(spacing: 22) {
      StepHeader(title: "Two permissions", subtitle: "So JustSayIt can hear you and type for you.")
      Spacer(minLength: 0)
      VStack(spacing: 12) {
        PermissionRow(symbol: "mic.fill", title: "Microphone", why: "To hear what you say.",
                      granted: perms.snapshot.mic == .granted,
                      action: perms.snapshot.mic == .notDetermined ? "Allow" : "Open Settings", perform: perms.allowMicrophone)
        PermissionRow(symbol: "keyboard", title: "Accessibility", why: "To type the text into the app you're in.",
                      granted: perms.snapshot.accessibility,
                      action: perms.askedAccessibility ? "Open Settings" : "Allow", perform: perms.allowAccessibility)
      }
      Group {
        if perms.snapshot.allGranted {
          Label("All set.", systemImage: "checkmark.circle.fill").textRole(.support, color: Theme.greenText, weight: .semibold)
        } else {
          Text("Both are needed for dictation. You can also turn them on later in System Settings.")
            .textRole(.support, color: Theme.ink3)
            .multilineTextAlignment(.center)
        }
      }
      .frame(height: 36)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 48)
    .padding(.top, 54)
  }

  // MARK: step 3, your key

  private var yourKey: some View {
    VStack(spacing: 16) {
      StepHeader(title: "Your key", subtitle: holdStyle ? "Hold it, talk, let go." : "Tap it, talk, tap again.")
      Spacer(minLength: 0)
      if changingKey {
        KeyChooser(settings: keys)
          .transition(.opacity)
      } else {
        KeyDemo(key: keys.key, hold: holdStyle)
          .frame(height: 190)
          .transition(.opacity)
      }
      HStack(spacing: 12) {
        ThemeSegmented(options: [(true, "Hold to talk"), (false, "Tap to start and stop")],
                       selection: Binding(get: { holdStyle }, set: { keys.recordingStyle = $0 ? .hold : .tap }), width: 300)
        Button {
          withAnimation(reduceMotion ? nil : Theme.panel) { changingKey.toggle() }
          if !changingKey { keys.stopRecording() }
        } label: { Label(changingKey ? "Done" : "Change key", systemImage: changingKey ? "checkmark" : "keyboard") }
          .buttonStyle(PillButtonStyle(kind: .primary))
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 48)
    .padding(.top, 54)
  }

  // MARK: step 4, languages

  private func loadLanguages() {
    guard !languagesLoaded else { return }
    languagesLoaded = true
    let saved = LanguageSettingsView.currentPreferred(live: model.live)
    languages = saved.isEmpty ? LanguageSettingsView.suggestion(live: model.live) : saved
  }

  private func toggle(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) {
      if let i = languages.firstIndex(of: code) { languages.remove(at: i) } else { languages.append(code) }
    }
  }

  private var languagesNote: String {
    switch languages.count {
    case 0: return "Nothing picked: JustSayIt works out the language each time."
    case 1: return "Only \(LanguagePreference.englishName(languages[0])). You can change this in Settings."
    default: return languages.contains("yue") && languages.contains("en")
      ? "Cantonese and English in one sentence works." : "Only these are used. You can change this in Settings."
    }
  }

  private var languagesStep: some View {
    VStack(spacing: 18) {
      StepHeader(title: "Which languages do you speak?", subtitle: "JustSayIt only picks from these.")
      Spacer(minLength: 0)
      HStack(spacing: 14) {
        LanguageTile(title: "Cantonese", detail: "廣東話", on: languages.contains("yue")) { toggle("yue") }
        LanguageTile(title: "English", detail: "EN", on: languages.contains("en")) { toggle("en") }
      }
      Text(languagesNote).textRole(.support, color: Theme.ink2).multilineTextAlignment(.center)
      if moreLanguages {
        LanguageEditor(selected: $languages)
          .transition(.opacity)
      } else {
        Button { withAnimation(reduceMotion ? nil : Theme.panel) { moreLanguages = true } } label: {
          Label("More languages", systemImage: "plus")
        }
        .buttonStyle(PillButtonStyle(kind: .primary))
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 48)
    .padding(.top, 54)
  }

  // MARK: step 5, try it

  private var modelsBusy: Bool { OnboardingRules.modelsBusy(statusText: status.text, ready: status.ready) }

  private var tryIt: some View {
    VStack(spacing: 14) {
      StepHeader(title: "Try it", subtitle: "Say one sentence. It lands in the box.")
      Spacer(minLength: 0)
      HStack(spacing: 8) {
        Text(holdStyle ? "Hold" : "Tap").textRole(.body, color: Theme.ink2)
        ThemeKeycaps(key: keys.key)
        Text(holdStyle ? "and say:" : "and say, then tap again:").textRole(.body, color: Theme.ink2)
      }
      Text("“Hello, this is my first note.”")
        .font(Theme.font(18, .semibold))
        .foregroundStyle(Theme.blueText)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Capsule(style: .continuous).fill(Theme.blueWash))
      ZStack(alignment: .topLeading) {
        TextEditor(text: $practice)
          .font(Theme.font(15))
          .foregroundStyle(Theme.ink)
          .scrollContentBackground(.hidden)
          .focused($boxFocused)
          .padding(8)
        if practice.isEmpty {
          Text("Your words appear here").textRole(.body, color: Theme.ink3).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
        }
      }
      .frame(height: 92)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(celebrated ? Theme.green : (boxFocused ? Theme.blue : Theme.border), lineWidth: celebrated || boxFocused ? 2 : 1))
      .accessibilityLabel("Practice box")
      tryStatus
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 48)
    .padding(.top, 54)
    .overlay(alignment: .top) {
      if celebrated {
        if reduceMotion { StaticSparkles().allowsHitTesting(false) }
        else { Confetti(frozenAt: model.live ? nil : 1.25).allowsHitTesting(false) }
      }
    }
  }

  @ViewBuilder private var tryStatus: some View {
    Group {
      if celebrated {
        Label("That's it. It works like this in every app.", systemImage: "checkmark.circle.fill")
          .textRole(.body, color: Theme.greenText, weight: .semibold)
          .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : celebrated)
      } else if modelsBusy {
        DownloadProgress(text: status.text)
      } else if !perms.snapshot.accessibility {
        Label("Allow Accessibility (step 2) so text can land here.", systemImage: "exclamationmark.triangle.fill")
          .textRole(.support, color: Theme.ink2)
      } else {
        Text(" ").textRole(.support)
      }
    }
    .frame(height: 40)
    .transition(.opacity)
  }

  // MARK: step 6, your plan

  private var yourPlan: some View {
    VStack(spacing: 22) {
      StepHeader(title: "Your plan", subtitle: "You start on Free. Change it any time.")
      Spacer(minLength: 0)
      HStack(alignment: .top, spacing: 12) {
        ForEach(Plan.allCases) { p in MiniPlanCard(plan: p, selected: p == .local) }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 36)
    .padding(.top, 54)
  }
}

// MARK: - small pieces

/// A skip pill: on the blue hero of the first step it is a white one.
private struct SkipStyle: ButtonStyle {
  let onHero: Bool
  func makeBody(configuration: Configuration) -> some View {
    Inner(configuration: configuration, onHero: onHero)
  }
  private struct Inner: View {
    let configuration: ButtonStyleConfiguration
    let onHero: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
      configuration.label
        .textRole(.support, color: onHero ? .white : Theme.ink2, weight: .medium)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Capsule(style: .continuous).fill(onHero ? Color.white.opacity(hovering ? 0.30 : 0.18) : (hovering ? Theme.hover.opacity(1.6) : Theme.hover)))
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .onHover { hovering = $0 }
    }
  }
}

private struct ProgressDots: View {
  let count: Int
  let current: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 7) {
      ForEach(0..<count, id: \.self) { i in
        Capsule(style: .continuous)
          .fill(i == current ? Theme.blue : (i < current ? Theme.blue.opacity(0.35) : Theme.ink3.opacity(0.28)))
          .frame(width: i == current ? 22 : 7, height: 7)
      }
    }
    .animation(reduceMotion ? nil : Theme.selection, value: current)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Step \(current + 1) of \(count)")
  }
}

private struct StepHeader: View {
  let title: String
  let subtitle: String
  var body: some View {
    VStack(spacing: 6) {
      Text(title).font(Theme.font(26, .bold)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
      Text(subtitle).textRole(.body, color: Theme.ink2).multilineTextAlignment(.center)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

/// The big mic of the welcome step: a ring that pulses out of it.
private struct WelcomeMic: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
      let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
      let phase = (t / 1.9).truncatingRemainder(dividingBy: 1)
      ZStack {
        Circle().stroke(.white.opacity(reduceMotion ? 0 : 0.5 * (1 - phase)), lineWidth: 2).scaleEffect(1 + 0.6 * phase)
        Circle().stroke(.white.opacity(reduceMotion ? 0 : 0.3 * (1 - phase)), lineWidth: 1.5).scaleEffect(1 + 0.3 * phase)
        Circle().fill(.white.opacity(0.22))
        Circle().stroke(.white.opacity(0.4), lineWidth: 1)
        Image(systemName: "mic.fill").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
      }
      .frame(width: 78, height: 78)
    }
    .accessibilityHidden(true)
  }
}

private struct PermissionRow: View {
  let symbol: String
  let title: String
  let why: String
  let granted: Bool
  let action: String
  let perform: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 14) {
      SettingsIcon(symbol: symbol, tint: granted ? .blue : .neutral, size: 40, introKey: "onb-" + symbol)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).textRole(.body, weight: .semibold)
        Text(why).textRole(.support, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Group {
        if granted {
          Label("Allowed", systemImage: "checkmark.circle.fill")
            .textRole(.support, color: Theme.greenText, weight: .semibold)
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : granted)
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        } else {
          Button(action: perform) { Text(action) }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
            .transition(.opacity)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(granted ? Theme.green.opacity(0.55) : Theme.border, lineWidth: granted ? 1.5 : 1))
    .shadow(color: Theme.shadow, radius: 4, x: 0, y: 1)
    .animation(reduceMotion ? nil : Theme.selection, value: granted)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(title): \(granted ? "allowed" : "not allowed yet"). \(why)")
  }
}

/// A big keycap.
private struct BigKeycap: View {
  let text: String
  var pressed = false
  var body: some View {
    Text(text)
      .font(Theme.font(text.count > 2 ? 22 : 34, .medium))
      .foregroundStyle(Theme.ink)
      .frame(minWidth: 84, minHeight: 78)
      .padding(.horizontal, text.count > 2 ? 12 : 0)
      .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pressed ? Theme.blue : Theme.border, lineWidth: pressed ? 2 : 1))
      .shadow(color: pressed ? Theme.blue.opacity(0.28) : Theme.shadow, radius: pressed ? 8 : 0, x: 0, y: pressed ? 0 : 5)
      .offset(y: pressed ? 5 : 0)
  }
}

/// The key, pressed and released in a loop, with the waveform that shows while it is held and the three words under it.
private struct KeyDemo: View {
  let key: DictationKey
  let hold: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// (key down, talking, which of the three words is lit) at second `t` of the loop.
  private func phase(_ t: Double) -> (down: Bool, talking: Bool, step: Int) {
    let u = t.truncatingRemainder(dividingBy: 6.0)
    if hold {
      if u < 1.2 { return (true, false, 0) }
      if u < 4.2 { return (true, true, 1) }
      return (false, false, 2)
    }
    if u < 1.0 { return (true, false, 0) }
    if u < 4.0 { return (false, true, 1) }
    if u < 5.0 { return (true, false, 2) }
    return (false, false, 2)
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
      // `--preview-keyt=2` freezes the loop at that second (preview only; the real app never has the argument).
      let t = reduceMotion ? 2.0 : (LanguageSettingsView.previewArg("--preview-keyt=").flatMap(Double.init) ?? ctx.date.timeIntervalSinceReferenceDate)
      let p = phase(t)
      VStack(spacing: 16) {
        HStack(spacing: 8) {
          switch key {
          case .modifier(let m): BigKeycap(text: m.symbol, pressed: p.down)
          case .custom(let code, let mods):
            ForEach(Array(mods.symbols), id: \.self) { BigKeycap(text: String($0), pressed: p.down) }
            BigKeycap(text: DictationKey.keyName(code), pressed: p.down)
          }
        }
        ZStack {
          if p.talking {
            Canvas { c, size in
              let n = 30
              let gap: CGFloat = 4
              let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
              for i in 0..<n {
                let level = CGFloat(SyntheticSpeech.level(at: t * 1.0 - Double(i) * 0.05))
                let h = max(4, level * size.height)
                let r = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
                c.fill(Path(roundedRect: r, cornerRadius: w / 2), with: .color(Theme.blue.opacity(0.9 - 0.6 * Double(i) / Double(n))))
              }
            }
            .frame(width: 220, height: 34)
            .transition(.opacity)
          }
        }
        .frame(height: 34)
        HStack(spacing: 8) {
          ForEach(Array((hold ? ["Hold", "Talk", "Let go"] : ["Tap", "Talk", "Tap again"]).enumerated()), id: \.offset) { i, w in
            Text(w)
              .textRole(.support, color: p.step == i ? .white : Theme.ink2, weight: .semibold)
              .padding(.horizontal, 12)
              .frame(height: 26)
              .background(Capsule(style: .continuous).fill(p.step == i ? Theme.blue : Theme.field))
          }
        }
        .animation(reduceMotion ? nil : Theme.feedback, value: p.step)
      }
      .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.12), value: p.down)
      .frame(maxWidth: .infinity)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Your dictation key is \(key.symbol). " + (hold ? "Hold it, talk, let go." : "Tap it, talk, tap again."))
  }
}

/// The six single keys and a custom shortcut, on the same `HotkeySettings` the Settings page uses.
private struct KeyChooser: View {
  @ObservedObject var settings: HotkeySettings
  private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

  var body: some View {
    VStack(spacing: 10) {
      LazyVGrid(columns: columns, spacing: 10) {
        ForEach(ModifierKey.allCases, id: \.self) { m in
          chip(selected: settings.key == .modifier(m), title: m.name, trailing: m.symbol) {
            settings.stopRecording()
            settings.select(.modifier(m))
          }
        }
        chip(selected: settings.key.isCustom || settings.recording,
             title: settings.recording ? (settings.liveMods.isEmpty ? "Press a shortcut…" : settings.liveMods.symbols + "…") : "Custom shortcut",
             trailing: settings.key.isCustom && !settings.recording ? settings.key.symbol : "") {
          if settings.recording { settings.stopRecording() } else { settings.startRecording() }
        }
      }
      if let e = settings.error {
        Label(e, systemImage: "exclamationmark.triangle.fill")
          .textRole(.support, color: Theme.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(height: 190, alignment: .top)
  }

  private func chip(selected: Bool, title: String, trailing: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 15))
          .foregroundStyle(selected ? Theme.blue : Theme.ink3.opacity(0.7))
        Text(title).textRole(.support, color: Theme.ink, weight: .medium).lineLimit(1)
        Spacer(minLength: 4)
        if !trailing.isEmpty { Text(trailing).textRole(.support, color: Theme.ink2, weight: .semibold) }
      }
      .padding(.horizontal, 12)
      .frame(height: 38)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Theme.blueWash : Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? Theme.blue : Theme.border, lineWidth: selected ? 1.5 : 1))
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct LanguageTile: View {
  let title: String
  let detail: String
  let on: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      VStack(spacing: 6) {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 18))
          .foregroundStyle(on ? Theme.blue : Theme.ink3.opacity(0.7))
        Text(title).font(Theme.font(20, .bold)).foregroundStyle(Theme.ink)
        Text(detail).textRole(.support, color: Theme.ink3)
      }
      .frame(width: 180, height: 112)
      .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? Theme.blueWash : (hovering ? Theme.cardHover : Theme.card)))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(on ? Theme.blue : Theme.border, lineWidth: on ? 2 : 1))
      .shadow(color: Theme.shadow, radius: on ? 6 : 3, x: 0, y: 1)
      .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovering = $0 }
    .accessibilityLabel("\(title), \(detail)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// "Downloading models… 42%" with a bar, while the models are not ready.
private struct DownloadProgress: View {
  let text: String
  var body: some View {
    VStack(spacing: 6) {
      if let p = OnboardingRules.downloadProgress(from: text) {
        ProgressView(value: p).progressViewStyle(.linear).tint(Theme.blue).frame(width: 300)
      } else {
        ProgressView().progressViewStyle(.linear).tint(Theme.blue).frame(width: 300)
      }
      Text(text.isEmpty ? "Starting…" : text).textRole(.support, color: Theme.ink2)
      Text("Dictation starts as soon as this is done.").textRole(.support, color: Theme.ink3)
    }
  }
}

/// One plan in the last step: icon, name, price, one line. Quiet: nothing here sells.
private struct MiniPlanCard: View {
  let plan: Plan
  let selected: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        SettingsIcon(symbol: plan.symbol, tint: selected || plan == .managed ? .blue : .neutral, size: 30, introKey: "onb-plan-" + plan.rawValue)
        Text(plan.shortName).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
        Spacer(minLength: 0)
        if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.blue) }
      }
      HStack(alignment: .firstTextBaseline, spacing: 3) {
        Text(plan == .local ? "US$0" : PlanCopy.headlinePrice(plan, yearly: true)).font(Theme.font(24, .bold)).foregroundStyle(Theme.ink)
        if plan != .local { Text("/mo").textRole(.support, color: Theme.ink3, weight: .medium) }
      }
      Text(plan == .local ? "Always free" : PlanCopy.priceNote(plan, yearly: true)).font(Theme.font(11)).foregroundStyle(Theme.ink3)
      ThemeDivider()
      Text(PlanCopy.line(plan)).textRole(.support, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 168, maxHeight: 168, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.blueWash : Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Theme.blue : Theme.border, lineWidth: selected ? 2 : 1))
    .overlay(alignment: .top) {
      if plan == .managed {
        Text("Recommended")
          .font(Theme.font(10, .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 9)
          .frame(height: 18)
          .background(Capsule(style: .continuous).fill(PlanStyle.gradient))
          .offset(y: -9)
      }
    }
    .shadow(color: Theme.shadow, radius: 3, x: 0, y: 1)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(plan.shortName). \(PlanCopy.price(plan, yearly: true)). \(PlanCopy.line(plan))" + (selected ? ". You start here." : ""))
  }
}
