import AppKit
import SwiftUI

/// How the card is placed and what it says.
enum CardKind: Equatable {
  /// The text was pasted. Informational: fades by itself after a few seconds (hovering keeps it).
  case pasted
  /// It could not be pasted. Stays until closed: "Not pasted: copy it".
  case notPasted(reason: String)

  var isSticky: Bool { if case .notPasted = self { return true } else { return false } }
}

@MainActor
final class ResultCardModel: ObservableObject {
  @Published var text = ""
  @Published var lang: String?
  @Published var mode = "spoken"
  @Published var kind = CardKind.pasted
  @Published var copied = false
  @Published var bodyHeight: CGFloat = 60
  /// The text is longer than the collapsed height: a "Show more" toggle and a fade are shown.
  @Published var canExpand = false
  @Published var expanded = false
  /// New for every show: restarts the card's entrance animation.
  @Published var showID = UUID()
  var onCopy: () -> Void = {}
  var onClose: () -> Void = {}
  var onToggle: () -> Void = {}
}

/// A panel that never becomes key or main: the app being typed into keeps the keyboard focus the whole time, so
/// Enter / Send works at once after the text landed. Mouse clicks still reach its buttons (`FirstMouseHostingView`),
/// and clicks outside the panel go to the windows behind it.
final class CardPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// The result card: the dictated text, a Copy button, language and mode. Never takes focus.
///
///   pasted      compact (480 pt), about 3 lines + "Show more", fades out after ~4 s unless the mouse is over it.
///   notPasted   header "Not pasted: copy it", Copy emphasised, stays until closed with the × (or a new dictation).
/// Placement: centre of the screen with the mouse, or above the bottom edge (setting `resultCardPosition`).
@MainActor
final class ResultCard {
  static let width: CGFloat = 480
  static let autoHide: TimeInterval = 4
  static let fadeDuration: TimeInterval = 0.25
  static let maxBody: CGFloat = 300
  static let positionKey = "resultCardPosition"   // "centre" (default) or "bottom"
  /// The preview sets this instead of writing the user's settings.
  static var positionOverride: String?

  private let panel: CardPanel
  private let model = ResultCardModel()
  private var poll: Timer?
  private var idleSince = Date()
  private var copiedReset: Timer?
  private var anchor: NSPoint?
  /// Bumped on every show / hide so a fade-out that is still running never hides a newer card.
  private var epoch = 0

  var isVisible: Bool { panel.isVisible && panel.alphaValue > 0 }
  /// A "Not pasted" card is on screen (it stays until closed; Esc closes it).
  var isStickyVisible: Bool { isVisible && model.kind.isSticky }
  /// Called after the card appeared or went away, so the app can start / stop listening for Esc.
  var onVisibilityChange: () -> Void = {}
  var frame: NSRect { panel.frame }
  var snapshotView: NSView? { panel.contentView }

  init() {
    panel = CardPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.level = .floating
    panel.hasShadow = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate = false
    // Keep the dictated text out of screen shares and recordings (Zoom, Meet, Teams). Best effort only: on macOS 15+
    // ScreenCaptureKit-based capture can ignore `.none`, so this is a courtesy, not a guarantee. (The pill shows no text.)
    panel.sharingType = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    let (container, _) = Glass.container(ResultCardView(model: model), cornerRadius: 16)
    panel.contentView = container
    model.onCopy = { [weak self] in self?.copy() }
    model.onClose = { [weak self] in self?.hide() }
    model.onToggle = { [weak self] in
      guard let self else { return }
      self.model.expanded.toggle()
      self.idleSince = Date()
      self.layout(animate: true)
    }
  }

  func show(text: String, lang: String?, mode: String, kind: CardKind) {
    epoch += 1
    model.text = text
    model.lang = lang
    model.mode = mode
    model.kind = kind
    model.copied = false
    model.showID = UUID()
    model.expanded = false
    anchor = nil
    panel.alphaValue = 1
    layout(animate: false)
    panel.orderFrontRegardless()   // never makeKey, never activate: the app being typed into keeps the focus
    idleSince = Date()
    poll?.invalidate()
    poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    onVisibilityChange()
  }

  /// Collapsed: about 3 lines and a fade. Expanded: the whole text, scrolling past `maxBody`.
  private func layout(animate: Bool) {
    let font = NSFont.systemFont(ofSize: 18)
    let para = NSMutableParagraphStyle(); para.lineSpacing = 4
    let measured = ceil(NSAttributedString(string: model.text, attributes: [.font: font, .paragraphStyle: para])
      .boundingRect(with: NSSize(width: Self.width - 44, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 6
    let collapsedHeight: CGFloat = 3 * (ceil(font.boundingRectForFont.height) + 4) - 4 + 6   // 3 lines
    model.canExpand = measured > collapsedHeight + 4
    let body = model.canExpand && !model.expanded ? collapsedHeight : min(Self.maxBody, max(30, measured))
    model.bodyHeight = body
    let sticky = model.kind.isSticky
    // padding 16 + header (24, or 40 with the "Not pasted" line) + 10 + body + (10 + 20 toggle) + 10 + footer (32 / 38) + padding 16
    let header: CGFloat = sticky ? 44 : 24
    let footer: CGFloat = sticky ? 38 : 30
    let total = 16 + header + 10 + body + (model.canExpand ? 30 : 0) + 10 + footer + 16
    if anchor == nil { anchor = Self.anchorPoint(height: total) }
    let center = anchor!
    panel.setFrame(NSRect(x: center.x - Self.width / 2, y: center.y - total / 2, width: Self.width, height: total),
                   display: true, animate: animate)
    panel.invalidateShadow()
  }

  /// The card's centre: the middle of the screen with the mouse, or above its bottom edge (clear of the pill).
  private static func anchorPoint(height: CGFloat) -> NSPoint {
    let f = Glass.currentScreen().visibleFrame
    if (positionOverride ?? UserDefaults.standard.string(forKey: positionKey)) == "bottom" {
      return NSPoint(x: f.midX, y: f.minY + 60 + 74 + height / 2)   // 60 margin + the pill's height + a gap
    }
    return NSPoint(x: f.midX, y: f.midY)
  }

  /// Preview helper: the same as clicking "Show more".
  func toggleExpanded() { model.onToggle() }

  func hide() {
    poll?.invalidate(); poll = nil
    copiedReset?.invalidate()
    epoch += 1
    panel.orderOut(nil)
    panel.alphaValue = 1
    onVisibilityChange()
  }

  /// Fades the card out (0.25 s) and removes it, unless a newer card was shown meanwhile.
  private func fadeOut() {
    poll?.invalidate(); poll = nil
    let mine = epoch
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.01 : Self.fadeDuration
      panel.animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.epoch == mine else { return }
        self.panel.orderOut(nil)
        self.panel.alphaValue = 1
      }
    })
  }

  private func tick() {
    if NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) { idleSince = Date() }   // hovering keeps it open
    if !model.kind.isSticky, Date().timeIntervalSince(idleSince) >= Self.autoHide { fadeOut() }
  }

  private func copy() {
    Paster.copy(model.text)
    model.copied = true
    idleSince = Date()
    copiedReset?.invalidate()
    copiedReset = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.model.copied = false }
    }
  }
}

struct ResultCardView: View {
  @ObservedObject var model: ResultCardModel

  var body: some View {
    CardContent(model: model).id(model.showID)   // a new id = the entrance animation plays again
  }
}

struct CardContent: View {
  @ObservedObject var model: ResultCardModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var appeared = false

  private var sticky: Bool { model.kind.isSticky }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(flagEmoji(for: model.lang)).font(.system(size: 15))
          Text([languageName(model.lang), modeLabel(model.mode)].compactMap { $0 }.joined(separator: " · "))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
          Spacer()
          Button(action: model.onClose) {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 16))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(PressScaleStyle())
          .help("Close")
        }
        .frame(height: 24)
        if sticky {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
            Text("Not pasted: copy it")
          }
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Glass.dangerText)
          .frame(height: 16)
        }
      }

      ScrollView(showsIndicators: model.expanded) {
        Text(model.text)
          .font(.system(size: 18))
          .lineSpacing(4)
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollDisabled(model.canExpand && !model.expanded)
      .frame(height: model.bodyHeight)
      .mask(
        LinearGradient(stops: [.init(color: .black, location: 0),
                               .init(color: .black, location: model.canExpand && !model.expanded ? 0.7 : 1),
                               .init(color: model.canExpand && !model.expanded ? .clear : .black, location: 1)],
                       startPoint: .top, endPoint: .bottom))

      if model.canExpand {
        Button(action: model.onToggle) {
          HStack(spacing: 4) {
            Text(model.expanded ? "Show less" : "Show more")
            Image(systemName: "chevron.down")
              .font(.system(size: 10, weight: .bold))
              .rotationEffect(.degrees(model.expanded ? 180 : 0))
              .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), value: model.expanded)
          }
          .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(PressScaleStyle())
        .foregroundStyle(Glass.blueText)
        .frame(height: 20)
      }

      HStack(spacing: 10) {
        Button(action: model.onCopy) {
          HStack(spacing: 6) {
            Image(systemName: model.copied ? "checkmark" : "doc.on.doc")
              .contentTransition(.symbolEffect(.replace))
            Text(model.copied ? "Copied" : "Copy")
          }
          .frame(minWidth: sticky ? 96 : 64)
        }
        .buttonStyle(PrimaryButtonStyle(done: model.copied, emphasised: sticky))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.copied)
        Spacer()
        Text(footnote)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(height: sticky ? 38 : 30)
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 16)
    .frame(width: ResultCard.width)
    // Entrance: spring scale 0.96 -> 1 with a fade (just a fade with Reduce Motion).
    .scaleEffect(appeared || reduceMotion ? 1 : 0.96)
    .opacity(appeared ? 1 : 0)
    .onAppear {
      if reduceMotion { withAnimation(.easeOut(duration: 0.15)) { appeared = true } }
      else { withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) { appeared = true } }
    }
  }

  private var footnote: String {
    switch model.kind {
    case .pasted: return "Pasted"
    case .notPasted(let reason): return reason
    }
  }
}

/// The main button: Theo blue with white text ("Copied" turns green with ink text), compresses to 0.98 while pressed.
/// `emphasised` is the taller one used when the text could not be pasted; the normal one is a quiet blue-tinted button.
/// Drawn by hand so it looks the same whether or not the panel is the key window (it never is).
struct PrimaryButtonStyle: ButtonStyle {
  var done = false
  var emphasised = true
  func makeBody(configuration: Configuration) -> some View {
    let fill: Color = done ? Glass.green : (emphasised ? (configuration.isPressed ? Glass.blueHover : Glass.blue) : Glass.blue.opacity(configuration.isPressed ? 0.22 : 0.14))
    let text: Color = done ? Glass.ink : (emphasised ? .white : Glass.blueText)
    return configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(text)
      .padding(.horizontal, 14)
      .frame(height: emphasised ? 34 : 28)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}
