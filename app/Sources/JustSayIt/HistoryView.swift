import AppKit
import SwiftUI

// MARK: - one result

private struct FullHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ShownHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Text that shows two lines and opens to the full text on click. `truncated` says whether there is more to show.
struct ExpandableText: View {
  let text: String
  let expanded: Bool
  @Binding var truncated: Bool
  @State private var full: CGFloat = 0
  @State private var shown: CGFloat = 0

  var body: some View {
    Text(text)
      .textRole(.body)
      .lineLimit(expanded ? nil : 2)
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(alignment: .topLeading) {
        Text(text).textRole(.body)
          .fixedSize(horizontal: false, vertical: true)
          .opacity(0)
          .background(GeometryReader { g in Color.clear.preference(key: FullHeightKey.self, value: g.size.height) })
      }
      .overlay(GeometryReader { g in Color.clear.preference(key: ShownHeightKey.self, value: g.size.height) })
      .onPreferenceChange(FullHeightKey.self) { full = $0; truncated = full > shown + 1 }
      .onPreferenceChange(ShownHeightKey.self) { shown = $0; truncated = full > shown + 1 }
  }
}

/// "Copy" that turns into a green "Copied" tick after the text really reached the pasteboard.
struct CopyButton: View {
  let text: String
  @State private var copied = false
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: copy) {
      HStack(spacing: 5) {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
          .font(.system(size: 11, weight: .semibold))
          .contentTransition(.symbolEffect(.replace))
        Text(copied ? "Copied" : "Copy")
      }
      .textRole(.support, color: copied ? Theme.greenText : Theme.blueText, weight: .medium)
      .padding(.horizontal, 10)
      .frame(minWidth: 72, minHeight: 28)
      .background(Capsule(style: .continuous).fill(copied ? Theme.green.opacity(0.14) : (hovering ? Theme.blueWashStrong : Theme.blueWash)))
      .offset(y: hovering && !copied && !reduceMotion ? -1 : 0)
    }
    .buttonStyle(PressScaleStyle())
    .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
    .animation(reduceMotion ? nil : Theme.selection, value: copied)
    .onHover { hovering = $0 }
    .help("Copy this text")
  }

  private func copy() {
    Paster.copy(text)
    copied = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
  }
}

/// One dictation result: time, flag, mode and the text (two lines, opens on click), with Copy.
/// `onDelete` adds a Delete button; `actionsOnHover` shows the buttons only while the pointer is over the row.
struct ResultRow: View {
  let item: HistoryItem
  var showDate = false
  var onDelete: (() -> Void)?
  var actionsOnHover = false
  /// Play and "Run again" (History page only), for rows that have a saved recording.
  var recordingActions = false
  var preferredLanguages: [String] = []
  @EnvironmentObject private var history: HistoryStore
  @EnvironmentObject private var improve: ImprovementProgram
  @ObservedObject private var rerun = RerunModel.shared
  @State private var expanded = false
  @State private var truncated = false
  @State private var hovering = false
  @State private var noteOpen = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      VStack(alignment: .leading, spacing: 0) {
        Text(Self.time(item.date)).textRole(.body, color: Theme.ink, weight: .medium).monospacedDigit()
        if showDate { Text(Self.dayLabel(item.date)).textRole(.support, color: Theme.ink3) }
        ShareMarker(item: item, menu: recordingActions).padding(.top, 3)   // only on rows in the Improvement Program
      }
      .frame(width: 74, alignment: .leading)

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(flagEmoji(for: item.lang)).font(.system(size: 13))
          Text(modeLabel(item.mode))
            .textRole(.support, color: Theme.blueText, weight: .medium)
            .padding(.horizontal, 7)
            .background(Capsule(style: .continuous).fill(Theme.blueWash))
          if item.isRerun {
            Text("re-run")
              .textRole(.support, color: Theme.ink2, weight: .medium)
              .padding(.horizontal, 7)
              .background(Capsule(style: .continuous).fill(Theme.hover))
          }
          if let l = languageName(item.lang) { Text(l).textRole(.support, color: Theme.ink3) }
          if item.hasAnnotation { NoteMarker(item: item) }
          Spacer(minLength: 0)
        }
        ExpandableText(text: item.text, expanded: expanded, truncated: $truncated)
        if let problem = rerun.problems[item.id], recordingActions {
          Text(problem).textRole(.support, color: Theme.danger)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 6) {
        if truncated || expanded {
          Image(systemName: "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.ink3)
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .frame(width: 16, height: 28)
        }
        if recordingActions, history.hasRecording(item), let url = history.recordingURL(for: item) {
          PlayButton(item: item, url: url)
          RerunMenu(item: item, preferred: preferredLanguages)
        }
        if recordingActions { NoteButton(item: item, open: $noteOpen) }
        CopyButton(text: item.text)
        if let onDelete {
          Button(action: onDelete) {
            Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(Theme.danger)
              .frame(width: 28, height: 28)
              .background(Circle().fill(Theme.dangerWash))
          }
          .buttonStyle(PressScaleStyle())
          .help("Delete this result")
        }
      }
      .opacity(actionsOnHover && !hovering && rerun.running != item.id && !noteOpen ? 0 : 1)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(hovering ? Theme.hover.opacity(0.6) : .clear)
    .contentShape(Rectangle())
    .onTapGesture {
      guard truncated || expanded else { return }
      withAnimation(reduceMotion ? nil : Theme.selection) { expanded.toggle() }
    }
    .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
    .onHover { hovering = $0 }
  }

  static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

  static func dayLabel(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    return HistoryGrouping.dayFormatter.string(from: d)
  }
}

// MARK: - history page

enum HistoryGrouping {
  static let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "EEE, d MMM"
    return f
  }()
  static let dayYearFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "EEE, d MMM yyyy"
    return f
  }()

  struct Section: Identifiable {
    let title: String
    let items: [HistoryItem]
    var id: String { title }
  }

  /// `items` newest first; one section per calendar day: Today, Yesterday, then the date.
  static func sections(_ items: [HistoryItem]) -> [Section] {
    let cal = Calendar.current
    var out: [Section] = []
    var current: (key: Date, items: [HistoryItem])?
    func flush() {
      guard let c = current else { return }
      let title: String
      if cal.isDateInToday(c.key) { title = "Today" }
      else if cal.isDateInYesterday(c.key) { title = "Yesterday" }
      else if cal.component(.year, from: c.key) == cal.component(.year, from: Date()) { title = dayFormatter.string(from: c.key) }
      else { title = dayYearFormatter.string(from: c.key) }
      out.append(Section(title: title, items: c.items))
    }
    for item in items {
      let day = cal.startOfDay(for: item.date)
      if let c = current, c.key == day { current?.items.append(item) }
      else { flush(); current = (day, [item]) }
    }
    flush()
    return out
  }
}

/// The "Keep results" menu. A switch to a shorter period that would delete results first asks, inline, like "Clear all".
/// A switch to a longer period (or one that deletes nothing) applies at once.
struct RetentionPicker: View {
  @EnvironmentObject var history: HistoryStore
  var width: CGFloat = 210
  @State private var pending: HistoryRetention?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selection: Binding<HistoryRetention> {
    Binding(get: { history.retention }, set: { choose($0) })
  }

  private func choose(_ r: HistoryRetention) {
    guard r != history.retention else { pending = nil; return }
    if r.rank < history.retention.rank, deleteCount(r) > 0 {
      withAnimation(reduceMotion ? nil : Theme.feedback) { pending = r }
    } else {
      pending = nil
      history.retention = r
    }
  }

  /// Results a switch to `r` would delete: older ones for 7 / 30 days; for memory only, the saved copy of all of them.
  private func deleteCount(_ r: HistoryRetention) -> Int {
    r == .memoryOnly ? history.items.count : history.resultsOlderThan(r)
  }

  private func message(_ r: HistoryRetention) -> String {
    let n = deleteCount(r)
    let s = n == 1 ? "result" : "results"
    if r == .memoryOnly { return "This deletes the saved copy of \(n) \(s)" }
    return "This deletes \(n) \(s) older than \(r.days ?? 0) days"
  }

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
      Picker("Keep results", selection: selection) {
        ForEach(HistoryRetention.allCases) { r in Text(r.label).tag(r) }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .frame(width: width)
      if let r = pending {
        VStack(alignment: .trailing, spacing: 6) {
          Text(message(r)).textRole(.support, color: Theme.ink2, weight: .medium)
          HStack(spacing: 8) {
            Button("Cancel") { withAnimation(reduceMotion ? nil : Theme.feedback) { pending = nil } }
              .buttonStyle(PillButtonStyle(kind: .neutral))
            Button("Delete") {
              history.retention = r
              withAnimation(reduceMotion ? nil : Theme.feedback) { pending = nil }
            }
            .buttonStyle(PillButtonStyle(kind: .danger, filled: true))
          }
        }
        .transition(.opacity)
      }
    }
  }
}

extension View {
  /// A card whose content (a row's hover fill) is cut to the card's rounded corners.
  func clippedCard() -> some View {
    self.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).card(padding: 0)
  }
}

struct HistoryView: View {
  @EnvironmentObject var history: HistoryStore
  @EnvironmentObject var model: MainModel
  /// Preview only (`--preview-actions`): row buttons visible without hovering, for snapshots.
  private var alwaysShowActions: Bool { !model.live && CommandLine.arguments.contains("--preview-actions") }
  private var preferred: [String] { LanguageSettingsView.currentPreferred(live: model.live) }
  @State private var query = ""
  @State private var confirmingClear = false
  @State private var exportMessage: String?
  @State private var exporting = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var filtered: [HistoryItem] {
    let q = query.trimmingCharacters(in: .whitespaces)
    return q.isEmpty ? history.items : history.items.filter { $0.text.localizedCaseInsensitiveContains(q) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageHeader(title: "History", subtitle: "Saved on this Mac only. Never synced or uploaded.") {
        RetentionPicker().padding(.top, 6)
      }
      HStack(spacing: 12) {
        SearchField(text: $query, prompt: "Search your results")
        Spacer(minLength: 0)
        if let exportMessage {
          Text(exportMessage).textRole(.support, color: Theme.ink2, weight: .medium).transition(.opacity)
        }
        exportControl
        clearControl
      }
      content
    }
    .padding(.horizontal, 28)
    .padding(.top, 44)
    .padding(.bottom, 20)
    .frame(maxWidth: 1040, maxHeight: .infinity, alignment: .top)
    .frame(maxWidth: .infinity)
  }

  private var annotatedCount: Int { history.items.filter(\.hasAnnotation).count }

  private var exportControl: some View {
    Button(action: exportTestSet) {
      Label("Export test set…", systemImage: "square.and.arrow.up")
    }
    .buttonStyle(PillButtonStyle(kind: .primary))
    .disabled(annotatedCount == 0 || exporting)
    .help(annotatedCount == 0 ? "Add a note to a result first (Note button on a row)"
                              : "Save the \(annotatedCount) result\(annotatedCount == 1 ? "" : "s") with a note, and their recordings, to a folder")
  }

  private func exportTestSet() {
    exporting = true
    Task {
      let message = await TestSetPanel.run(history: history)
      exporting = false
      guard let message else { return }
      withAnimation(reduceMotion ? nil : Theme.feedback) { exportMessage = message }
      try? await Task.sleep(nanoseconds: 8_000_000_000)
      withAnimation(reduceMotion ? nil : Theme.feedback) { if exportMessage == message { exportMessage = nil } }
    }
  }

  @ViewBuilder private var clearControl: some View {
    if confirmingClear {
      HStack(spacing: 8) {
        Text("Delete all \(history.items.count) results?").textRole(.support, color: Theme.ink2, weight: .medium)
        Button("Cancel") { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingClear = false } }
          .buttonStyle(PillButtonStyle(kind: .neutral))
        Button("Delete all") {
          history.clearAll()
          withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingClear = false }
        }
        .buttonStyle(PillButtonStyle(kind: .danger, filled: true))
      }
      .transition(.opacity)
    } else {
      Button { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingClear = true } } label: {
        Label("Clear all", systemImage: "trash")
      }
      .buttonStyle(PillButtonStyle(kind: .danger))
      .disabled(history.items.isEmpty)
      .transition(.opacity)
    }
  }

  @ViewBuilder private var content: some View {
    let sections = HistoryGrouping.sections(filtered)
    if sections.isEmpty {
      emptyState
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(sections) { section in
            VStack(alignment: .leading, spacing: 8) {
              Text(section.title).textRole(.body, color: Theme.ink2, weight: .semibold)
              VStack(spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { i, item in
                  if i > 0 { ThemeDivider().padding(.horizontal, 16) }
                  ResultRow(item: item, onDelete: { history.delete(id: item.id) }, actionsOnHover: !alwaysShowActions,
                            recordingActions: true, preferredLanguages: preferred)
                }
              }
              .clippedCard()
            }
          }
          Text(footer).textRole(.support, color: Theme.ink3).padding(.top, 2)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
      }
    }
  }

  private var footer: String {
    let base: String
    switch history.retention {
    case .memoryOnly: return "History is not saved: results stay in memory until you quit JustSayIt."
    case .forever: base = "Kept on this Mac until you delete them."
    default: base = "Results older than \(history.retention.days ?? 0) days are removed automatically."
    }
    return history.keepRecordings ? base + " Recordings are kept and removed with their results." : base
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Image(systemName: query.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
        .font(.system(size: 30)).foregroundStyle(Theme.ink3)
      Text(query.isEmpty ? "No results yet" : "No match").textRole(.body, weight: .semibold)
      Text(query.isEmpty
           ? (history.retention == .memoryOnly ? "History is set to memory only." : "Your dictations are listed here, newest first.")
           : "Try another word.")
        .textRole(.support, color: Theme.ink2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// A search box in the app's look.
struct SearchField: View {
  @Binding var text: String
  var prompt: String
  var width: CGFloat = 300

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink3)
      TextField(prompt, text: $text)
        .textFieldStyle(.plain)
        .textRole(.body)
      if !text.isEmpty {
        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
          .buttonStyle(PressScaleStyle())
      }
    }
    .padding(.horizontal, 10)
    .frame(width: width, height: 34)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
  }
}
