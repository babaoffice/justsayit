import AppKit
import JSICore
import SwiftUI

/// Settings card "Languages you speak": the languages dictation may pick from. Auto (nothing chosen) lets Whisper
/// detect among all of its languages; a choice restricts detection to it, so an impossible guess such as Indonesian
/// can't happen. Saved in UserDefaults (`preferredLanguages`); the engine reads it for every dictation.
///
/// In the preview (`MainModel.live == false`) nothing is read from or written to UserDefaults: the card starts from
/// `--preview-languages=yue,en` (default Auto) and `--preview-locales=en-HK,zh-Hant-HK` stands in for the Mac's list.
struct LanguageSettingsView: View {
  @EnvironmentObject var model: MainModel
  @State private var selected: [String] = []
  @State private var custom = false            // "My languages" is on (even while nothing is picked yet)
  @State private var lastCustom: [String] = [] // restored when switching Auto -> My languages again
  @State private var adding = false
  @State private var query = ""
  @State private var loaded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var suggestion: [String] {
    var locales = Locale.preferredLanguages
    if !model.live, let fake = Self.previewArg("--preview-locales=") { locales = fake.split(separator: ",").map(String.init) }
    return LanguagePreference.suggestion(fromLocales: locales)
  }

  var body: some View {
    SettingsCard {
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Languages you speak").textRole(.body, weight: .semibold)
          Text("JustSayIt only picks from these. Choose Auto to detect all 99 languages.")
            .textRole(.support, color: Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        ThemeSegmented(options: [(false, "Auto"), (true, "My languages")], selection: Binding(get: { custom }, set: setCustom), width: 210)
      }

      if !custom || selected.isEmpty, !suggestion.isEmpty, suggestion != selected {
        suggestionRow
      }

      if custom {
        FlowLayout(spacing: 8, lineSpacing: 8) {
          ForEach(chips, id: \.self) { code in chip(code) }
          addChip
        }
        if adding { picker }
        Text(footnote)
          .textRole(.support, color: Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("Auto: JustSayIt listens and works out the language each time.")
          .textRole(.support, color: Theme.ink2)
      }
    }
    .onAppear(perform: load)
  }

  // MARK: pieces

  /// Quick picks first, then any other chosen language in the order it was added.
  private var chips: [String] {
    LanguagePreference.quickPicks + selected.filter { !LanguagePreference.quickPicks.contains($0) }
  }

  private var suggestionRow: some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.blueText)
      Text("Suggested from your Mac: \(suggestion.map(LanguagePreference.englishName).joined(separator: ", "))")
        .textRole(.support, color: Theme.ink2)
        .fixedSize(horizontal: false, vertical: true)
      Button("Use these") { apply(suggestion) }
        .buttonStyle(PillButtonStyle(kind: .primary))
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.blueWash))
  }

  private func chip(_ code: String) -> some View {
    let on = selected.contains(code)
    let title = LanguagePreference.language(for: code)?.chipTitle ?? code
    return Button { toggle(code) } label: {
      HStack(spacing: 6) {
        Text(title).textRole(.support, color: on ? Theme.blueText : Theme.ink2, weight: on ? .semibold : .medium)
        if on { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.blueText.opacity(0.8)) }
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 30)
      .background(Capsule(style: .continuous).fill(on ? Theme.blueWashStrong : Theme.field))
      .overlay(Capsule(style: .continuous).stroke(on ? Theme.blueText.opacity(0.35) : .clear, lineWidth: 1))
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .accessibilityLabel(on ? "Remove \(LanguagePreference.englishName(code))" : "Add \(LanguagePreference.englishName(code))")
  }

  private var addChip: some View {
    Button { withAnimation(reduceMotion ? nil : Theme.panel) { adding.toggle(); query = "" } } label: {
      HStack(spacing: 5) {
        Image(systemName: adding ? "chevron.up" : "plus").font(.system(size: 10, weight: .bold))
        Text("Add language").textRole(.support, color: Theme.blueText, weight: .medium)
      }
      .foregroundStyle(Theme.blueText)
      .padding(.horizontal, 12)
      .frame(minHeight: 30)
      .overlay(Capsule(style: .continuous).stroke(Theme.blueText.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
  }

  /// The searchable list of every language that is not already a chip.
  private var picker: some View {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let rest = LanguagePreference.all.filter { l in
      !LanguagePreference.quickPicks.contains(l.code) && !selected.contains(l.code)
        && (q.isEmpty || l.english.lowercased().contains(q) || l.native.lowercased().contains(q) || l.code == q)
    }
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.ink3)
        TextField("Search languages", text: $query)
          .textFieldStyle(.plain)
          .textRole(.body)
      }
      .padding(.horizontal, 10).frame(minHeight: 32)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(rest) { l in PickerRow(language: l) { add(l.code) } }
          if rest.isEmpty {
            Text("No language matches “\(query)”.").textRole(.support, color: Theme.ink3).padding(10)
          }
        }
      }
      .frame(height: 176)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
  }

  private var footnote: String {
    switch selected.count {
    case 0: return "Pick at least one language. Until then JustSayIt stays on Auto."
    case 1: return "Only \(LanguagePreference.englishName(selected[0])). Language detection is skipped, so dictation starts a little faster."
    default: return "Only these \(selected.count) are used, starting with your next dictation. Chinese is written in Traditional characters."
    }
  }

  // MARK: state

  private func load() {
    guard !loaded else { return }
    loaded = true
    let start: [String]
    if model.live {
      start = LanguagePreference.stored()
    } else {
      start = LanguagePreference.normalized((Self.previewArg("--preview-languages=") ?? "").split(separator: ",").map(String.init))
        .filter { LanguagePreference.language(for: $0) != nil }
    }
    selected = start
    lastCustom = start
    custom = !start.isEmpty
  }

  private func setCustom(_ on: Bool) {
    withAnimation(reduceMotion ? nil : Theme.panel) {
      if on {
        custom = true
        selected = lastCustom
      } else {
        if !selected.isEmpty { lastCustom = selected }
        custom = false
        selected = []
        adding = false
      }
    }
    persist()
  }

  private func toggle(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) {
      if let i = selected.firstIndex(of: code) { selected.remove(at: i) } else { selected.append(code) }
    }
    lastCustom = selected
    persist()
  }

  private func add(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) {
      if !selected.contains(code) { selected.append(code) }
    }
    lastCustom = selected
    persist()
  }

  private func apply(_ codes: [String]) {
    withAnimation(reduceMotion ? nil : Theme.panel) {
      custom = true
      selected = codes
    }
    lastCustom = codes
    persist()
  }

  private func persist() {
    guard model.live else { return }   // the preview never writes the real app's defaults
    LanguagePreference.save(selected)
  }

  /// `--name=value` from the command line (preview only).
  private static func previewArg(_ prefix: String) -> String? {
    CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
  }
}

private struct PickerRow: View {
  let language: LanguagePreference.Language
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack {
        Text(language.english).textRole(.body)
        if language.native != language.english { Text(language.native).textRole(.support, color: Theme.ink3) }
        Spacer(minLength: 8)
        Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.blueText).opacity(hovered ? 1 : 0)
      }
      .padding(.horizontal, 12).frame(minHeight: 32)
      .background(hovered ? Theme.hover : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

/// Left-to-right rows that wrap, for the chips.
private struct FlowLayout: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
    for s in subviews {
      let size = s.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width { x = 0; y += rowHeight + lineSpacing; rowHeight = 0 }
      x += size.width + spacing
      maxX = max(maxX, x - spacing)
      rowHeight = max(rowHeight, size.height)
    }
    return CGSize(width: proposal.width ?? maxX, height: y + rowHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
    for s in subviews {
      let size = s.sizeThatFits(.unspecified)
      if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + lineSpacing; rowHeight = 0 }
      s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
  }
}
