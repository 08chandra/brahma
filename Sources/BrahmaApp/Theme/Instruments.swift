import SwiftUI
import BrahmaCore
import BrahmaAppModel

// Chrome instruments: company rail tile and usage meter.

/// 52 pt rail row holding a 32 pt square monogram tile: status dot bottom-right (running green,
/// paused grey), accent unread badge top-right, 2 pt accent bar on the rail's left edge when selected.
struct RailTile: View {
    /// Plan G11: the company's initials, gated (`ShownCompanyRow`-style: drawn from the company's name).
    let initials: Shown
    let selected: Bool
    let running: Bool
    let badge: Int
    @State private var hovered = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: BrahmaTheme.radiusLarge)
                .fill(selected ? BrahmaTheme.bg4 : (hovered ? BrahmaTheme.bg3 : BrahmaTheme.bg2))
            RoundedRectangle(cornerRadius: BrahmaTheme.radiusLarge)
                .strokeBorder(selected ? BrahmaTheme.accent : BrahmaTheme.line, lineWidth: 1)
            GatedText(initials)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(selected ? BrahmaTheme.text0 : BrahmaTheme.text1)
        }
        .frame(width: BrahmaTheme.railTile, height: BrahmaTheme.railTile)
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(running ? BrahmaTheme.running : BrahmaTheme.sleeping)
                .frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(BrahmaTheme.bg1, lineWidth: 2).padding(-2))
                .offset(x: 3, y: 3)
        }
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Text(shown: badge > 99 ? .engine("99+") : Shown.engine("\(badge)"))
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.accent))
                    .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.bg1, lineWidth: 1).padding(-1))
                    .offset(x: 6, y: -6)
            }
        }
        .frame(width: BrahmaTheme.railWidth, height: BrahmaTheme.railTile + 8)
        .overlay(alignment: .leading) {
            if selected {
                Rectangle().fill(BrahmaTheme.accent).frame(width: 2, height: BrahmaTheme.railTile)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(BrahmaTheme.fast) { hovered = inside } }
    }
}

/// `5H 52% ▮▮▮▯▯ · 7D 26% · RESETS 20:00` in monospace. Display only: the tested copy stays `AppModel.usageLine`.
struct UsageMeter: View {
    let info: RateLimitInfo?
    var now: Date = .now
    /// The owner's time zone, for the reset time.
    var timeZone: TimeZone = .current
    /// Accessibility text (the model's `usageLine`).
    var accessibilityText: Shown

    var body: some View {
        HStack(spacing: 6) {
            if let info {
                window("5H", info.fiveHourUtilization, bar: true)
                separator
                window("7D", info.sevenDayUtilization, bar: false)
                if let reset = info.resetsAt, reset > now {
                    separator
                    label("RESETS")
                    Text(shown: Shown.engine("\(reset, pattern: "HH:mm", timeZone: timeZone)")).foregroundStyle(BrahmaTheme.text0)
                }
            } else {
                label("USAGE")
                Text(verbatim: "NO DATA").foregroundStyle(BrahmaTheme.text2)
            }
        }
        .font(BrahmaTheme.monoSmall)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown: accessibilityText)
    }

    private var separator: some View { Text(verbatim: "·").foregroundStyle(BrahmaTheme.text2) }

    private func label(_ s: StaticString) -> some View { Text(shown: Shown.engine(s)).foregroundStyle(BrahmaTheme.text2) }

    /// The five-cell bar, filled `filled` cells (engine literals).
    private static let filledCells: [Shown] = [.engine(""), .engine("▮"), .engine("▮▮"), .engine("▮▮▮"), .engine("▮▮▮▮"), .engine("▮▮▮▮▮")]
    private static let emptyCells: [Shown] = [.engine(""), .engine("▯"), .engine("▯▯"), .engine("▯▯▯"), .engine("▯▯▯▯"), .engine("▯▯▯▯▯")]

    private func window(_ name: StaticString, _ value: Double?, bar: Bool) -> some View {
        let color = Self.color(value)
        return HStack(spacing: 5) {
            label(name)
            Text(shown: value.map { Shown.engine("\(Int(($0 * 100).rounded()))%") } ?? .engine("n/a")).foregroundStyle(color)
            if bar, let value {
                let filled = min(5, max(0, Int((value * 5).rounded())))
                Text(shown: Self.filledCells[filled]).foregroundStyle(color)
                    + Text(shown: Self.emptyCells[5 - filled]).foregroundStyle(BrahmaTheme.text2)
            }
        }
    }

    private static func color(_ value: Double?) -> Color {
        guard let value else { return BrahmaTheme.text2 }
        if value >= 0.9 { return BrahmaTheme.danger }
        if value >= 0.75 { return BrahmaTheme.warning }
        return BrahmaTheme.text0
    }
}
