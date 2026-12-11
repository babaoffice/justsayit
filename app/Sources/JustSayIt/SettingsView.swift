import AppKit
import JSICore
import ServiceManagement
import SwiftUI

/// "Run in background" (a launch agent, see BackgroundAgent).
@MainActor
final class LoginItemModel: ObservableObject {
  @Published var enabled = false
  @Published var note: String?

  init() { refresh() }

  func refresh() {
    let s = BackgroundAgent.status
    enabled = BackgroundAgent.isOn
    note = s == .requiresApproval ? "Turned off in System Settings. Turn on JustSayIt under Login Items → Allow in the Background." : nil
  }

  func set(_ on: Bool) {
    do {
      try BackgroundAgent.set(on)
      refresh()
    } catch {
      refresh()
      if BackgroundAgent.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems(); return }
      note = "Couldn't change this: \(error.localizedDescription)"
    }
  }
}

struct SettingsView: View {
  @EnvironmentObject var model: MainModel
  @EnvironmentObject var stats: StatsStore
  @EnvironmentObject var keys: HotkeySettings
  @EnvironmentObject var history: HistoryStore
  @EnvironmentObject var improve: ImprovementProgram
  @AppStorage("showResultCard") private var showCard = true
  @AppStorage("resultCardPosition") private var cardPosition = "centre"
  @StateObject private var login = LoginItemModel()
  @State private var confirmingReset = false
  @State private var previewLaunchAtLogin = false   // the preview's own switch: it never touches the real login item
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        PageHeader(title: "Settings", subtitle: "Keys, result card and your data.")

        SettingsCard { HotkeySettingsView(settings: keys) }

        LanguageSettingsView().id("languages")

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            SectionHeader(symbol: "text.bubble", title: "After pasting, show the result",
                          detail: "A small card with the text and Copy, gone after a few seconds. If a paste can't land, the card always stays until you close it.")
            Spacer(minLength: 8)
            ThemeSegmented(options: [(true, "Briefly"), (false, "Never")], selection: $showCard, width: 170)
          }
          ThemeDivider()
          HStack(alignment: .center, spacing: 16) {
            SectionHeader(symbol: "rectangle.bottomthird.inset.filled", title: "Result card position",
                          detail: "The centre of the screen, or just above the bottom edge.")
            Spacer(minLength: 8)
            ThemeSegmented(options: [("centre", "Centre"), ("bottom", "Bottom")], selection: $cardPosition, width: 170)
          }
          ThemeDivider()
          ToggleRow(symbol: "power", title: "Run in background",
                    detail: login.note ?? "Starts when you log in and reopens if it stops.",
                    isOn: Binding(get: { model.live ? login.enabled : previewLaunchAtLogin },
                                  set: { if model.live { login.set($0) } else { previewLaunchAtLogin = $0 } }),
                    warn: login.note != nil)
        }

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            SectionHeader(symbol: "clock.arrow.circlepath", title: "Keep history",
                          detail: history.retention == .memoryOnly
                            ? "Results are saved on this Mac only, never synced or uploaded. Daily word counts still kept for Insights"
                            : "Results are saved on this Mac only, never synced or uploaded.")
            Spacer(minLength: 8)
            RetentionPicker()
          }
        }

        KeepRecordingsCard().id("recordings")

        ImproveSettingsCard().id("improve")

        HelpReportsCard().id("help")

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            SectionHeader(symbol: "folder", title: "Your data",
                          detail: "History, statistics and the dictionary live in one private folder.")
            Spacer(minLength: 8)
            Button { NSWorkspace.shared.activateFileViewerSelecting([JSIPaths.supportDirectory]) } label: {
              Label("Open data folder", systemImage: "folder")
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .disabled(!model.live)
          }
          ThemeDivider()
          HStack(alignment: .center, spacing: 16) {
            SectionHeader(symbol: "arrow.counterclockwise", title: "Reset statistics",
                          detail: "Sets the totals, streaks and activity map back to zero. History is not touched.", tint: .danger)
            Spacer(minLength: 8)
            if confirmingReset {
              HStack(spacing: 8) {
                Button("Cancel") { confirmingReset = false }.buttonStyle(PillButtonStyle(kind: .neutral))
                Button("Reset") { stats.reset(); confirmingReset = false }.buttonStyle(PillButtonStyle(kind: .danger, filled: true))
              }
            } else {
              Button("Reset…") { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingReset = true } }
                .buttonStyle(PillButtonStyle(kind: .danger))
            }
          }
        }
        LicenceSettingsView().id("licence")
        UpdatesSettingsView()
        AboutSettingsView().id("about")
      }
      .padding(.horizontal, 28)
      .padding(.top, 44)
      .padding(.bottom, 28)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .onAppear {
      login.refresh()
      // Preview only (`--preview-window settings --preview-scroll=languages|recordings`): scroll a card into view for a snapshot.
      if !model.live, let id = LanguageSettingsView.previewArg("--preview-scroll=") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { proxy.scrollTo(id, anchor: .top) }
      }
      scrollToImproveIfAsked(proxy)
    }
    .onChange(of: improve.focusTick) { _, _ in scrollToImproveIfAsked(proxy) }
    }
  }
}

extension SettingsView {
  /// The sidebar line and a `justsayit://improve` link ask for the Improvement Program card.
  fileprivate func scrollToImproveIfAsked(_ proxy: ScrollViewProxy) {
    guard improve.wantsFocus else { return }
    improve.focusHandled()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      withAnimation(reduceMotion ? nil : Theme.panel) { proxy.scrollTo("improve", anchor: .top) }
    }
  }
}

/// "Keep recordings" (on by default): the audio of each dictation is saved next to its history row (AAC, about 14 MB an hour),
/// kept as long as the history, deleted with it. Turning it off asks whether to delete the ones already saved.
struct KeepRecordingsCard: View {
  @EnvironmentObject var history: HistoryStore
  @EnvironmentObject var model: MainModel
  @State private var asking = false
  @State private var usage = (count: 0, bytes: 0)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var detail: String {
    var t = "Saved on this Mac with your history, so you can replay a dictation or run it again. Never uploaded."
    if history.retention == .memoryOnly { t += " History is memory-only, so nothing is saved." }
    return t
  }

  var body: some View {
    SettingsCard {
      ToggleRow(symbol: "waveform", title: "Keep recordings", detail: detail,
                isOn: Binding(get: { history.keepRecordings }, set: choose))
      if usage.count > 0 || asking {
        Text(usageLine).textRole(.support, color: Theme.ink3)
      }
      if asking {
        HStack(spacing: 10) {
          Text("Delete saved recordings?").textRole(.support, color: Theme.ink2, weight: .medium)
          Spacer(minLength: 8)
          Button("Keep them") { withAnimation(reduceMotion ? nil : Theme.feedback) { asking = false } }
            .buttonStyle(PillButtonStyle(kind: .neutral))
          Button("Delete") {
            history.deleteAllRecordings()
            usage = (0, 0)
            withAnimation(reduceMotion ? nil : Theme.feedback) { asking = false }
          }
          .buttonStyle(PillButtonStyle(kind: .danger, filled: true))
        }
        .transition(.opacity)
      }
    }
    .onAppear {
      refresh()
      if !model.live, CommandLine.arguments.contains("--preview-ask-delete") { asking = true; usage = (history.recordingIds.count, 12_400_000) }   // preview only
    }
    .onChange(of: history.recordingIds) { _, _ in refresh() }
  }

  private var usageLine: String {
    let n = usage.count
    let size = ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file)
    return "\(n) \(n == 1 ? "recording" : "recordings")\(usage.bytes > 0 ? ", \(size)" : "") on this Mac."
  }

  private func refresh() { usage = history.recordingUsage() }

  private func choose(_ on: Bool) {
    if on {
      history.keepRecordings = true
      asking = false
    } else {
      history.keepRecordings = false
      refresh()
      if usage.count > 0 { withAnimation(reduceMotion ? nil : Theme.feedback) { asking = true } }
    }
  }
}

struct SettingsCard<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 14) { content }
      .frame(maxWidth: .infinity, alignment: .leading)
      .card(padding: 18)
  }
}

struct ToggleRow: View {
  var symbol: String?
  var tint: IconTint = .blue
  let title: String
  let detail: String
  @Binding var isOn: Bool
  var warn = false

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      if let symbol {
        SectionHeader(symbol: symbol, title: title, detail: detail, tint: warn ? .danger : tint,
                      detailColor: warn ? Theme.danger : Theme.ink2)
      } else {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).textRole(.body, weight: .semibold)
          Text(detail).textRole(.support, color: warn ? Theme.danger : Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 8)
      Toggle("", isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .tint(Theme.blue)
    }
  }
}

/// Segmented choice in the same Theo-blue style as Home's Mode control: a soft track, the chosen one a blue pill.
struct ThemeSegmented<Value: Hashable>: View {
  let options: [(Value, String)]
  @Binding var selection: Value
  var width: CGFloat?
  @State private var hovered: Int?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(options.enumerated()), id: \.offset) { i, o in
        let selected = o.0 == selection
        Button { selection = o.0 } label: {
          Text(o.1)
            .textRole(.support, color: selected ? .white : Theme.ink2, weight: .semibold)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(selected ? Theme.blue : (hovered == i ? Theme.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
      }
    }
    .padding(3)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
    .frame(width: width)
    .animation(reduceMotion ? nil : Theme.selection, value: selection)
  }
}
