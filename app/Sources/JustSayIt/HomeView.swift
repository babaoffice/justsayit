import SwiftUI
import JSIEngine

/// Number and unit formatting for the stat cards.
enum StatFormat {
  /// (value, decimals, unit) for a length of time: seconds, minutes or hours, whichever reads best.
  static func duration(_ seconds: Double) -> (value: Double, decimals: Int, unit: String) {
    if seconds < 60 { return (seconds.rounded(), 0, "sec") }
    if seconds < 3600 {
      let m = seconds / 60
      return m < 10 ? ((m * 10).rounded() / 10, 1, "min") : (m.rounded(), 0, "min")
    }
    let h = seconds / 3600
    return ((h * 10).rounded() / 10, 1, "hr")
  }
}

struct HomeView: View {
  @EnvironmentObject var model: MainModel
  @EnvironmentObject var stats: StatsStore
  @EnvironmentObject var history: HistoryStore

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        PageHeader(title: "Say it. Skip the typing.",
                   subtitle: "Press your dictation key, talk, and the text appears. Everything stays on this Mac.")
        UpgradeNudge(center: model.plan, entitlements: model.config.entitlements)
        StatCards(summary: stats.summary)
        HStack(alignment: .top, spacing: 16) {
          ActivityCard(summary: stats.summary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          VStack(spacing: 16) {
            ShortcutsCard()
            ModesCard()
          }
          .frame(width: 252)
        }
        LatestSection()
      }
      .padding(.horizontal, 28)
      .padding(.top, 38)
      .padding(.bottom, 24)
      .frame(maxWidth: 1040)
      .frame(maxWidth: .infinity)
    }
  }
}

// MARK: - stat cards

struct StatCards: View {
  let summary: StatsSummary

  var body: some View {
    let saved = StatFormat.duration(summary.timeSavedSeconds)
    let spoken = StatFormat.duration(summary.totalSpeechSeconds)
    HStack(alignment: .top, spacing: 12) {
      StatCard(icon: "text.word.spacing", label: "Words dictated", value: Double(summary.totalWords), decimals: 0, unit: "words")
      StatCard(icon: "bolt.fill", label: "Time saved", value: saved.value, decimals: saved.decimals, unit: saved.unit,
               help: "Time saved = words ÷ 40 wpm (average typing speed) − the time you spent speaking.")
      StatCard(icon: "speedometer", label: "Average speed", value: summary.averageWPM.rounded(), decimals: 0, unit: "wpm")
      StatCard(icon: "waveform", label: "Dictation time", value: spoken.value, decimals: spoken.decimals, unit: spoken.unit)
    }
    .fixedSize(horizontal: false, vertical: true)   // all four as tall as the tallest, top-aligned
  }
}

struct StatCard: View {
  let icon: String
  let label: String
  let value: Double
  let decimals: Int
  let unit: String
  var help: String?
  @State private var tick = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: icon)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Theme.blueText)
          .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : tick)
        Text(label).textRole(.support, color: Theme.ink2, weight: .medium)
        if help != nil {
          Image(systemName: "questionmark.circle").font(.system(size: 11)).foregroundStyle(Theme.ink3)
        }
      }
      .frame(height: 18, alignment: .leading)   // same label row on every card, with or without the help icon
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        CountUpText(value: value, decimals: decimals)
          .font(Theme.font(28, .bold))
          .foregroundStyle(Theme.ink)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
        Text(unit).textRole(.body, color: Theme.ink3, weight: .medium)
      }
      .frame(height: 36, alignment: .leading)   // fixed, so a counting-up number never changes the card's height
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .card(padding: 14, lift: true)
    .onHover { if $0 { tick += 1 } }
    .help(help ?? "")
  }
}

// MARK: - activity

struct ActivityCard: View {
  let summary: StatsSummary

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline) {
        Text("Activity").textRole(.section)
        Spacer()
        Text("Last 26 weeks").textRole(.support, color: Theme.ink3)
      }
      HStack(spacing: 0) {
        MiniStat(value: summary.activeDays, unit: summary.activeDays == 1 ? "day" : "days", label: "Active days")
        MiniStat(value: summary.currentStreak, unit: summary.currentStreak == 1 ? "day" : "days", label: "Current streak", flame: summary.currentStreak > 0)
        MiniStat(value: summary.longestStreak, unit: summary.longestStreak == 1 ? "day" : "days", label: "Longest streak")
      }
      ActivityHeatmap()
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .card(padding: 18)
  }
}

struct MiniStat: View {
  let value: Int
  let unit: String
  let label: String
  var flame = false

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).textRole(.support, color: Theme.ink2)
      HStack(alignment: .firstTextBaseline, spacing: 3) {
        CountUpText(value: Double(value))
          .font(Theme.font(22, .bold))
          .foregroundStyle(Theme.ink)
        Text(unit).textRole(.support, color: Theme.ink3, weight: .medium)
        if flame {
          Image(systemName: "flame.fill").font(.system(size: 12)).foregroundStyle(Theme.blueText)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - shortcuts and modes

struct ShortcutsCard: View {
  @EnvironmentObject var keys: HotkeySettings
  @EnvironmentObject var model: MainModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Shortcuts").textRole(.section)
        Spacer()
        Button { model.page = .settings } label: {
          Image(systemName: "slider.horizontal.3").font(.system(size: 12)).foregroundStyle(Theme.ink3)
        }
        .buttonStyle(PressScaleStyle())
        .help("Change the dictation key in Settings")
      }
      HStack(alignment: .center, spacing: 10) {
        ThemeKeycaps(key: keys.key)
        Text(keys.hintText)
          .textRole(.support, color: Theme.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      ThemeDivider()
      HStack(spacing: 10) {
        ThemeKeycap(text: "esc")
        Text("Cancel without pasting").textRole(.support, color: Theme.ink2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .card(padding: 16, lift: true)
  }
}

struct ModesCard: View {
  @EnvironmentObject var modeModel: ModeModel

  private let modes: [(Mode, String, String)] = [
    (.spoken, "Spoken", "Natural, keeps the way you talk."),
    (.written, "Written", "書面語: tidy, complete sentences."),
    (.raw, "Raw", "Exactly what was heard, no cleanup."),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Mode").textRole(.section)
      HStack(spacing: 4) {
        ForEach(modes, id: \.0) { m in ModeChoice(mode: m.0, title: m.1) }
      }
      .padding(3)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
      Text(modes.first { $0.0 == modeModel.mode }?.2 ?? "")
        .textRole(.support, color: Theme.ink2)
        .id(modeModel.mode)
        .transition(.opacity)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .card(padding: 16)
    .animation(Theme.feedback, value: modeModel.mode)
  }
}

struct ModeChoice: View {
  let mode: Mode
  let title: String
  @EnvironmentObject var modeModel: ModeModel
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selected: Bool { modeModel.mode == mode }

  var body: some View {
    Button { modeModel.mode = mode } label: {
      Text(title)
        .textRole(.support, color: selected ? .white : Theme.ink2, weight: .semibold)
        .frame(maxWidth: .infinity, minHeight: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(selected ? Theme.blue : (hovering ? Theme.hover : .clear)))
        .contentShape(Rectangle())
    }
    .buttonStyle(PressScaleStyle())
    .animation(reduceMotion ? nil : Theme.selection, value: selected)
    .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
    .onHover { hovering = $0 }
  }
}

// MARK: - latest

struct LatestSection: View {
  @EnvironmentObject var history: HistoryStore
  @EnvironmentObject var model: MainModel

  var body: some View {
    let latest = history.latest(5)
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text("Latest").textRole(.section)
        Spacer()
        Button { model.page = .history } label: {
          HStack(spacing: 4) {
            Text("See all in History")
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
          }
          .textRole(.support, color: Theme.blueText, weight: .medium)
        }
        .buttonStyle(PressScaleStyle())
      }
      if latest.isEmpty {
        VStack(spacing: 6) {
          Image(systemName: "text.bubble").font(.system(size: 26)).foregroundStyle(Theme.ink3)
          Text("Nothing yet").textRole(.body, weight: .semibold)
          Text("Press your dictation key and talk. Your last results show up here.")
            .textRole(.support, color: Theme.ink2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .card(padding: 0)
      } else {
        VStack(spacing: 0) {
          ForEach(Array(latest.enumerated()), id: \.element.id) { i, item in
            if i > 0 { ThemeDivider().padding(.horizontal, 16) }
            ResultRow(item: item, showDate: true)
          }
        }
        .clippedCard()
      }
    }
  }
}
