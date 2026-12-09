import JSICore
import SwiftUI

/// "Note" on a History row: mark what language it really was and what it should have said, for a test set.
struct NoteButton: View {
  let item: HistoryItem
  @Binding var open: Bool
  @EnvironmentObject private var history: HistoryStore
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 5) {
        Image(systemName: item.hasAnnotation ? "tag.fill" : "tag").font(.system(size: 11, weight: .semibold))
        Text("Note")
      }
      .fixedSize()
      .textRole(.support, color: Theme.blueText, weight: .medium)
      .padding(.horizontal, 10)
      .frame(minHeight: 28)
      .background(Capsule(style: .continuous).fill(open || item.hasAnnotation ? Theme.blueWashStrong : (hovering ? Theme.blueWashStrong : Theme.blueWash)))
      .offset(y: hovering && !reduceMotion ? -1 : 0)
    }
    .buttonStyle(PressScaleStyle())
    .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
    .onHover { hovering = $0 }
    .help("Mark what language this really was and what it should say")
    .popover(isPresented: $open, arrowEdge: .bottom) {
      NoteEditor(item: item) { open = false }
        .environmentObject(history)
    }
  }
}

/// The small marker on a row that has a note: tag icon and the language it really was.
struct NoteMarker: View {
  let item: HistoryItem

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "tag.fill").font(.system(size: 9, weight: .semibold))
      if let l = AnnotationLanguage.label(item.trueLang) { Text(l) }
    }
    .textRole(.support, color: Theme.blueText, weight: .medium)
    .padding(.horizontal, 7)
    .background(Capsule(style: .continuous).fill(Theme.blueWashStrong))
    .help(item.note ?? "This result has a note")
  }
}

/// The popover: language it really was, correct text, comment, Save and Clear.
struct NoteEditor: View {
  let item: HistoryItem
  let close: () -> Void
  @EnvironmentObject private var history: HistoryStore
  @State private var lang: String?
  @State private var correct: String
  @State private var comment: String
  @State private var mistake: String?

  init(item: HistoryItem, close: @escaping () -> Void) {
    self.item = item
    self.close = close
    _lang = State(initialValue: item.trueLang)
    _correct = State(initialValue: item.correctText ?? item.text)
    _comment = State(initialValue: item.note ?? "")
    _mistake = State(initialValue: item.mistake)
  }

  /// Tapping the chosen language again takes the choice back.
  private var langBinding: Binding<String?> {
    Binding(get: { lang }, set: { new in lang = (new == lang) ? nil : new })
  }

  private var canSave: Bool {
    lang != nil || mistake != nil
      || !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || correct.trimmingCharacters(in: .whitespacesAndNewlines) != item.text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Note").textRole(.body, weight: .semibold)

      VStack(alignment: .leading, spacing: 6) {
        Text("What language was it really?").textRole(.support, color: Theme.ink2, weight: .medium)
        ThemeSegmented(options: AnnotationLanguage.options.map { (Optional($0.code), $0.label) }, selection: langBinding)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Correct text").textRole(.support, color: Theme.ink2, weight: .medium)
        TextEditor(text: $correct)
          .textRole(.body)
          .scrollContentBackground(.hidden)
          .padding(6)
          .frame(height: 96)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("What went wrong?").textRole(.support, color: Theme.ink2, weight: .medium)
        FlowLayout(spacing: 6, lineSpacing: 6) {
          ForEach(ImproveMistake.allCases, id: \.rawValue) { m in
            MistakeChip(label: m.label, selected: mistake == m.rawValue) { mistake = (mistake == m.rawValue) ? nil : m.rawValue }
          }
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Comment").textRole(.support, color: Theme.ink2, weight: .medium)
        TextField("e.g. ChatDaddy was dropped", text: $comment)
          .textFieldStyle(.plain)
          .textRole(.body)
          .padding(.horizontal, 10)
          .frame(height: 34)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
      }

      if history.retention == .memoryOnly {
        VStack(alignment: .leading, spacing: 8) {
          Text("History is set to keep nothing. Notes and recordings are deleted when you quit.")
            .textRole(.support, color: Theme.danger, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
          Button { history.retention = .forever } label: {
            Label("Keep results forever", systemImage: "clock.arrow.circlepath")
          }
          .buttonStyle(PillButtonStyle(kind: .primary))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.dangerWash))
      }

      HStack(spacing: 8) {
        Button("Clear") {
          history.clearAnnotation(id: item.id)
          close()
        }
        .buttonStyle(PillButtonStyle(kind: .danger))
        .disabled(!item.hasAnnotation)
        Spacer(minLength: 0)
        Button("Save") {
          history.annotate(id: item.id, trueLang: lang, correctText: correct, note: comment, mistake: mistake)
          close()
        }
        .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        .disabled(!canSave)
      }
    }
    .padding(16)
    .frame(width: 360)
  }
}

/// One small choice in the note editor: tap to pick, tap again to take it back.
private struct MistakeChip: View {
  let label: String
  let selected: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Text(label)
        .textRole(.support, color: selected ? Theme.blueText : Theme.ink2, weight: .medium)
        .padding(.horizontal, 10)
        .frame(minHeight: 26)
        .background(Capsule(style: .continuous).fill(selected ? Theme.blueWashStrong : (hovering ? Theme.blueWash : Theme.field)))
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
