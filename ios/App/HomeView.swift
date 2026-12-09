import JSICore
import SwiftUI

struct HomeView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var settings: Settings
  @Binding var showSettings: Bool
  @Binding var showDownload: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      ScrollView {
        VStack(spacing: 14) {
          statusRow
          if let setup = setupBanner { setup }
          if model.sessionActive { sessionBanner }
          resultCard
          if let n = model.notice { noticeView(n) }
          if model.history.count > 0 { historyCard }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 24)
      }
      .scrollIndicators(.hidden)
      dock
    }
  }

  // MARK: header

  private var header: some View {
    HStack(spacing: 10) {
      LogoMark(size: 32)
      Text("JustSayIt").font(Theme.font(22, .bold)).foregroundStyle(Theme.ink)
      Spacer()
      Button { showSettings = true } label: {
        Image(systemName: "gearshape")
          .font(.system(size: 19, weight: .medium))
          .foregroundStyle(Theme.ink2)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("Settings")
    }
    .padding(.horizontal, 20)
    .padding(.top, 4)
  }

  // MARK: status

  private var statusRow: some View {
    HStack(spacing: 8) {
      let ready = readyNow
      Circle().fill(ready ? Theme.green : Theme.ink3).frame(width: 8, height: 8)
      Text(statusText).font(Theme.font(13, .medium)).foregroundStyle(Theme.ink2)
      Spacer()
    }
    .padding(.horizontal, 4)
  }

  private var readyNow: Bool {
    settings.mode == .onDevice ? model.speechInstalled : settings.cloudReady
  }

  private var statusText: String {
    let langs = LanguagePreference.stored().map { LanguagePreference.englishName($0) }.joined(separator: " + ")
    let where_: String
    switch settings.mode {
    case .justsayitCloud: where_ = "JustSayIt Cloud"
    case .cloudAPI: where_ = "Cloud · \(settings.speechProvider.label)"
    case .onDevice: where_ = "On this iPhone"
    }
    let tidy = (settings.mode == .justsayitCloud && settings.tidyStyle != .off)
      || (settings.mode == .cloudAPI && settings.tidyStyle != .off && settings.tidyProvider != nil) ? " · Tidy-up" : ""
    return "\(where_)\(tidy) · \(langs.isEmpty ? "Auto language" : langs)"
  }

  private var setupBanner: AnyView? {
    if settings.mode == .justsayitCloud && !settings.hasCloud {
      return AnyView(banner(icon: "sparkles", title: settings.licenceExpired ? "Your JustSayIt Cloud licence has expired" : "JustSayIt Cloud needs a licence",
                            text: "US$5 a month, billed yearly. Our server recognises and tidies your speech: no API key, nothing to set up.",
                            action: "Add licence") { model.showLicence = true })
    }
    if settings.mode == .cloudAPI && !settings.cloudReady {
      return AnyView(banner(icon: "key.fill", title: "Add your \(settings.speechProvider.label) API key",
                            text: "JustSayIt sends your voice to the provider you choose, with your own key. Nothing goes through our servers.",
                            action: "Open settings") { showSettings = true })
    }
    if settings.mode == .onDevice && !model.speechInstalled {
      return AnyView(banner(icon: "arrow.down.circle.fill", title: "Download the on-device model",
                            text: "About 240 MB, once. After that dictation works offline.",
                            action: "Download") { showDownload = true })
    }
    return nil
  }

  private func banner(icon: String, title: String, text: String, action: String, perform: @escaping () -> Void) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Theme.blueText).frame(width: 28)
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
        Text(text).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        Button(action, action: perform).buttonStyle(PillButtonStyle(filled: true)).padding(.top, 2)
      }
      Spacer(minLength: 0)
    }
    .card()
  }

  private var sessionBanner: some View {
    HStack(spacing: 12) {
      Image(systemName: "keyboard").font(.system(size: 18)).foregroundStyle(Theme.greenText)
      VStack(alignment: .leading, spacing: 2) {
        Text("Keyboard session is on").font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
        if let end = model.sessionEnds {
          TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text("Mic is live · closes in \(Self.clock(end.timeIntervalSinceNow)) without use")
              .font(Theme.font(13)).foregroundStyle(Theme.ink2)
          }
        }
      }
      Spacer()
      Button("End") { model.endSession() }.buttonStyle(PillButtonStyle(danger: true))
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.green.opacity(0.12)))
  }

  static func clock(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return String(format: "%d:%02d", s / 60, s % 60)
  }

  // MARK: result

  private var resultCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let r = model.result {
        Text(r.text)
          .font(Theme.font(21))
          .foregroundStyle(Theme.ink)
          .lineSpacing(4)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 8) {
          Button { model.copy(r.text, flash: true) } label: {
            Label(model.justCopied ? "Copied" : "Copy", systemImage: model.justCopied ? "checkmark" : "doc.on.doc")
          }
          .buttonStyle(PillButtonStyle(filled: !model.justCopied))
          ShareLink(item: r.text) { Label("Share", systemImage: "square.and.arrow.up") }
            .buttonStyle(PillButtonStyle())
          Spacer()
          Text(meta(r)).font(Theme.font(12)).foregroundStyle(Theme.ink3).lineLimit(1).fixedSize()
        }
      } else {
        VStack(spacing: 8) {
          Text("Tap the mic and talk")
            .font(Theme.font(20, .semibold)).foregroundStyle(Theme.ink)
          Text("Cantonese, Mandarin and English, even in one sentence. Your text appears here, ready to copy.")
            .font(Theme.font(15)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
      }
    }
    .card(padding: 18)
    .animation(Theme.panel, value: model.result)
  }

  private func meta(_ r: DictationResult) -> String {
    let via = r.via == "cloud" ? "Cloud" : "Device"
    return "\(via) · \(r.date.formatted(date: .omitted, time: .shortened))"
  }

  private func noticeView(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.danger)
      Text(text).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.dangerWash))
  }

  // MARK: history

  private var historyCard: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Recent").font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
        Spacer()
        Text("\(model.history.count)").font(Theme.font(13)).foregroundStyle(Theme.ink3)
      }
      .padding(.bottom, 8)
      ForEach(Array(model.history.prefix(8).enumerated()), id: \.element.id) { i, r in
        if i > 0 { Rectangle().fill(Theme.divider).frame(height: 1) }
        Button { model.select(r) } label: {
          HStack(alignment: .top, spacing: 10) {
            Text(r.text).font(Theme.font(15)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Text(r.date.formatted(date: .omitted, time: .shortened)).font(Theme.font(12)).foregroundStyle(Theme.ink3)
          }
          .padding(.vertical, 10)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
          Button { model.copy(r.text) } label: { Label("Copy", systemImage: "doc.on.doc") }
          Button(role: .destructive) { model.delete(r) } label: { Label("Delete", systemImage: "trash") }
        }
      }
    }
    .card()
  }

  // MARK: dock (meter + mic)

  private var dock: some View {
    VStack(spacing: 10) {
      ZStack {
        if model.phase == .recording {
          VStack(spacing: 4) {
            LevelBars(levels: model.levels, tint: Theme.danger)
            Text(Self.clock(model.recordingSeconds)).font(Theme.font(13, .medium)).monospacedDigit().foregroundStyle(Theme.ink2)
          }
        } else if model.phase == .transcribing {
          Text("Writing it down…").font(Theme.font(15, .medium)).foregroundStyle(Theme.ink2)
        } else {
          LevelBars(levels: [], tint: Theme.ink3)
        }
      }
      .frame(height: 64)
      MicButton(phase: model.phase) { model.toggle() }
    }
    .padding(.top, 8)
    .padding(.bottom, 14)
    .frame(maxWidth: .infinity)
    .background(
      Theme.page.opacity(0.96)
        .shadow(color: Theme.shadow, radius: 12, x: 0, y: -4)
        .ignoresSafeArea(edges: .bottom)
    )
  }
}

/// The big round mic: blue to start, red stop square while recording (with a soft pulse), a spinner while it works.
struct MicButton: View {
  var phase: Phase
  var action: () -> Void
  @State private var pulse = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      ZStack {
        if phase == .recording {
          Circle().fill(Theme.danger.opacity(0.18))
            .frame(width: 112, height: 112)
            .scaleEffect(pulse ? 1.12 : 0.92)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        }
        Circle()
          .fill(phase == .recording ? Theme.danger : Theme.blue)
          .frame(width: 88, height: 88)
          .shadow(color: (phase == .recording ? Theme.danger : Theme.blue).opacity(0.35), radius: 12, x: 0, y: 6)
        switch phase {
        case .idle:
          Image(systemName: "mic.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
        case .recording:
          RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white).frame(width: 26, height: 26)
        case .transcribing:
          ProgressView().tint(.white).controlSize(.large)
        }
      }
      .frame(width: 120, height: 120)
    }
    .buttonStyle(.plain)
    .disabled(phase == .transcribing)
    .onChange(of: phase) { _, p in pulse = p == .recording }
    .accessibilityLabel(phase == .recording ? "Stop" : "Start dictation")
  }
}
