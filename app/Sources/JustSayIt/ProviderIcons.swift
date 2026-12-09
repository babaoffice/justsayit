import AppKit
import SwiftUI

/// Provider logos for the Models page. Five come from simple-icons (CC0) and four (OpenAI, Groq, Zhipu / Z.ai, Doubao)
/// from the companies' own sites (see `Resources/ProviderIcons/LICENSE.txt`); the files are copied into the app's
/// `Contents/Resources/ProviderIcons` by `tools/build-app.sh`. Only a provider without a logo gets a monogram tile.
/// NSImage reads the SVG itself (macOS 14); it is used as a template image, so it takes any colour we give it.
enum ProviderArt {
  static func svgName(_ p: ModelProvider) -> String? {
    switch p {
    case .openai: return "openai"
    case .groq: return "groq"
    case .glm: return "zai"
    case .doubao: return "doubao"
    case .gemini: return "googlegemini"
    case .deepseek: return "deepseek"
    case .openrouter: return "openrouter"
    case .qwen: return "qwen"
    case .ollama: return "ollama"
    default: return nil
    }
  }

  private static var cache: [String: NSImage] = [:]

  static func logo(_ p: ModelProvider) -> NSImage? {
    guard let name = svgName(p) else { return nil }
    if let hit = cache[name] { return hit }
    guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = true
    cache[name] = image
    return image
  }

  /// The letter on a monogram tile.
  static func monogram(_ p: ModelProvider) -> String {
    switch p {
    case .openai: return "O"
    case .groq: return "G"
    case .glm: return "Z"
    case .doubao: return "D"
    default: return String(p.label.prefix(1))
    }
  }
}

/// A provider's mark: its logo as a one-colour template, else a letter in a soft circle, else (for the open
/// "OpenAI compatible" slot) a symbol.
struct ProviderLogo: View {
  let provider: ModelProvider
  var size: CGFloat = 26
  var color: Color = Theme.ink

  var body: some View {
    Group {
      if let image = ProviderArt.logo(provider) {
        Image(nsImage: image)
          .renderingMode(.template)
          .resizable()
          .interpolation(.high)
          .scaledToFit()
          .foregroundStyle(color)
          .padding(size * 0.04)
      } else if provider == .compatible {
        Image(systemName: "curlybraces")
          .font(.system(size: size * 0.62, weight: .semibold))
          .foregroundStyle(color)
      } else {
        Text(ProviderArt.monogram(provider))
          .font(.system(size: size * 0.54, weight: .bold, design: .rounded))
          .foregroundStyle(color)
          .frame(width: size, height: size)
          .background(Circle().fill(color.opacity(0.10)))
          .overlay(Circle().stroke(color.opacity(0.35), lineWidth: 1.2))
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// A tile in a provider grid: rounded white tile, the logo, the label under it. The chosen one has the blue border.
struct ProviderTile<Logo: View>: View {
  let label: String
  var caption: String?
  let selected: Bool
  let action: () -> Void
  @ViewBuilder var logo: Logo
  @State private var hovering = false
  @State private var tick = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      VStack(spacing: 7) {
        logo
          .scaleEffect(hovering && !reduceMotion ? 1.08 : 1)
          .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
          .frame(height: 28)
        VStack(spacing: 1) {
          Text(label)
            .textRole(.support, color: selected ? Theme.blueText : Theme.ink, weight: .medium)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
          if let caption {
            Text(caption).font(Theme.font(10.5, .regular)).foregroundStyle(Theme.ink3).lineLimit(1)
          }
        }
      }
      .frame(maxWidth: .infinity, minHeight: 74)
      .padding(.vertical, 8)
      .padding(.horizontal, 6)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(selected ? Theme.blueWash : (hovering ? Theme.cardHover : Theme.card)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(selected ? Theme.blue : Theme.border, lineWidth: selected ? 1.5 : 1))
      .overlay(alignment: .topTrailing) {
        if selected {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(Theme.blue, Theme.card)
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : tick)
            .padding(5)
            .transition(.scale.combined(with: .opacity))
        }
      }
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovering = $0 }
    .onChange(of: selected) { _, now in if now { tick += 1 } }
    .animation(reduceMotion ? nil : Theme.selection, value: selected)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
