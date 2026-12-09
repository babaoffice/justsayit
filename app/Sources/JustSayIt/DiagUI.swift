import AppKit
import JSICore
import SwiftUI

// Crash and error reports in the UI: the Settings "Help & reports" card and the "Report a problem" sheet (also reached from the
// Help menu and the menu bar). The logic is `DiagnosticsCenter`; nothing here talks to the network by itself.
// `model.live` false (the preview): "Show log" does nothing and Send is only pretended, nothing leaves the process.

// MARK: - Settings card

struct HelpReportsCard: View {
  @EnvironmentObject var diag: DiagnosticsCenter
  @EnvironmentObject var model: MainModel

  var body: some View {
    SettingsCard {
      ToggleRow(symbol: "ladybug", title: "Send crash and error reports automatically",
                detail: detail,
                isOn: Binding(get: { diag.autoEnabled }, set: { diag.setAuto($0) }))
      ThemeDivider()
      HStack(alignment: .center, spacing: 16) {
        SectionHeader(symbol: "exclamationmark.bubble", title: "Report a problem",
                      detail: "Tell us what went wrong. You see exactly what will be sent before you send it.")
        Spacer(minLength: 8)
        Button("Report a problem…") { diag.openReport() }
          .buttonStyle(PillButtonStyle(kind: .primary))
      }
      ThemeDivider()
      HStack(alignment: .center, spacing: 16) {
        SectionHeader(symbol: "doc.text.magnifyingglass", title: "Diagnostic log",
                      detail: "Kept on this Mac, up to 1 MB. It holds events and error codes, never your text.")
        Spacer(minLength: 8)
        Button("Show log") { showLog() }
          .buttonStyle(PillButtonStyle(kind: .neutral))
          .disabled(!model.live)
      }
    }
    .sheet(isPresented: $diag.reportOpen) {
      ReportProblemSheet(diag: diag) { diag.reportOpen = false }
    }
  }

  /// One line on what is sent, plus why it may already be on.
  private var detail: String {
    var t = "Sends the app version, macOS, Mac model, plan and log lines. Never your text, audio or keys."
    if diag.isMember && !diag.hasChoice { t += " On because you're in the Improvement Program." }
    return t
  }

  /// Opens Finder on the log file (the folder, with the file selected).
  private func showLog() {
    guard let url = diag.log.fileURL else { return }
    if FileManager.default.fileExists(atPath: url.path) {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
    }
  }
}

// MARK: - the sheet

struct ReportProblemSheet: View {
  @ObservedObject var diag: DiagnosticsCenter
  let dismiss: () -> Void
  @State private var text: String
  @State private var email: String
  @State private var expanded: Bool
  @State private var lines: [String] = []
  @State private var participant: String?
  @State private var sending = false
  @State private var status: DiagSendResult?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(diag: DiagnosticsCenter, initialText: String = "", initialEmail: String = "", startExpanded: Bool = false,
       status: DiagSendResult? = nil, dismiss: @escaping () -> Void) {
    self.diag = diag
    self.dismiss = dismiss
    _text = State(initialValue: initialText)
    _email = State(initialValue: initialEmail)
    _expanded = State(initialValue: startExpanded)
    _status = State(initialValue: status)
  }

  private var emailProblem: Bool { !email.trimmingCharacters(in: .whitespaces).isEmpty && DiagBuild.validEmail(email) == nil }
  private var sent: Bool { status == .sent }
  private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !emailProblem && !sending && !sent }
  private var report: DiagReport { diag.makeUserReport(text: text, email: email, log: lines) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .center, spacing: 12) {
        SettingsIcon(symbol: "exclamationmark.bubble", size: 36)
        VStack(alignment: .leading, spacing: 1) {
          Text("Report a problem").textRole(.section)
          Text("Goes to the JustSayIt team. You see everything before it is sent.").textRole(.support, color: Theme.ink2)
        }
        Spacer(minLength: 0)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("What happened?").textRole(.support, color: Theme.ink2, weight: .semibold)
        ZStack(alignment: .topLeading) {
          TextEditor(text: $text)
            .font(Theme.font(14))
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(height: 104)
            .disabled(sent)
          if text.isEmpty {
            Text("For example: dictation stopped after my Mac woke up.")
              .textRole(.body, color: Theme.ink3)
              .padding(.horizontal, 11)
              .padding(.vertical, 6)
              .allowsHitTesting(false)
          }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .accessibilityLabel("What happened?")
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Email (optional)").textRole(.support, color: Theme.ink2, weight: .semibold)
        ThemeField(placeholder: "Only if you'd like a reply", text: $email)
          .accessibilityLabel("Email, optional")
          .disabled(sent)
        if emailProblem {
          Label("That doesn't look like an email address.", systemImage: "exclamationmark.triangle.fill")
            .textRole(.support, color: Theme.danger, weight: .medium)
        }
      }

      preview

      if let status {
        switch status {
        case .sent:
          Label("Sent, thank you.", systemImage: "checkmark.circle.fill")
            .textRole(.body, color: Theme.greenText, weight: .semibold)
        case .failed(let why):
          Label(why, systemImage: "exclamationmark.triangle.fill")
            .textRole(.support, color: Theme.danger, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        if sent {
          Button("Done", action: dismiss)
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
            .keyboardShortcut(.defaultAction)
        } else {
          Button("Cancel", action: dismiss)
            .buttonStyle(PillButtonStyle(kind: .neutral))
            .keyboardShortcut(.cancelAction)
          Button(action: send) {
            HStack(spacing: 6) {
              if sending { ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12) }
              Text("Send")
            }
            .padding(.horizontal, 12)
          }
          .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          .disabled(!canSend)
          .keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(24)
    .frame(width: 500)
    .background(Theme.page)
    .task {
      if lines.isEmpty { lines = diag.logTail() }
      participant = await diag.participantId()
    }
  }

  /// "What will be sent": the exact JSON, closed until asked for.
  private var preview: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(reduceMotion ? nil : Theme.feedback) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .bold))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .foregroundStyle(Theme.ink3)
            .frame(width: 12)
          Text("What will be sent").textRole(.support, color: Theme.ink2, weight: .semibold)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(PressScaleStyle())
      .accessibilityHint("Shows the exact report")
      if expanded {
        Text("No dictated text, no audio, no keys, no file paths with your name and no app names. The log is the last \(lines.count) lines of this app's own diagnostic log.")
          .textRole(.support, color: Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
        ScrollView {
          Text(DiagWire.preview(report))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: 190)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
        if let participant {
          Label("Sent with it: your Improvement Program id, \(participant).", systemImage: "heart.fill")
            .textRole(.support, color: Theme.ink2)
        }
      }
    }
  }

  private func send() {
    status = nil
    sending = true
    let r = report
    Task {
      let result = await diag.send(r)
      sending = false
      withAnimation(reduceMotion ? nil : Theme.feedback) { status = result }
    }
  }
}
