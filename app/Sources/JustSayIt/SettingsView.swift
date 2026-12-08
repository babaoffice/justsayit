import AppKit
import JSICore
import ServiceManagement
import SwiftUI

/// "Launch at login" through SMAppService.
@MainActor
final class LoginItemModel: ObservableObject {
  @Published var enabled = false
  @Published var note: String?

  init() { refresh() }

  func refresh() {
    let s = SMAppService.mainApp.status
    enabled = s == .enabled || s == .requiresApproval
    note = s == .requiresApproval ? "Approve JustSayIt in System Settings > General > Login Items." : nil
  }

  func set(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      refresh()
    } catch {
      refresh()
      note = "Couldn't change this: \(error.localizedDescription)"
    }
  }
}

struct SettingsView: View {
  @EnvironmentObject var model: MainModel
  @EnvironmentObject var stats: StatsStore
  @EnvironmentObject var keys: HotkeySettings
  @AppStorage("showResultCard") private var showCard = true
  @AppStorage("resultCardPosition") private var cardPosition = "centre"
  @StateObject private var login = LoginItemModel()
  @State private var confirmingReset = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        PageHeader(title: "Settings")

        SettingsCard { HotkeySettingsView(settings: keys) }

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
              Text("After pasting, show the result").textRole(.body, weight: .semibold)
              Text("A small card with the text and Copy, gone after a few seconds. If a paste can't land, the card always stays until you close it.")
                .textRole(.support, color: Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Picker("", selection: $showCard) {
              Text("Briefly").tag(true)
              Text("Never").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 150)
          }
          ThemeDivider()
          HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Result card position").textRole(.body, weight: .semibold)
              Text("The centre of the screen, or just above the bottom edge.")
                .textRole(.support, color: Theme.ink2)
            }
            Spacer(minLength: 8)
            Picker("", selection: $cardPosition) {
              Text("Centre").tag("centre")
              Text("Bottom").tag("bottom")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 150)
          }
          ThemeDivider()
          ToggleRow(title: "Launch at login",
                    detail: login.note ?? "Start JustSayIt in the menu bar when you log in.",
                    isOn: Binding(get: { login.enabled }, set: { login.set($0) }),
                    warn: login.note != nil)
        }

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Keep history").textRole(.body, weight: .semibold)
              Text("Results are saved on this Mac only, never synced or uploaded. Audio is never saved.")
                .textRole(.support, color: Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            RetentionPicker()
          }
        }

        SettingsCard {
          HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Your data").textRole(.body, weight: .semibold)
              Text("History, statistics and the dictionary live in one private folder.")
                .textRole(.support, color: Theme.ink2)
            }
            Spacer(minLength: 8)
            Button { NSWorkspace.shared.open(JSIPaths.supportDirectory) } label: {
              Label("Open data folder", systemImage: "folder")
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .disabled(!model.live)
          }
          ThemeDivider()
          HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Reset statistics").textRole(.body, weight: .semibold)
              Text("Sets the totals, streaks and activity map back to zero. History is not touched.")
                .textRole(.support, color: Theme.ink2)
            }
            Spacer(minLength: 8)
            if confirmingReset {
              HStack(spacing: 8) {
                Button("Cancel") { confirmingReset = false }.buttonStyle(PillButtonStyle(kind: .neutral))
                Button("Reset") { stats.reset(); confirmingReset = false }.buttonStyle(PillButtonStyle(kind: .danger, filled: true))
              }
            } else {
              Button("Reset…") { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingReset = true } }
                .buttonStyle(PillButtonStyle(kind: .danger))
            }
          }
        }
      }
      .padding(.horizontal, 28)
      .padding(.top, 44)
      .padding(.bottom, 28)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .onAppear { login.refresh() }
  }
}

struct SettingsCard<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 14) { content }
      .frame(maxWidth: .infinity, alignment: .leading)
      .card(padding: 18)
  }
}

struct ToggleRow: View {
  let title: String
  let detail: String
  @Binding var isOn: Bool
  var warn = false

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).textRole(.body, weight: .semibold)
        Text(detail).textRole(.support, color: warn ? Theme.danger : Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Toggle("", isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .tint(Theme.blue)
    }
  }
}
