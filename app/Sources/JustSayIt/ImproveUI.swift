import JSICore
import SwiftUI

// The Improvement Program in the UI: the Settings card, the join sheet (with the consent text), the "Shared" mark and menu on a
// History row, and the sidebar line. The logic is `ImprovementProgram`; nothing here talks to the network by itself.
// `model.live` false (the preview): the real server is never reached (the preview program points at an address that cannot resolve).

// MARK: - Settings card

struct ImproveSettingsCard: View {
  @EnvironmentObject var improve: ImprovementProgram
  @EnvironmentObject var history: HistoryStore
  @EnvironmentObject var model: MainModel
  @State private var confirmingLeave = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    SettingsCard {
      if improve.joined { joined } else { off }
    }
    .sheet(item: $improve.joinRequest) { request in
      ImproveJoinSheet(program: improve, initialCode: request.code) { improve.joinRequest = nil }
    }
    .onAppear {
      improve.refreshStatus()
      if !model.live, CommandLine.arguments.contains("--preview-improve-leave") { confirmingLeave = true }   // preview only
      if !model.live, CommandLine.arguments.contains("--preview-improve-message") {   // preview only
        improve.message = "Left. Your data was deleted."
        improve.messageIsError = false
      }
    }
  }

  // Off: a title, one line, one button.
  @ViewBuilder private var off: some View {
    HStack(alignment: .center, spacing: 16) {
      SectionHeader(symbol: "heart", title: "Improvement Program",
                    detail: "Help improve JustSayIt by sharing your recordings with our team. Invite only.")
      Spacer(minLength: 8)
      Button("Join with invite code") { improve.openJoin(code: nil) }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .disabled(!improve.loaded)
    }
    messageLine
  }

  @ViewBuilder private var joined: some View {
    HStack(alignment: .center, spacing: 16) {
      SectionHeader(symbol: "heart.fill", title: "Improvement Program", detail: statusLine,
                    tint: improve.authProblem ? .danger : .blue, detailColor: improve.authProblem ? Theme.danger : Theme.ink2)
      Spacer(minLength: 8)
      HStack(spacing: 8) {
        Text("Pause").textRole(.support, color: Theme.ink2, weight: .medium)
        Toggle("", isOn: Binding(get: { improve.paused }, set: { improve.setPaused($0) }))
          .labelsHidden()
          .toggleStyle(.switch)
          .tint(Theme.blue)
          .accessibilityLabel("Pause sharing")
      }
    }
    if !history.keepRecordings || history.retention == .memoryOnly {
      Label("Keep recordings is off, so only text is shared.", systemImage: "info.circle")
        .textRole(.support, color: Theme.ink2)
    }
    messageLine
    ThemeDivider()
    HStack(alignment: .center, spacing: 16) {
      if confirmingLeave {
        Text("This deletes everything you shared. Leave?").textRole(.support, color: Theme.ink2, weight: .medium)
        Spacer(minLength: 8)
        if improve.busy {
          ProgressView().controlSize(.small)
        } else {
          Button("Cancel") { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingLeave = false } }
            .buttonStyle(PillButtonStyle(kind: .neutral))
          Button("Leave and delete") { leave() }
            .buttonStyle(PillButtonStyle(kind: .danger, filled: true))
        }
      } else {
        SectionHeader(symbol: "rectangle.portrait.and.arrow.right", title: "Leave", detail: "Stops sharing and deletes what you sent.", tint: .danger)
        Spacer(minLength: 8)
        Button("Leave and delete my data") {
          improve.message = nil
          withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingLeave = true }
        }
        .buttonStyle(PillButtonStyle(kind: .danger))
      }
    }
  }

  private var statusLine: String {
    if improve.authProblem { return "This Mac was signed out. Leave and join again." }
    var t = improve.paused ? "Paused" : "Sharing"
    t += " · \(improve.sentCount) sent"
    if improve.pendingCount > 0 { t += " · \(improve.pendingCount) waiting" }
    return t
  }

  @ViewBuilder private var messageLine: some View {
    if let m = improve.message {
      Label(m, systemImage: improve.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .textRole(.support, color: improve.messageIsError ? Theme.danger : Theme.greenText, weight: .medium)
        .fixedSize(horizontal: false, vertical: true)
        .transition(.opacity)
    }
  }

  private func leave() {
    Task {
      await improve.leave()   // on failure the card says why and stays joined
      withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingLeave = false }
    }
  }
}

// MARK: - join sheet

struct ImproveJoinSheet: View {
  @ObservedObject var program: ImprovementProgram
  let dismiss: () -> Void
  @State private var code: String
  @State private var agreed = false
  @State private var error: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(program: ImprovementProgram, initialCode: String, dismiss: @escaping () -> Void) {
    self.program = program
    self.dismiss = dismiss
    _code = State(initialValue: initialCode)
  }

  private var canJoin: Bool { agreed && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !program.busy }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .center, spacing: 12) {
        SettingsIcon(symbol: "heart.fill", size: 36)
        VStack(alignment: .leading, spacing: 1) {
          Text("Improvement Program").textRole(.section)
          Text("Invite only. You can stop any time.").textRole(.support, color: Theme.ink2)
        }
        Spacer(minLength: 0)
      }

      VStack(alignment: .leading, spacing: 12) {
        ConsentPoint(symbol: "waveform", lead: "What we get",
                     text: "Your recordings and the text, language, mode and app version.")
        ConsentPoint(symbol: "eye.slash", lead: "What we don't",
                     text: "Which app you typed into, your contacts or your keys.")
        ConsentPoint(symbol: "lock.fill", lead: "Who sees it",
                     text: "Only the JustSayIt team, to improve accuracy. Never sold, shared or used for ads.")
        ConsentPoint(symbol: "ladybug", lead: "Crash reports",
                     text: "Technical error logs are sent automatically, never your text or audio. Turn it off in Settings.")
        ConsentPoint(symbol: "calendar", lead: "How long", text: "Up to 180 days.")
        ConsentPoint(symbol: "arrow.uturn.backward", lead: "Leave any time",
                     text: "Your data is deleted.")
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))

      VStack(alignment: .leading, spacing: 10) {
        ThemeField(placeholder: "Invite code", text: $code, onSubmit: { if canJoin { join() } })
          .accessibilityLabel("Invite code")
        Toggle(isOn: $agreed) {
          Text("I agree to share my recordings and text with the team.")
            .textRole(.body)
            .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        if let error {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .textRole(.support, color: Theme.danger, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)
        }
      }

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Cancel", action: dismiss)
          .buttonStyle(PillButtonStyle(kind: .neutral))
          .keyboardShortcut(.cancelAction)
        Button(action: join) {
          HStack(spacing: 6) {
            if program.busy { ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12) }
            Text("Join")
          }
          .padding(.horizontal, 12)
        }
        .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        .disabled(!canJoin)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(width: 460)
    .background(Theme.page)
  }

  private func join() {
    error = nil
    Task {
      let failure = await program.join(code: code)
      if let failure {
        withAnimation(reduceMotion ? nil : Theme.feedback) { error = failure }
      } else {
        dismiss()
      }
    }
  }
}

private struct ConsentPoint: View {
  let symbol: String
  let lead: String
  let text: String

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.blueText)
        .frame(width: 20, height: 20)
        .background(Circle().fill(Theme.blueWash))
      (Text(lead + ". ").fontWeight(.semibold) + Text(text))
        .textRole(.body, color: Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// MARK: - History row

/// The tiny heart under a row's time when the row is in the Improvement Program: solid = on the server ("Shared with the
/// JustSayIt team"), outline = still waiting to be sent. On the History page it is also the row's menu, with "Remove from
/// Improvement Program". Nothing at all for a row that is not in it.
struct ShareMarker: View {
  let item: HistoryItem
  var menu: Bool
  @EnvironmentObject var improve: ImprovementProgram

  var body: some View {
    let shared = improve.isShared(item.id)
    if shared || improve.isPending(item.id) {
      let icon = Image(systemName: shared ? "heart.fill" : "heart")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(Theme.blueText)
        .frame(width: 22, height: 18)
        .background(Capsule(style: .continuous).fill(Theme.blueWash))
      let tip = shared ? "Shared with the JustSayIt team" : "Waiting to be shared with the JustSayIt team"
      if menu {
        Menu {
          Button("Remove from Improvement Program", systemImage: "heart.slash") { improve.removeFromProgram(item.id) }
        } label: { icon }
          .menuStyle(.button)
          .menuIndicator(.hidden)
          .buttonStyle(.plain)
          .fixedSize()
          .help(tip)
          .accessibilityLabel(tip)
      } else {
        icon.help(tip).accessibilityLabel(tip)
      }
    }
  }
}

// MARK: - sidebar

/// "Improvement Program", under the plan chip, only while joined. A click opens Settings at the card.
struct ImproveSidebarLine: View {
  @ObservedObject var improve: ImprovementProgram
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    if improve.joined {
      Button(action: action) {
        HStack(spacing: 7) {
          Image(systemName: improve.paused ? "heart" : "heart.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.blueText)
            .frame(width: 14)
          Text("Improvement Program").textRole(.support, color: Theme.ink2, weight: .medium).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .contentShape(Rectangle())
      }
      .buttonStyle(PressScaleStyle())
      .onHover { hovering = $0 }
      .help(improve.paused ? "Improvement Program (paused)" : "Improvement Program")
      .accessibilityLabel("Improvement Program" + (improve.paused ? ", paused" : ""))
      .accessibilityHint("Opens it in Settings")
    }
  }
}
