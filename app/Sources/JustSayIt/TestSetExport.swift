import AppKit
import JSICore

extension HistoryStore {
  /// The annotated rows as test-set items, with the saved recording of each (when there is one).
  /// The export itself (folder, JSONL, audio copy) lives in `TestSetExporter` (JSICore), which is unit tested.
  func testSetItems() -> [TestSetItem] {
    annotatedItems.map { r in
      TestSetItem(id: r.id, date: r.date, mode: r.mode, detectedLang: r.lang, trueLang: r.trueLang, text: r.text,
                  correctText: r.correctText, note: r.note, speechSeconds: r.speechSeconds, audioURL: recordingURL(for: r))
    }
  }
}

/// The panel part of "Export test set…": choose a folder, write the test set, show it in Finder.
@MainActor
enum TestSetPanel {
  /// Returns a short line to show (nil when the person cancelled).
  static func run(history: HistoryStore) async -> String? {
    history.flush()   // a recording still being written must be on disk before it is copied
    let items = history.testSetItems()
    guard !items.isEmpty else { return "No notes to export" }
    let panel = NSOpenPanel()
    panel.title = "Export test set"
    panel.message = "Choose where to put the test set folder."
    panel.prompt = "Export here"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let parent = panel.url else { return nil }
    do {
      let result = try await Task.detached { try TestSetExporter.export(items, into: parent) }.value
      NSWorkspace.shared.activateFileViewerSelecting([result.folder])
      return TestSetExporter.summary(result)
    } catch {
      return "Export failed: \(error.localizedDescription)"
    }
  }
}
