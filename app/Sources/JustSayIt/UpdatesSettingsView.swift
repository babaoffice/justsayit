import SwiftUI

/// Settings > Updates: the version, the daily-check switch and "Check now". One card, same look as the others.
/// The preview (`model.live` is false) keeps its own switch and never starts Sparkle or touches the real defaults.
struct UpdatesSettingsView: View {
  @EnvironmentObject var model: MainModel
  @ObservedObject private var updater = AppUpdater.shared
  @State private var previewAutomatic = true

  private var configured: Bool { !model.live || AppUpdater.isConfigured }

  private var lastCheckText: String {
    guard model.live else { return "Never checked" }
    guard let d = updater.lastCheck else { return "Not checked yet" }
    return "Last checked " + d.formatted(date: .abbreviated, time: .shortened)
  }

  var body: some View {
    SettingsCard {
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Version \(AppUpdater.versionText)").textRole(.body, weight: .semibold)
          Text(configured ? lastCheckText : "This build has no update feed, so it cannot update itself.")
            .textRole(.support, color: configured ? Theme.ink2 : Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Button { updater.checkNow() } label: {
          Label("Check now", systemImage: "arrow.triangle.2.circlepath")
        }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .disabled(!model.live || !configured || !updater.canCheck)
      }
      ThemeDivider()
      ToggleRow(title: "Automatically check for updates",
                detail: "Once a day. An update is only installed after you click Install.",
                isOn: Binding(get: { model.live ? updater.automaticChecks : previewAutomatic },
                              set: { if model.live { updater.automaticChecks = $0 } else { previewAutomatic = $0 } }))
        .disabled(!configured)
    }
  }
}
