import AppKit
import SwiftUI

/// What the overlay pill shows and the numbers it draws. Updated by `Overlay`; read by `OverlayPillView`.
@MainActor
final class OverlayModel: ObservableObject {
  enum Phase: Equatable {
    case recording(handsFree: Bool)
    case analysing
    case success
    case notice(String)
    case cancelled
    case error(String)
  }

  @Published var phase: Phase = .notice("")
  @Published var bars = [Float](repeating: 0, count: OverlayModel.barCount)
  @Published var elapsed = 0
  /// The smoothed live input level (0...1) that drives the pill's waveform glyph.
  @Published var level: Float = 0
  @Published var key: DictationKey = .default

  static let barCount = 24
}

/// Small non-activating floating pill at the bottom-centre of the screen with the mouse.
///
///   recording  : red bars driven by the real microphone level + 0:07 + "Release ⌥ to finish" / "Tap ⌥ to finish"
///   analysing  : the last waveform, frozen, with a shimmer sweeping over it
///   success    : green tick     notice: "No speech heard"     cancelled: "Cancelled"     error: orange triangle
@MainActor
final class Overlay {
  private let panel: NSPanel
  private let model = OverlayModel()
  private let host: NSHostingView<OverlayPillView>
  private var hideTimer: Timer?
  private var trace = LevelTrace(count: OverlayModel.barCount)
  private var smoother = LevelSmoother()

  /// The pill's frame on screen (for the preview's screenshots).
  var frame: NSRect { panel.frame }
  var snapshotView: NSView? { panel.contentView }

  init() {
    panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 58),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.hasShadow = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    let (container, host) = Glass.container(OverlayPillView(model: model), cornerRadius: 20)
    self.host = host
    panel.contentView = container
  }

  // MARK: states

  /// The dictation key the hints name ("Tap ⌥ to finish").
  func setKey(_ key: DictationKey) { model.key = key }

  /// Recording starts (press): flat bars, 0:00, "Release ⌥ to finish".
  func showRecording() {
    trace.reset(); smoother = LevelSmoother()
    model.bars = trace.bars
    model.level = 0
    model.elapsed = 0
    show(.recording(handsFree: false))
  }

  /// A tap: the recording goes on hands-free.
  func setHandsFree() {
    guard case .recording = model.phase else { return }
    model.phase = .recording(handsFree: true)
    resize()
  }

  /// One tick (about 30 a second) of the real input level (0...1); the elapsed seconds of the recording.
  func push(level: Float, elapsed: Int) {
    guard case .recording = model.phase else { return }
    let smooth = smoother.step(level)
    trace.push(smooth)
    model.bars = trace.bars
    model.level = smooth
    if model.elapsed != elapsed { model.elapsed = elapsed }
  }

  /// Recording stopped: the bars freeze and the shimmer starts.
  func showAnalysing() { show(.analysing) }
  func showSuccess() { show(.success); hide(after: 0.9) }
  /// A short, neutral message (not an error), e.g. "No speech heard".
  func showNotice(_ text: String) { show(.notice(text)); hide(after: 1.8) }
  func showCancelled() { show(.cancelled); hide(after: 1.0) }
  func showError(_ text: String) { show(.error(text)); hide(after: 3.5) }

  func hide(after delay: TimeInterval = 0) {
    hideTimer?.invalidate()
    if delay <= 0 { panel.orderOut(nil); return }
    hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.panel.orderOut(nil) }
    }
  }

  private func show(_ phase: OverlayModel.Phase) {
    hideTimer?.invalidate()
    model.phase = phase
    resize()
    panel.orderFrontRegardless()
  }

  private func resize() {
    host.layoutSubtreeIfNeeded()
    let size = host.fittingSize
    let f = Glass.currentScreen().visibleFrame
    panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + 60, width: size.width, height: size.height), display: true)
    panel.invalidateShadow()
  }
}

// MARK: - views

struct OverlayPillView: View {
  @ObservedObject var model: OverlayModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    content
      .padding(.horizontal, 18)
      .padding(.vertical, 11)
      .fixedSize()
  }

  @ViewBuilder private var content: some View {
    switch model.phase {
    case .recording(let handsFree):
      VStack(spacing: 6) {
        HStack(spacing: 10) {
          // The glyph's strokes follow the real input level; the bars are the real level history.
          Image(systemName: "waveform", variableValue: Double(model.level))
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Glass.blueText)
            .frame(width: 22)
          WaveformView(bars: model.bars, shimmer: false, tint: Glass.blueText, reduceMotion: reduceMotion)
          Text(clockText(model.elapsed))
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .foregroundStyle(.primary)
            .frame(minWidth: 34, alignment: .trailing)
        }
        Text(model.key.finishHint(handsFree: handsFree))
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
    case .analysing:
      HStack(spacing: 10) {
        Image(systemName: "waveform")
          .font(.system(size: 17, weight: .medium))
          .foregroundStyle(Glass.blueText)
          .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)   // only while analysing is really going on
          .frame(width: 22)
        WaveformView(bars: model.bars, shimmer: true, tint: Glass.blueText, reduceMotion: reduceMotion)
        Text("Analysing…")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.primary)
      }
      .frame(height: 38)
    case .success:
      HStack(spacing: 8) {
        DrawnCheck(reduceMotion: reduceMotion)
        Text("Done")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.primary)
      }
      .frame(minHeight: 38)
    case .notice(let t):
      line(symbol: "mic.slash", color: .secondary, text: t)
    case .cancelled:
      line(symbol: "xmark.circle.fill", color: .secondary, text: "Cancelled")
    case .error(let t):
      line(symbol: "exclamationmark.triangle.fill", color: Glass.danger, text: t)
    }
  }

  private func line(symbol: String, color: Color, text: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol)
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(color)
        .symbolEffect(.bounce, value: reduceMotion ? "" : text)   // one bounce when the state changes, none with Reduce Motion
      Text(text)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .lineLimit(2)
        .frame(maxWidth: 340, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(minHeight: 38)
  }
}

/// The success tick: a green disc and a check that draws itself once (320 ms) when the result really arrived.
struct DrawnCheck: View {
  let reduceMotion: Bool
  @State private var progress: CGFloat = 0

  var body: some View {
    ZStack {
      Circle().fill(Glass.green)
      CheckPath()
        .trim(from: 0, to: progress)
        .stroke(Glass.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        .padding(6)
    }
    .frame(width: 22, height: 22)
    .onAppear {
      if reduceMotion { progress = 1 } else { withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)) { progress = 1 } }
    }
    .accessibilityLabel("Done")
  }
}

struct CheckPath: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX + r.width * 0.08, y: r.minY + r.height * 0.55))
    p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.minY + r.height * 0.85))
    p.addLine(to: CGPoint(x: r.minX + r.width * 0.94, y: r.minY + r.height * 0.18))
    return p
  }
}

/// The level bars. Heights come only from `bars` (the real level history); silence is a 2 pt line.
/// With `shimmer` a highlight sweeps across (the analysing animation), the bars themselves stay frozen.
struct WaveformView: View {
  let bars: [Float]
  let shimmer: Bool
  let tint: Color
  var reduceMotion = false

  static let size = CGSize(width: 116, height: 32)

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shimmer || reduceMotion)) { tl in
      let t = tl.date.timeIntervalSinceReferenceDate
      let sweep = reduceMotion ? 0.5 : CGFloat((t / 1.4).truncatingRemainder(dividingBy: 1)) * 1.5 - 0.25   // -0.25 ... 1.25 of the width
      Canvas { ctx, size in
        let n = bars.count
        guard n > 0 else { return }
        let gap: CGFloat = 2.5
        let bw = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
        for i in 0..<n {
          let minH: CGFloat = shimmer ? 3 : 2
          let h = max(minH, CGFloat(bars[i]) * size.height)
          let rect = CGRect(x: CGFloat(i) * (bw + gap), y: (size.height - h) / 2, width: bw, height: h)
          let path = Path(roundedRect: rect, cornerRadius: bw / 2)
          if shimmer {
            ctx.fill(path, with: .color(Color.primary.opacity(0.26)))
            let d = rect.midX / size.width - sweep
            let glow = exp(-d * d / (2 * 0.1 * 0.1))
            ctx.fill(path, with: .color(tint.opacity(0.95 * glow)))
          } else {
            ctx.fill(path, with: .color(tint))
          }
        }
      }
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .accessibilityHidden(true)
  }
}
