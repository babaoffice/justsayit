import SwiftUI

/// The activity heatmap: about 26 weeks of squares, Monday first, month labels on top, a Less / More legend below.
/// Blue from a light tint to #0F5BFF; each cell fades in with a small stagger when the page opens.
struct ActivityHeatmap: View {
  @EnvironmentObject var stats: StatsStore
  @State private var appeared = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var width: CGFloat = 400
  private let minCell: CGFloat = 11
  private let maxCell: CGFloat = 16
  private let gap: CGFloat = 3
  private let labelWidth: CGFloat = 30
  private let monthRow: CGFloat = 16

  var body: some View {
    let weeks = max(10, min(26, Int((width - labelWidth + gap) / (minCell + gap))))
    let cell = min(maxCell, max(minCell, ((width - labelWidth + gap) / CGFloat(weeks) - gap).rounded(.down)))
    return VStack(alignment: .leading, spacing: 10) {
      grid(weeks: weeks, cell: cell)
        .frame(height: monthRow + 7 * cell + 6 * gap, alignment: .top)
      legend
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(GeometryReader { g in Color.clear.preference(key: HeatWidthKey.self, value: g.size.width) })
    .onPreferenceChange(HeatWidthKey.self) { if $0 > 0 { width = $0 } }
    .onAppear { appeared = true }
  }

  private func grid(weeks: Int, cell: CGFloat) -> some View {
    let columns = stats.heatColumns(weeks: weeks)
    let months = monthLabels(columns)
    return HStack(alignment: .top, spacing: gap) {
      VStack(alignment: .leading, spacing: gap) {
        Color.clear.frame(height: monthRow - gap)
        ForEach(0..<7, id: \.self) { row in
          Text(row == 0 ? "Mon" : row == 2 ? "Wed" : row == 4 ? "Fri" : "")
            .font(Theme.font(10)).foregroundStyle(Theme.ink3)
            .frame(width: labelWidth - gap, height: cell, alignment: .leading)
        }
      }
      ForEach(Array(columns.enumerated()), id: \.offset) { c, col in
        VStack(spacing: gap) {
          Text(months[c] ?? "")
            .font(Theme.font(10)).foregroundStyle(Theme.ink3)
            .fixedSize()
            .frame(width: cell, height: monthRow - gap, alignment: .leading)
          ForEach(Array(col.enumerated()), id: \.offset) { r, item in
            if item.isFuture {
              Color.clear.frame(width: cell, height: cell)
            } else {
              RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Theme.heat(item.level))
                .frame(width: cell, height: cell)
                .opacity(appeared || reduceMotion ? 1 : 0)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.6)
                .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28)
                  .delay(Double(c) * 0.014 + Double(r) * 0.004), value: appeared)
                .help(tip(item))
            }
          }
        }
      }
    }
  }

  /// A month name above the first column of a new month. A label is skipped when the next column starts another month
  /// (the partial first column), so two names never collide.
  private func monthLabels(_ columns: [[HeatCell]]) -> [Int: String] {
    var cal = Calendar.current
    cal.firstWeekday = 2
    var out: [Int: String] = [:]
    var previous: Int?
    for (i, col) in columns.enumerated() {
      guard let d = col.first?.date else { continue }
      let m = cal.component(.month, from: d)
      if m != previous { out[i] = Self.monthFormatter.string(from: d) }
      previous = m
    }
    if out[0] != nil, out[1] != nil { out[0] = nil }
    return out
  }

  private func tip(_ c: HeatCell) -> String {
    let d = Self.dayFormatter.string(from: c.date)
    return c.words == 0 ? "\(d): nothing dictated" : "\(d): \(CountUpText.format(Double(c.words), decimals: 0)) words"
  }

  private var legend: some View {
    HStack(spacing: 4) {
      Spacer()
      Text("Less").font(Theme.font(10)).foregroundStyle(Theme.ink3)
      ForEach(0..<5, id: \.self) { l in
        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.heat(l)).frame(width: 11, height: 11)
      }
      Text("More").font(Theme.font(10)).foregroundStyle(Theme.ink3)
    }
  }

  private static let monthFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "MMM"
    return f
  }()

  private static let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "EEE d MMM yyyy"
    return f
  }()
}

private struct HeatWidthKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
