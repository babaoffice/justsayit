import AVFoundation
import JSICore
import JSIEngine
import SwiftUI

/// Plays one saved recording at a time. Only reads files the history owns (`HistoryStore.recordingURL`).
@MainActor
final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  static let shared = RecordingPlayer()
  /// The history item (audio key) that is playing now.
  @Published private(set) var playing: UUID?
  private var player: AVAudioPlayer?

  func toggle(_ item: HistoryItem, url: URL) {
    if playing == item.id { stop(); return }
    stop()
    guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
    p.delegate = self
    guard p.play() else { return }
    player = p
    playing = item.id
  }

  func stop() {
    player?.stop()
    player = nil
    playing = nil
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    DispatchQueue.main.async { MainActor.assumeIsolated { RecordingPlayer.shared.stop() } }
  }
}

/// "Run again": decodes the saved recording, transcribes it with a chosen language or mode and adds the result as a new
/// history row marked "re-run". It never pastes, never touches the clipboard and never records anything new.
@MainActor
final class RerunModel: ObservableObject {
  static let shared = RerunModel()
  /// The row that is running now (one at a time: the engine is shared with dictation).
  @Published private(set) var running: UUID?
  /// A short problem line per row ("Models are still loading").
  @Published var problems: [UUID: String] = [:]

  /// `languages`: nil = the saved "Languages you speak", [] = Auto, one code = that language, several = pick among them.
  func run(_ item: HistoryItem, history: HistoryStore, languages: [String]?, mode: Mode) {
    guard running == nil else { return }
    guard let url = history.recordingURL(for: item) else { problems[item.id] = "No recording"; return }
    guard let transcribe = AppBridge.transcribe else { problems[item.id] = "Not available in the preview"; return }
    running = item.id
    problems[item.id] = nil
    Task {
      defer { running = nil }
      do {
        let samples = try await Task.detached { try RecordingStore.samples(from: url) }.value
        let r = try await transcribe(samples, mode, languages)
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { problems[item.id] = "No speech heard"; return }
        history.add(text: text, lang: r.lang.isEmpty ? nil : r.lang, mode: mode.rawValue,
                    speechSeconds: r.speechSeconds, rerunOf: item.audioKey)
      } catch {
        problems[item.id] = "Failed: \(error.localizedDescription)"
      }
    }
  }
}

/// The round play / stop button of a row.
struct PlayButton: View {
  let item: HistoryItem
  let url: URL
  @ObservedObject private var player = RecordingPlayer.shared

  var body: some View {
    let on = player.playing == item.id
    Button { RecordingPlayer.shared.toggle(item, url: url) } label: {
      Image(systemName: on ? "stop.fill" : "play.fill")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Theme.blueText)
        .frame(width: 28, height: 28)
        .background(Circle().fill(on ? Theme.blueWashStrong : Theme.blueWash))
    }
    .buttonStyle(PressScaleStyle())
    .help(on ? "Stop" : "Play the recording")
    .accessibilityLabel(on ? "Stop playback" : "Play recording")
  }
}

/// "Run again ▾": Auto / Cantonese / Mandarin / English / your languages, then Spoken / Written / Raw.
struct RerunMenu: View {
  let item: HistoryItem
  let preferred: [String]
  @EnvironmentObject var history: HistoryStore
  @ObservedObject private var rerun = RerunModel.shared

  /// The language entries: Auto, the three main languages, the user's set and each of their other languages.
  private var languageChoices: [(title: String, languages: [String])] {
    var out: [(String, [String])] = [("Auto", []), ("Cantonese 廣東話", ["yue"]), ("Mandarin 普通話", ["zh"]), ("English", ["en"])]
    if preferred.count >= 2 {
      out.append(("My languages (\(preferred.map(LanguagePreference.englishName).joined(separator: ", ")))", preferred))
    }
    for code in preferred where !["yue", "zh", "en"].contains(code) {
      out.append((LanguagePreference.displayName(code), [code]))
    }
    return out
  }

  private var itemMode: Mode { Mode(rawValue: item.mode) ?? .spoken }
  /// Changing only the mode keeps the language the dictation was made in.
  private var itemLanguages: [String]? { item.lang.flatMap { $0.isEmpty ? nil : [$0] } }

  var body: some View {
    let busy = rerun.running == item.id
    Menu {
      Section("Language") {
        ForEach(languageChoices, id: \.title) { c in
          Button(c.title) { rerun.run(item, history: history, languages: c.languages, mode: itemMode) }
        }
      }
      Section("Mode") {
        ForEach(Mode.allCases, id: \.self) { m in
          Button(modeLabel(m.rawValue)) { rerun.run(item, history: history, languages: itemLanguages, mode: m) }
        }
      }
    } label: {
      HStack(spacing: 5) {
        if busy { ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12) }
        else { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)) }
        Text(busy ? "Running…" : "Run again")
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
      }
      .textRole(.support, color: Theme.blueText, weight: .medium)
      .padding(.horizontal, 10)
      .frame(minHeight: 28)
      .background(Capsule(style: .continuous).fill(Theme.blueWash))
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .fixedSize()
    .disabled(rerun.running != nil)
    .help("Transcribe this recording again with another language or mode. The result is added as a new row; nothing is pasted.")
  }
}
