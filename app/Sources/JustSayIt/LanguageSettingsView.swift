import AppKit
import JSICore
import SwiftUI

/// Settings card "Languages you speak": the languages dictation may pick from. Auto (nothing chosen) lets Whisper
/// detect among all of its languages; a choice restricts detection to it, so an impossible guess such as Indonesian
/// can't happen. The first language is the Primary one (it gets a small head start when the guess is close), the rest
/// are "Also speak". Saved in UserDefaults (`preferredLanguages`, in that order); the engine reads it for every dictation.
///
/// In the preview (`MainModel.live == false`) nothing is read from or written to UserDefaults: the card starts from
/// `--preview-languages=yue,en` (default Auto) and `--preview-locales=en-HK,zh-Hant-HK` stands in for the Mac's list.
struct LanguageSettingsView: View {
  @EnvironmentObject var model: MainModel
  @State private var selected: [String] = []
  @State private var custom = false            // "My languages" is on (even while nothing is picked yet)
  @State private var lastCustom: [String] = [] // restored when switching Auto -> My languages again
  @State private var loaded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// What the Mac's language list suggests (Cantonese for a Hong Kong Mac). The preview can fake the list.
  static func suggestion(live: Bool) -> [String] {
    var locales = Locale.preferredLanguages
    if !live, let fake = previewArg("--preview-locales=") { locales = fake.split(separator: ",").map(String.init) }
    return LanguagePreference.suggestion(fromLocales: locales)
  }

  /// The saved choice (the preview reads `--preview-languages=` instead and never touches UserDefaults).
  static func currentPreferred(live: Bool) -> [String] {
    if live { return LanguagePreference.stored() }
    return LanguagePreference.normalized((previewArg("--preview-languages=") ?? "").split(separator: ",").map(String.init))
      .filter { LanguagePreference.language(for: $0) != nil }
  }

  /// `--name=value` from the command line (preview only).
  static func previewArg(_ prefix: String) -> String? {
    CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
  }

  private var suggestion: [String] { Self.suggestion(live: model.live) }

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
        SuggestionRow(suggestion: suggestion) { apply(suggestion) }
      }

      if custom {
        LanguageEditor(selected: $selected, onChange: changed)
        Text(footnote)
          .textRole(.support, color: Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("Auto: JustSayIt listens and works out the language each time.")
          .textRole(.support, color: Theme.ink2)
      }

      ThemeDivider()
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Test my voice").textRole(.body, weight: .semibold)
          Text("About a minute: read 3 short sentences. JustSayIt shows what Auto heard next to what your languages heard.")
            .textRole(.support, color: Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Button { model.voiceCheckLanguages = voiceCheckSet } label: { Label("Test my voice", systemImage: "waveform") }
          .buttonStyle(PillButtonStyle(kind: .primary))
          .disabled(voiceCheckSet.isEmpty)
      }
    }
    .onAppear(perform: load)
  }

  /// The languages the voice check compares Auto against: the choice, else the Mac's suggestion.
  private var voiceCheckSet: [String] { selected.isEmpty ? suggestion : selected }

  private var footnote: String {
    switch selected.count {
    case 0: return "Pick at least one language. Until then JustSayIt stays on Auto."
    case 1: return "Only \(LanguagePreference.englishName(selected[0])). Language detection is skipped, so dictation starts a little faster."
    default: return "Only these \(selected.count) are used, starting with your next dictation. The Primary language gets a small head start when the guess is close. Chinese is written in Traditional characters."
    }
  }

  // MARK: state

  private func load() {
    guard !loaded else { return }
    loaded = true
    let start = Self.currentPreferred(live: model.live)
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
      }
    }
    persist()
  }

  private func apply(_ codes: [String]) {
    withAnimation(reduceMotion ? nil : Theme.panel) {
      custom = true
      selected = codes
    }
    changed()
  }

  private func changed() {
    lastCustom = selected
    persist()
  }

  private func persist() {
    guard model.live else { return }   // the preview never writes the real app's defaults
    LanguagePreference.save(selected)
  }
}

/// "Suggested from your Mac: Cantonese, English  [Use these]".
struct SuggestionRow: View {
  let suggestion: [String]
  let use: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.blueText)
      Text("Suggested from your Mac: \(suggestion.map(LanguagePreference.englishName).joined(separator: ", "))")
        .textRole(.support, color: Theme.ink2)
        .fixedSize(horizontal: false, vertical: true)
      Button("Use these", action: use)
        .buttonStyle(PillButtonStyle(kind: .primary))
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.blueWash))
  }
}

/// The ordered language picker: one Primary language, then "Also speak". Chips with a menu (Make primary / Remove),
/// quick picks for the common languages and "+ Add language" with a searchable list of all of them.
struct LanguageEditor: View {
  @Binding var selected: [String]
  var onChange: () -> Void = {}
  @State private var adding = false
  @State private var query = ""
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var primary: String? { selected.first }
  private var others: [String] { Array(selected.dropFirst()) }
  private var quickLeft: [String] { LanguagePreference.quickPicks.filter { !selected.contains($0) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let primary {
        row("Primary") { chip(primary, isPrimary: true) }
        row("Also speak") {
          FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(others, id: \.self) { chip($0, isPrimary: false) }
            ForEach(quickLeft, id: \.self) { addQuick($0) }
            addButton
          }
        }
      } else {
        row("Pick") {
          FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(quickLeft, id: \.self) { addQuick($0) }
            addButton
          }
        }
      }
      if adding { picker }
    }
  }

  private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(title).textRole(.support, color: Theme.ink3, weight: .semibold)
        .frame(width: 74, alignment: .leading)
        .frame(minHeight: 30, alignment: .leading)
      content().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func chipLabel(_ code: String, isPrimary: Bool) -> some View {
    let title = LanguagePreference.language(for: code)?.chipTitle ?? code
    return HStack(spacing: 6) {
      Text(title).textRole(.support, color: Theme.blueText, weight: .semibold)
      Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.blueText.opacity(0.8))
    }
    .padding(.horizontal, 12)
    .frame(minHeight: 30)
    .background(Capsule(style: .continuous).fill(isPrimary ? Theme.blueWashStrong : Theme.blueWash))
    .overlay(Capsule(style: .continuous).stroke(Theme.blueText.opacity(isPrimary ? 0.45 : 0.25), lineWidth: 1))
  }

  private func chip(_ code: String, isPrimary: Bool) -> some View {
    Menu {
      if !isPrimary { Button("Make primary") { makePrimary(code) } }
      Button("Remove", role: .destructive) { remove(code) }
    } label: { chipLabel(code, isPrimary: isPrimary) }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonStyle(.plain)
      .fixedSize()
      .accessibilityLabel("\(LanguagePreference.englishName(code))\(isPrimary ? ", primary" : "")")
  }

  private func addQuick(_ code: String) -> some View {
    let title = LanguagePreference.language(for: code)?.chipTitle ?? code
    return Button { add(code) } label: {
      HStack(spacing: 5) {
        Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
        Text(title).textRole(.support, color: Theme.ink2, weight: .medium)
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 30)
      .background(Capsule(style: .continuous).fill(Theme.field))
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .accessibilityLabel("Add \(LanguagePreference.englishName(code))")
  }

  private var addButton: some View {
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

  /// The searchable list of every language that is not already chosen.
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

  // MARK: changes (the first language is the Primary one)

  private func add(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) { if !selected.contains(code) { selected.append(code) } }
    onChange()
  }

  private func remove(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) { selected.removeAll { $0 == code } }
    onChange()
  }

  private func makePrimary(_ code: String) {
    withAnimation(reduceMotion ? nil : Theme.feedback) {
      selected.removeAll { $0 == code }
      selected.insert(code, at: 0)
    }
    onChange()
  }
}

/// The one-time card of the first launch with this version: "Which languages do you speak?". Shown over the main
/// window until the user saves or skips (Skip keeps Auto). Prefilled from the Mac's language list.
struct LanguageSetupCard: View {
  @EnvironmentObject var model: MainModel
  @State private var selected: [String] = []
  @State private var loaded = false

  private var suggestion: [String] { LanguageSettingsView.suggestion(live: model.live) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Which languages do you speak?").textRole(.title)
        Text("JustSayIt only picks from these, so it won't mistake Cantonese for Indonesian. You can change this in Settings.")
          .textRole(.body, color: Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      LanguageEditor(selected: $selected)
      if !suggestion.isEmpty, selected != suggestion {
        SuggestionRow(suggestion: suggestion) { selected = suggestion }
      }
      HStack(spacing: 10) {
        Button { model.voiceCheckLanguages = selected.isEmpty ? suggestion : selected } label: { Label("Test my voice (1 min)", systemImage: "waveform") }
          .buttonStyle(PillButtonStyle(kind: .primary))
          .disabled(selected.isEmpty && suggestion.isEmpty)
        Spacer(minLength: 8)
        Button("Skip (Auto)") { finish(save: false) }
          .buttonStyle(PillButtonStyle(kind: .neutral))
        Button("Save") { finish(save: true) }
          .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          .disabled(selected.isEmpty)
      }
    }
    .padding(22)
    .frame(width: 560)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
    .shadow(color: Theme.shadow.opacity(2.5), radius: 24, x: 0, y: 8)
    .onAppear {
      guard !loaded else { return }
      loaded = true
      selected = suggestion   // prefilled; "Save" keeps it, "Skip" ignores it
    }
  }

  private func finish(save: Bool) {
    if model.live { LanguagePreference.save(save ? selected : []) }   // [] = Auto, and it marks the step as done
    withAnimation(Theme.panel) { model.showLanguageSetup = false }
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
