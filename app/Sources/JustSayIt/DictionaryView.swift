import AppKit
import JSICore
import SwiftUI

/// `vocab.txt`, one word or phrase per line, edited from the window. Saved in the same format JSICore reads
/// (one per line, mode 0600, atomic), so the engine picks a change up with the next dictation.
@MainActor
final class VocabularyStore: ObservableObject {
  @Published private(set) var words: [String] = []
  @Published var message: String?

  let url: URL
  /// false = in memory only (the preview): nothing is read from or written to the disk.
  private let persistent: Bool
  private var loadedStamp: Date?

  init(directory: URL = JSIPaths.supportDirectory) {
    url = directory.appendingPathComponent("vocab.txt")
    persistent = true
    reload()
  }

  init(inMemory words: [String]) {
    url = JSIPaths.supportDirectory.appendingPathComponent("vocab.txt")
    persistent = false
    self.words = words
  }

  /// Reads the file again (it may have been edited in TextEdit meanwhile).
  func reload() {
    guard persistent else { return }
    do {
      words = try Vocabulary.load(directory: url.deletingLastPathComponent())   // creates the starter file if missing
      loadedStamp = Self.stamp(url)
    } catch {
      message = "Can't read vocab.txt: \(error.localizedDescription)"
    }
  }

  func reloadIfChanged() {
    if persistent, Self.stamp(url) != loadedStamp { reload() }
  }

  /// Returns true when the word was added.
  @discardableResult
  func add(_ raw: String) -> Bool {
    guard let w = validated(raw, replacing: nil) else { return false }
    words.append(w)
    return save()
  }

  /// Returns true when the word was changed.
  @discardableResult
  func rename(_ old: String, to raw: String) -> Bool {
    guard let i = words.firstIndex(of: old) else { return false }
    guard let w = validated(raw, replacing: old) else { return false }
    words[i] = w
    return save()
  }

  func delete(_ word: String) {
    words.removeAll { $0 == word }
    save()
  }

  private func validated(_ raw: String, replacing old: String?) -> String? {
    let w = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !w.isEmpty else { message = nil; return nil }
    guard w.count <= Vocabulary.maxWordLength else {
      message = "Too long: keep each entry under \(Vocabulary.maxWordLength) characters."
      return nil
    }
    if words.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame && $0 != old }) {
      message = "“\(w)” is already in the list."
      return nil
    }
    if old == nil && words.count >= Vocabulary.maxWords {
      message = "The list is full (\(Vocabulary.maxWords) entries)."
      return nil
    }
    message = nil
    return w
  }

  @discardableResult
  private func save() -> Bool {
    guard persistent else { return true }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
      try PrivateFiles.writePrivate(words.joined(separator: "\n") + "\n", to: url)
      loadedStamp = Self.stamp(url)
      return true
    } catch {
      message = "Couldn't save: \(error.localizedDescription)"
      return false
    }
  }

  private static func stamp(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
  }
}

struct DictionaryView: View {
  @EnvironmentObject var store: VocabularyStore
  @EnvironmentObject var model: MainModel
  @State private var search = ""
  @State private var newWord = ""
  @State private var editing: String?
  @State private var draft = ""
  @FocusState private var editFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var shown: [String] {
    let q = search.trimmingCharacters(in: .whitespaces)
    return q.isEmpty ? store.words : store.words.filter { $0.localizedCaseInsensitiveContains(q) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageHeader(title: "Dictionary", subtitle: "Names and words JustSayIt should always spell exactly like this.")

      HStack(spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.blueText)
          TextField("Add a word or phrase", text: $newWord)
            .textFieldStyle(.plain)
            .textRole(.body)
            .onSubmit(add)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
        Button("Add", action: add)
          .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
        SearchField(text: $search, prompt: "Search", width: 220)
      }

      list

      HStack {
        if let m = store.message {
          Label(m, systemImage: "exclamationmark.triangle.fill").textRole(.support, color: Theme.danger)
        } else {
          Text("\(store.words.count) of \(Vocabulary.maxWords) entries").textRole(.support, color: Theme.ink3)
        }
        Spacer()
        Button("Open in TextEdit") {
          NSWorkspace.shared.open([store.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                  configuration: NSWorkspace.OpenConfiguration())
        }
        .buttonStyle(PressScaleStyle())
        .textRole(.support, color: Theme.blueText, weight: .medium)
        .disabled(!model.live)
      }
    }
    .padding(.horizontal, 28)
    .padding(.top, 44)
    .padding(.bottom, 20)
    .frame(maxWidth: 1040, maxHeight: .infinity, alignment: .top)
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder private var list: some View {
    if shown.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "character.book.closed").font(.system(size: 28)).foregroundStyle(Theme.ink3)
        Text(store.words.isEmpty ? "No words yet" : "No match").textRole(.body, weight: .semibold)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(shown.enumerated()), id: \.element) { i, word in
            if i > 0 { ThemeDivider().padding(.horizontal, 16) }
            WordRow(word: word, editing: $editing, draft: $draft, editFocused: $editFocused,
                    commit: { commit(word) }, begin: { beginEdit(word) })
          }
        }
        .card(padding: 0)
        .padding(2)
      }
    }
  }

  private func beginEdit(_ word: String) {
    draft = word
    editing = word
    DispatchQueue.main.async { editFocused = true }
  }

  private func commit(_ word: String) {
    if store.rename(word, to: draft) || draft.trimmingCharacters(in: .whitespaces) == word { editing = nil }
  }

  private func add() {
    if store.add(newWord) { newWord = ""; search = "" }
  }
}

struct WordRow: View {
  let word: String
  @Binding var editing: String?
  @Binding var draft: String
  var editFocused: FocusState<Bool>.Binding
  let commit: () -> Void
  let begin: () -> Void
  @EnvironmentObject var store: VocabularyStore
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 8) {
      if editing == word {
        TextField("", text: $draft)
          .textFieldStyle(.roundedBorder)
          .focused(editFocused)
          .onSubmit(commit)
          .onExitCommand { editing = nil }
        Button("Save", action: commit).buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        Button("Cancel") { editing = nil }.buttonStyle(PillButtonStyle(kind: .neutral))
      } else {
        Text(word)
          .textRole(.body)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture(count: 2, perform: begin)
        HStack(spacing: 4) {
          iconButton("pencil", help: "Edit", action: begin)
          iconButton("trash", help: "Delete", tint: Theme.danger) { store.delete(word) }
        }
        .opacity(hovering ? 1 : 0)
      }
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 44)
    .background(hovering ? Theme.hover.opacity(0.6) : .clear)
    .onHover { hovering = $0 }
  }

  private func iconButton(_ symbol: String, help: String, tint: Color = Theme.ink2, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(tint)
        .frame(width: 28, height: 28)
        .background(Circle().fill(Theme.hover))
    }
    .buttonStyle(PressScaleStyle())
    .help(help)
  }
}
