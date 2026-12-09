import AVFoundation
import JSICore
import SwiftUI

/// First run: welcome, languages (primary + secondary), your provider key, microphone.
struct OnboardingView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var settings: Settings
  @State private var step = 0
  @State private var primary = "yue"
  @State private var secondary: String? = "en"
  @State private var micState = AudioCapture.permission

  private let steps = 4
  private let spoken: [(code: String, title: String)] = [("yue", "Cantonese 廣東話"), ("zh", "Mandarin 普通話"), ("en", "English")]

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        ForEach(0..<steps, id: \.self) { i in
          Capsule().fill(i <= step ? Theme.blue : Theme.border).frame(height: 4)
        }
      }
      .padding(.horizontal, 24).padding(.top, 12)

      Group {
        switch step {
        case 0: welcome
        case 1: languages
        case 2: connect
        default: microphone
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .transition(.opacity)

      HStack(spacing: 12) {
        if step > 0 {
          Button("Back") { withAnimation(Theme.panel) { step -= 1 } }.buttonStyle(PillButtonStyle())
        }
        Spacer()
        Button(step == steps - 1 ? "Start" : "Continue") { next() }
          .buttonStyle(PillButtonStyle(filled: true))
      }
      .padding(.horizontal, 24).padding(.bottom, 24)
    }
    .onAppear {
      if let s = LanguagePreference.suggestion(fromLocales: Locale.preferredLanguages).filter({ ["yue", "zh", "en"].contains($0) }).first {
        primary = s
        secondary = s == "en" ? nil : "en"
      }
    }
  }

  private func next() {
    if step == 1 { LanguagePreference.save([primary] + (secondary.map { [$0] } ?? [])) }
    if step < steps - 1 { withAnimation(Theme.panel) { step += 1 } } else { settings.onboarded = true }
  }

  // MARK: pages

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 18) {
      LogoMark(size: 72).padding(.top, 36)
      Text("Say it.\nIt types.").font(Theme.font(36, .bold)).foregroundStyle(Theme.ink)
      Text("Voice typing for Cantonese, Mandarin and English, even mixed in one sentence.")
        .font(Theme.font(17)).foregroundStyle(Theme.ink2)
      VStack(alignment: .leading, spacing: 12) {
        point("key.fill", "Your own key", "Use OpenAI, Groq or any OpenAI-compatible service. Your voice goes straight to the provider.")
        point("keyboard", "Works in every app", "Add the JustSayIt keyboard, tap its mic, and the words land where you type.")
        point("iphone", "Offline if you want", "Download the on-device model once (about 240 MB) and nothing leaves the phone.")
      }
      .padding(.top, 6)
    }
    .padding(.horizontal, 24)
  }

  private func point(_ icon: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.blueText).frame(width: 28, height: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
        Text(text).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var languages: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("What do you speak?").font(Theme.font(30, .bold)).foregroundStyle(Theme.ink).padding(.top, 32)
      Text("The main language helps JustSayIt spell your words. Add a second one if you mix.")
        .font(Theme.font(16)).foregroundStyle(Theme.ink2)
      Text("MAIN LANGUAGE").font(Theme.font(12, .semibold)).foregroundStyle(Theme.ink3).padding(.top, 8)
      VStack(spacing: 8) {
        ForEach(spoken, id: \.code) { l in
          choice(l.title, selected: primary == l.code) {
            primary = l.code
            if secondary == l.code { secondary = nil }
          }
        }
      }
      Text("SECOND LANGUAGE (OPTIONAL)").font(Theme.font(12, .semibold)).foregroundStyle(Theme.ink3).padding(.top, 8)
      VStack(spacing: 8) {
        choice("None", selected: secondary == nil) { secondary = nil }
        ForEach(spoken.filter { $0.code != primary }, id: \.code) { l in
          choice(l.title, selected: secondary == l.code) { secondary = l.code }
        }
      }
    }
    .padding(.horizontal, 24)
  }

  private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Text(title).font(Theme.font(17, selected ? .semibold : .regular)).foregroundStyle(Theme.ink)
        Spacer()
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Theme.blue : Theme.ink3).font(.system(size: 20))
      }
      .padding(.horizontal, 16).frame(minHeight: 50)
      .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.blueWash : Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(selected ? Theme.blue.opacity(0.5) : Theme.border, lineWidth: 1))
    }
    .buttonStyle(.plain)
  }

  private var connect: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Connect your provider").font(Theme.font(30, .bold)).foregroundStyle(Theme.ink).padding(.top, 32)
        Text("Paste an API key. It is kept in the iPhone Keychain and sent only to that provider. You can do this later in Settings.")
          .font(Theme.font(16)).foregroundStyle(Theme.ink2)
        SpeechProviderForm().card()
      }
      .padding(.horizontal, 24)
    }
    .scrollDismissesKeyboard(.interactively)
  }

  private var microphone: some View {
    VStack(alignment: .leading, spacing: 16) {
      Image(systemName: micState == .granted ? "checkmark.circle.fill" : "mic.circle.fill")
        .font(.system(size: 64)).foregroundStyle(micState == .granted ? Theme.green : Theme.blue).padding(.top, 40)
      Text("Allow the microphone").font(Theme.font(30, .bold)).foregroundStyle(Theme.ink)
      Text("JustSayIt records only while you dictate. Audio is never saved on the phone.")
        .font(Theme.font(16)).foregroundStyle(Theme.ink2)
      if micState != .granted {
        Button {
          Task { _ = await AudioCapture.requestPermission(); micState = AudioCapture.permission }
        } label: { Text(micState == .denied ? "Microphone is off. Open Settings" : "Allow microphone") }
          .buttonStyle(PillButtonStyle(filled: true))
          .simultaneousGesture(TapGesture().onEnded {
            if micState == .denied, let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
          })
      } else {
        Text("Microphone is on.").font(Theme.font(16, .medium)).foregroundStyle(Theme.greenText)
      }
      Text("Next, add the JustSayIt keyboard in Settings > Keyboard on the main screen.")
        .font(Theme.font(14)).foregroundStyle(Theme.ink3).padding(.top, 8)
    }
    .padding(.horizontal, 24)
  }
}
