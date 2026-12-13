import SwiftUI
import BrahmaCore
import BrahmaAppModel

// Small pieces shared by the backlog, board and Inbox. Agent-sourced strings are always `Text(verbatim:)`.

extension WorkItemStatus {
    /// backlog `text2`, ready `ready`, inProgress `running`, inReview `accent`, done `success`, blocked `danger`.
    var chipColor: Color {
        switch self {
        case .backlog: BrahmaTheme.text2
        case .ready: BrahmaTheme.ready
        case .inProgress: BrahmaTheme.running
        case .inReview: BrahmaTheme.accent
        case .done: BrahmaTheme.success
        case .blocked: BrahmaTheme.danger
        }
    }
}

struct ItemStatusChip: View {
    let status: WorkItemStatus

    var body: some View {
        StatusChip(label: status.shownTitle, color: status.chipColor)
    }
}

/// A `warning` chip: review flags, over-budget, ahead-of-pace, "changed since proposed", reserved matters, "unconfirmed".
struct WarningChip: View {
    let label: ThemeText

    init(label: Shown) { self.label = .shown(label) }
    init(label: StaticString) { self.label = ThemeText(label) }

    var body: some View {
        StatusChip(themeLabel: label, color: BrahmaTheme.warning)
    }
}

/// An engine-hold style `danger` chip.
struct DangerChip: View {
    let label: String

    var body: some View {
        StatusChip(label: label, color: BrahmaTheme.danger)
    }
}

/// Mono block for check output and other tails; selectable, never interpreted.
struct MonoBlock: View {
    let text: ThemeText
    var maxHeight: CGFloat = 120

    init(text: Shown, maxHeight: CGFloat = 120) { self.text = .shown(text); self.maxHeight = maxHeight }

    init(text: StaticString, maxHeight: CGFloat = 120) { self.text = ThemeText(text); self.maxHeight = maxHeight }

    @_disfavoredOverload @available(*, deprecated, message: "draw company text as Shown (Plan G)")
    init(text: String, maxHeight: CGFloat = 120) { self.text = .raw(text); self.maxHeight = maxHeight }

    var body: some View {
        ScrollView {
            // Re-review 2, I-D: hidden and bidi characters as visible markers (deploy commands, alert details, plans). A
            // `Shown` is already marked by its gate.
            Group {
                if case .shown(let s) = text { Text(shown: s).foregroundStyle(BrahmaTheme.text1) } else { RefStyle.marked(text.string(), color: BrahmaTheme.text1) }
            }
                .font(BrahmaTheme.monoSmall)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BrahmaTheme.spaceS)
        }
        .frame(maxHeight: maxHeight)
        .background(BrahmaTheme.bg0)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }
}

/// Plan G6: the color of a check line's tone (`CheckTone`, never read off the drawn text).
func checkColor(_ tone: CheckTone) -> Color {
    switch tone {
    case .danger: BrahmaTheme.danger
    case .warning: BrahmaTheme.warning
    case .success: BrahmaTheme.success
    case .neutral: BrahmaTheme.text1
    }
}

/// Color for a check line: failures `danger`, pass `success`, everything else `text1`.
func checkColor(_ label: String) -> Color {
    if label.contains("failed") || label.contains("timed out") || label.contains("error") { return BrahmaTheme.danger }
    if label.contains("(flaky)") || label.contains("inconclusive") { return BrahmaTheme.warning }
    if label.contains("passed") { return BrahmaTheme.success }
    return BrahmaTheme.text1
}
