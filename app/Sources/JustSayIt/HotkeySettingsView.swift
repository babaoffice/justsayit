import SwiftUI

/// A keycap: the look used for shortcuts everywhere in the app.
struct HotkeyKeycap: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.system(size: 13, weight: .medium, design: .rounded))
      .foregroundStyle(.primary)
      .padding(.horizontal, 9)
      .frame(minWidth: 28, minHeight: 26)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.16), lineWidth: 1))
      .shadow(color: .black.opacity(0.10), radius: 0, x: 0, y: 1)
  }
}

/// The keycaps of a dictation key ("⌃" "⌥" "Space" for a custom one, "⌥" for a single key).
struct DictationKeycaps: View {
  let key: DictationKey
  var body: some View {
    HStack(spacing: 5) {
      switch key {
      case .modifier(let m): HotkeyKeycap(text: m.symbol)
      case .custom(let code, let mods):
        ForEach(Array(mods.symbols), id: \.self) { HotkeyKeycap(text: String($0)) }
        HotkeyKeycap(text: DictationKey.keyName(code))
      }
    }
  }
}

/// The dictation key settings: the six single keys, a custom shortcut recorder and Reset. Saves and applies live.
/// Embedded by the main window's Settings page (it draws no card of its own).
struct HotkeySettingsView: View {
  @ObservedObject var settings: HotkeySettings = .shared

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionHeader(symbol: "keyboard", title: "Dictation key",
                    detail: "Pick the key. How it starts and ends a recording is set under “Recording style” below. Esc cancels.")
        .padding(.bottom, 10)

      ForEach(ModifierKey.allCases, id: \.self) { m in
        row(selected: settings.key == .modifier(m), action: { settings.stopRecording(); settings.select(.modifier(m)) }) {
          Text(m.name).font(.system(size: 13))
          Spacer()
          HotkeyKeycap(text: m.symbol)
        }
        if m == .fn {
          Text("macOS may also use Globe for its own dictation or emoji picker. If both fire, set “Press 🌐 key to” to Do Nothing in System Settings > Keyboard.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 28)
            .padding(.bottom, 4)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      row(selected: settings.key.isCustom, action: { if !settings.recording { settings.startRecording() } }) {
        Text("Custom shortcut").font(.system(size: 13))
        Spacer()
        if settings.recording {
          Text(settings.liveMods.isEmpty ? "Press a shortcut…" : settings.liveMods.symbols + "…")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
          Button("Stop") { settings.stopRecording() }.controlSize(.small)
        } else {
          if settings.key.isCustom { DictationKeycaps(key: settings.key) }
          Button(settings.key.isCustom ? "Change…" : "Record…") { settings.startRecording() }.controlSize(.small)
        }
      }
      Text("Needs ⌘, ⌥ or ⌃ plus a key, for example ⌃⌥Space. The system gives the keys to JustSayIt only, so the app in front does not see them.")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.leading, 28)
        .fixedSize(horizontal: false, vertical: true)
      if case .custom(_, let mods) = settings.key, mods == [.option] {
        Text("⌥-only shortcuts can be blocked by newer macOS versions. If nothing happens, add ⌃ or ⌘.")
          .font(.system(size: 11))
          .foregroundStyle(.orange)
          .padding(.leading, 28)
      }
      if let e = settings.error {
        Label(e, systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 12))
          .foregroundStyle(Glass.danger)
          .padding(.leading, 28)
          .padding(.top, 2)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Button("Reset to Right Option") { settings.reset() }
          .buttonStyle(PressScaleStyle())
          .disabled(settings.key == .default && !settings.recording)
        Spacer()
        Text(settings.hintText)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }
      .padding(.top, 10)

      SectionHeader(symbol: "hand.tap", title: "Recording style",
                    detail: "What the key does. Tap mode lets you type or switch windows while it records.")
        .padding(.top, 18)
        .padding(.bottom, 10)
      ForEach(RecordingStyle.allCases, id: \.self) { style in
        row(selected: settings.recordingStyle == style, action: { settings.recordingStyle = style }) {
          VStack(alignment: .leading, spacing: 1) {
            Text(style.title + (style == .default ? " (default)" : "")).font(.system(size: 13))
            Text(style.detail).font(.system(size: 11)).foregroundStyle(.secondary)
          }
          Spacer()
        }
      }
      ToggleRow(symbol: "speaker.wave.2", title: "Start and stop sounds",
                detail: "A short sound when recording starts, the same sound backwards when it stops.",
                isOn: $settings.keySounds)
        .padding(.top, 18)
    }
    .onDisappear { settings.stopRecording() }
  }

  private func row<Content: View>(selected: Bool, action: @escaping () -> Void,
                                  @ViewBuilder content: () -> Content) -> some View {
    HStack(spacing: 10) {
      Image(systemName: selected ? "largecircle.fill.circle" : "circle")
        .font(.system(size: 15))
        .foregroundStyle(selected ? Glass.blueText : Color.secondary)
        .frame(width: 18)
      content()
    }
    .padding(.vertical, 5)
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}
