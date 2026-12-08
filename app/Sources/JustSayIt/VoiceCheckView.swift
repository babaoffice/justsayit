import AppKit
import JSICore
import JSIEngine
import SwiftUI

/// The optional voice check: the user reads three short sentences; each recording is transcribed twice, with Auto and
/// with their languages, and compared with the sentence. Results, a character error rate and Dictionary suggestions.
///
/// - Records with the normal `Recorder` (16 kHz mono, in memory), transcribes in `raw` mode (no cleanup, so the numbers
///   are about the speech recognition only).
/// - The clips are saved under `recordings/voice-check/` (AAC, mode 0600, not in backups) so the team can re-run
///   them; the card says so and offers "Delete clips". In the preview nothing is recorded, saved or transcribed.
@MainActor
final class VoiceCheckModel: ObservableObject {
  struct Outcome: Equatable {
    var text: String
    var lang: String
    var errorRate: Double
  }

  struct Result: Identifiable, Equatable {
    var prompt: VoiceCheck.Prompt
    var auto: Outcome
    var chosen: Outcome
    var id: String { prompt.id }
  }

  enum Phase: Equatable { case intro, ready(Int), recording(Int), working(Int), results }

  let languages: [String]
  let prompts: [VoiceCheck.Prompt]
  let live: Bool
  @Published private(set) var phase: Phase = .intro
  @Published private(set) var results: [Result] = []
  @Published private(set) var seconds: Double = 0
  @Published var problem: String?
  @Published private(set) var added: Set<String> = []

  private let recorder = Recorder()
  private var timer: Timer?
  private let stamp: String

  init(languages: [String], live: Bool) {
    self.languages = LanguagePreference.normalized(languages)
    self.prompts = VoiceCheck.prompts(for: languages)
    self.live = live
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    stamp = f.string(from: Date())
  }

  var step: Int {
    switch phase {
    case .ready(let i), .recording(let i), .working(let i): return i
    default: return 0
    }
  }

  func begin() { problem = nil; phase = .ready(0) }

  func startRecording() {
    guard case .ready(let i) = phase else { return }
    problem = nil
    guard live else { phase = .recording(i); return }
    do { try recorder.start() } catch { problem = "Can't use the microphone: \(error.localizedDescription)"; return }
    seconds = 0
    phase = .recording(i)
    let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.seconds = self.recorder.seconds
        if self.seconds >= 20 { self.stopRecording() }
      }
    }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func stopRecording() {
    guard case .recording(let i) = phase else { return }
    timer?.invalidate(); timer = nil
    let samples = recorder.stop()
    guard live else { return }
    guard samples.count >= 8000 else {   // under 0.5 s
      problem = "That was too short. Try again."
      phase = .ready(i)
      return
    }
    phase = .working(i)
    let prompt = prompts[i]
    let name = "\(stamp)-\(i + 1)-\(prompt.kind)"
    Task {
      do {
        guard let transcribe = AppBridge.transcribe else { throw EngineError.notReady("The speech engine is not running") }
        _ = try? RecordingStore.defaultStore.saveVoiceCheck(samples: samples, name: name)
        let a = try await transcribe(samples, .raw, [])
        let c = try await transcribe(samples, .raw, languages)
        func outcome(_ r: TranscriptionResult) -> Outcome {
          Outcome(text: r.text, lang: r.lang, errorRate: VoiceCheck.characterErrorRate(reference: prompt.text, heard: r.text))
        }
        results.append(Result(prompt: prompt, auto: outcome(a), chosen: outcome(c)))
        phase = i + 1 < prompts.count ? .ready(i + 1) : .results
      } catch {
        problem = "Failed: \(error.localizedDescription)"
        phase = .ready(i)
      }
    }
  }

  func cancel() {
    timer?.invalidate(); timer = nil
    recorder.cancel()
  }

  // MARK: results

  var meanAuto: Double { results.isEmpty ? 0 : results.map(\.auto.errorRate).reduce(0, +) / Double(results.count) }
  var meanChosen: Double { results.isEmpty ? 0 : results.map(\.chosen.errorRate).reduce(0, +) / Double(results.count) }

  /// Latin words the transcripts lost (from the mixed sentence, else any), for the Dictionary.
  var suggestions: [String] {
    var seen = Set<String>(), out: [String] = []
    for r in results where r.prompt.kind == "mixed" {
      for w in VoiceCheck.missedWords(reference: r.prompt.text, heard: r.chosen.text)
      where seen.insert(w.lowercased()).inserted { out.append(w) }
    }
    return out
  }

  func add(_ word: String, to vocab: VocabularyStore) {
    if live { vocab.add(word) }
    added.insert(word)
  }

  /// Preview only: canned results so the card can be checked without a microphone or the engine.
  func loadPreview(_ state: String) {
    func o(_ t: String, _ l: String, _ ref: String) -> Outcome { Outcome(text: t, lang: l, errorRate: VoiceCheck.characterErrorRate(reference: ref, heard: t)) }
    let p = prompts
    switch state {
    case "ready": phase = .ready(0)
    case "recording": phase = .recording(1); seconds = 4.2
    case "results":
      results = [
        Result(prompt: p[0], auto: o("我聽日下晝三點同客開會 記得幫我準備份報價單", "id", p[0].text), chosen: o("我聽日下晝三點同客開會，記得幫我準備份報價單。", "yue", p[0].text)),
        Result(prompt: p[1], auto: o("Please send the updated proposal to the client before Friday.", "en", p[1].text), chosen: o("Please send the updated proposal to the client before Friday.", "en", p[1].text)),
      ]
      if p.count > 2 {
        results.append(Result(prompt: p[2], auto: o("今晚 sent 份 台 俾 client，順手 chat 埋 get hub 個 PR。", "yue", p[2].text),
                              chosen: o("今晚 send 份 台 俾 client，順手 check 埋 get hub 個 PR。", "yue", p[2].text)))
      }
      phase = .results
    default: phase = .intro
    }
  }
}

struct VoiceCheckView: View {
  @EnvironmentObject var model: MainModel
  @EnvironmentObject var vocab: VocabularyStore
  @StateObject private var check: VoiceCheckModel

  init(languages: [String], live: Bool) {
    _check = StateObject(wrappedValue: VoiceCheckModel(languages: languages, live: live))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Test my voice").textRole(.title)
          Text(subtitle).textRole(.body, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 12)
        Button { close() } label: {
          Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
            .frame(width: 28, height: 28).background(Circle().fill(Theme.hover))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Close")
      }
      content
      if let p = check.problem { Text(p).textRole(.support, color: Theme.danger) }
    }
    .padding(22)
    .frame(width: 640)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
    .shadow(color: Theme.shadow.opacity(2.5), radius: 24, x: 0, y: 8)
    .onAppear {
      if !model.live, let s = LanguageSettingsView.previewArg("--preview-voicecheck=") { check.loadPreview(s) }
    }
    .onDisappear { check.cancel() }
  }

  private var subtitle: String {
    let names = check.languages.isEmpty ? "your languages" : check.languages.map(LanguagePreference.englishName).joined(separator: ", ")
    switch check.phase {
    case .results: return "Auto (all languages) next to \(names). Lower is better."
    default: return "Read \(check.prompts.count) short sentences out loud. Each one is transcribed with Auto and with \(names)."
    }
  }

  @ViewBuilder private var content: some View {
    switch check.phase {
    case .intro: intro
    case .ready(let i), .recording(let i), .working(let i): stepView(i)
    case .results: ScrollView { resultsView.padding(.trailing, 4) }.frame(maxHeight: 400)
    }
  }

  private var intro: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(check.prompts.enumerated()), id: \.element.id) { i, p in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(i + 1)").textRole(.support, color: Theme.blueText, weight: .semibold).frame(width: 18)
            Text(p.text).textRole(.body).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
      Text("The clips are saved on this Mac only (Application Support > JustSayIt > recordings > voice-check), never uploaded. You can delete them afterwards.")
        .textRole(.support, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
      HStack { Spacer(); Button("Start") { check.begin() }.buttonStyle(PillButtonStyle(kind: .primary, filled: true)) }
    }
  }

  private func stepView(_ i: Int) -> some View {
    let prompt = check.prompts[i]
    let recording = check.phase == .recording(i)
    let working = check.phase == .working(i)
    return VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Text("Sentence \(i + 1) of \(check.prompts.count)").textRole(.support, color: Theme.ink3, weight: .semibold)
        Text(prompt.label).textRole(.support, color: Theme.blueText, weight: .medium)
          .padding(.horizontal, 7).background(Capsule(style: .continuous).fill(Theme.blueWash))
      }
      Text(prompt.text)
        .textRole(.title)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.blueWash))
      HStack(spacing: 12) {
        if working {
          ProgressView().controlSize(.small)
          Text("Transcribing with Auto and with your languages…").textRole(.support, color: Theme.ink2)
        } else if recording {
          Circle().fill(Theme.danger).frame(width: 9, height: 9)
          Text(String(format: "Recording  %.1f s", check.seconds)).textRole(.support, color: Theme.ink2).monospacedDigit()
          Spacer()
          Button { check.stopRecording() } label: { Label("Stop", systemImage: "stop.fill") }
            .buttonStyle(PillButtonStyle(kind: .danger, filled: true))
        } else {
          Text("Press Record, read the sentence, then press Stop.").textRole(.support, color: Theme.ink2)
          Spacer()
          Button { check.startRecording() } label: { Label("Record", systemImage: "mic.fill") }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        }
      }
    }
  }

  private var resultsView: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        summary("Auto", check.meanAuto, tint: Theme.ink2)
        summary("Your languages", check.meanChosen, tint: Theme.blueText)
        Spacer(minLength: 0)
      }
      ForEach(check.results) { r in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Text(r.prompt.label).textRole(.support, color: Theme.blueText, weight: .semibold)
            Text(r.prompt.text).textRole(.support, color: Theme.ink3).lineLimit(1)
          }
          HStack(alignment: .top, spacing: 10) {
            outcome("Auto", r.auto, better: r.auto.errorRate < r.chosen.errorRate)
            outcome("Your languages", r.chosen, better: r.chosen.errorRate < r.auto.errorRate)
          }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
      }
      if !check.suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Words it got wrong. Add them to your Dictionary so they come out right.").textRole(.support, color: Theme.ink2)
          FlowHStack(check.suggestions) { w in
            let done = check.added.contains(w)
            Button { check.add(w, to: vocab) } label: {
              HStack(spacing: 5) {
                Text(w).textRole(.support, color: done ? Theme.greenText : Theme.ink, weight: .medium)
                Image(systemName: done ? "checkmark" : "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(done ? Theme.greenText : Theme.blueText)
                if !done { Text("Add").textRole(.support, color: Theme.blueText, weight: .medium) }
              }
              .padding(.horizontal, 10).frame(minHeight: 28)
              .background(Capsule(style: .continuous).fill(done ? Theme.green.opacity(0.14) : Theme.blueWash))
            }
            .buttonStyle(PressScaleStyle())
            .disabled(done)
          }
        }
      }
      HStack {
        if check.live {
          Button("Delete clips") { _ = RecordingStore.defaultStore.deleteVoiceCheck() }
            .buttonStyle(PillButtonStyle(kind: .danger))
        }
        Spacer()
        Button("Done") { close() }.buttonStyle(PillButtonStyle(kind: .primary, filled: true))
      }
    }
  }

  private func summary(_ title: String, _ rate: Double, tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).textRole(.support, color: Theme.ink3, weight: .semibold)
      Text(VoiceCheck.percent(rate)).font(Theme.font(26, .semibold)).foregroundStyle(tint)
      Text("characters off").textRole(.support, color: Theme.ink3)
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .frame(minWidth: 150, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
  }

  private func outcome(_ title: String, _ o: VoiceCheckModel.Outcome, better: Bool) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(title).textRole(.support, color: Theme.ink3, weight: .semibold)
        if let l = languageName(o.lang) { Text(l).textRole(.support, color: Theme.ink3) }
        Spacer(minLength: 0)
        Text(VoiceCheck.percent(o.errorRate))
          .textRole(.support, color: better ? Theme.greenText : Theme.ink2, weight: .semibold)
      }
      Text(o.text.isEmpty ? "(nothing heard)" : o.text).textRole(.body).fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(better ? Theme.green.opacity(0.5) : Theme.border, lineWidth: 1))
  }

  private func close() {
    check.cancel()
    withAnimation(Theme.panel) { model.voiceCheckLanguages = nil }
  }
}

/// Wrapping row of small views (the Dictionary suggestions).
private struct FlowHStack<Item: Hashable, Content: View>: View {
  let items: [Item]
  let content: (Item) -> Content
  init(_ items: [Item], @ViewBuilder content: @escaping (Item) -> Content) { self.items = items; self.content = content }

  var body: some View {
    WrapLayout(spacing: 8) { ForEach(items, id: \.self) { content($0) } }
  }
}

private struct WrapLayout: Layout {
  var spacing: CGFloat = 8
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
    for s in subviews {
      let sz = s.sizeThatFits(.unspecified)
      if x > 0 && x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
      x += sz.width + spacing; maxX = max(maxX, x - spacing); rowH = max(rowH, sz.height)
    }
    return CGSize(width: proposal.width ?? maxX, height: y + rowH)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
    for s in subviews {
      let sz = s.sizeThatFits(.unspecified)
      if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
      s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
      x += sz.width + spacing; rowH = max(rowH, sz.height)
    }
  }
}
