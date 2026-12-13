import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Six 220 pt columns, one per status. The owner can drag a card only where `OwnerMoves` allows: In review and Done are
/// written by the engine alone.
struct BoardView: View {
    @Bindable var model: AppModel

    static let columnWidth: CGFloat = 220
    static let minColumnWidth: CGFloat = 150

    var body: some View {
        let columns = model.boardColumns
        Panel(title: "Board", padded: false, accessory: { sprintPicker }, content: {
            GeometryReader { proxy in
                // 220 pt when the window has room; narrower (never under 150) so all six columns stay in view.
                let width = max(Self.minColumnWidth, min(Self.columnWidth, (proxy.size.width - 5) / CGFloat(columns.count)))
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                            if index > 0 { Hairline(axis: .vertical) }
                            BoardColumnView(model: model, column: column)
                                .frame(width: width)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        })
        .padding(BrahmaTheme.spaceS)
    }

    private var sprintPicker: some View {
        Picker("Sprint", selection: $model.boardSprint) {
            Text(verbatim: "All items").tag(EntityID?.none)
            ForEach(model.sprintPicks) { sprint in
                GatedText(sprint.shown).tag(EntityID?.some(sprint.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
    }
}

private struct BoardColumnView: View {
    let model: AppModel
    let column: ShownBoardColumn
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Circle().fill(column.status.chipColor).frame(width: 6, height: 6)
                CapsLabel(column.title, color: BrahmaTheme.text1)
                Spacer()
                MonoChip(text: Shown.engine("\(column.rows.count)"), color: BrahmaTheme.text1)
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(height: BrahmaTheme.rowHeight)
            .background(BrahmaTheme.bg3)
            .overlay(alignment: .bottom) { Hairline() }
            ScrollView {
                LazyVStack(spacing: BrahmaTheme.spaceS) {
                    if column.rows.isEmpty {
                        Text(verbatim: "NONE").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                            .frame(maxWidth: .infinity).padding(.top, BrahmaTheme.spaceM)
                    }
                    ForEach(column.rows) { row in
                        BoardCard(model: model, row: row)
                    }
                }
                .padding(BrahmaTheme.spaceS)
            }
        }
        .frame(maxHeight: .infinity)
        .background(targeted ? BrahmaTheme.bg3.opacity(0.5) : BrahmaTheme.bg2)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let item = model.item(dragId: id) else { return false }
            let key = item.key
            guard OwnerMoves.allows(from: item.status, to: column.status) else {
                model.report(column.status == .inReview || column.status == .done
                    ? "Only the engine moves an item into \(column.status.title): it runs the check and the review."
                    : "\(key) can't move from \(item.status.title) to \(column.status.title) by hand.")
                return false
            }
            Task { _ = await model.moveItem(key: key, to: column.status) }
            return true
        } isTargeted: { targeted = $0 }
    }
}

private struct BoardCard: View {
    let model: AppModel
    let row: ShownItemRow
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if !row.reviewFlags.isEmpty {
                    Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(BrahmaTheme.warning)
                }
                GatedText(row.key).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                Spacer(minLength: 2)
                GatedText(row.priorityLabel).font(BrahmaTheme.monoTiny)
                    .foregroundStyle(row.priority < 2 ? BrahmaTheme.warning : BrahmaTheme.text2)
                GatedText(row.tier).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // Plan G over X8 final wave: the title is the row's gated line (`ShownItemRow.title`).
                GatedText(row.title).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).lineLimit(3)
                    .multilineTextAlignment(.leading)
                // X8-51: outside content is marked on the card itself.
                if row.external {
                    Image(systemName: "shield.lefthalf.filled").font(.system(size: 10)).foregroundStyle(BrahmaTheme.warning)
                        .help(shown: EngineLabels.externalHelp)
                        .accessibilityLabel(shown: EngineLabels.externalHelp)
                }
            }
            HStack(spacing: 5) {
                GatedText(row.assignee ?? .engine("unassigned")).font(BrahmaTheme.monoTiny)
                    .foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                Spacer(minLength: 2)
                if let chip = row.intensityChip {
                    if row.intensityUnconfirmed { WarningChip(label: chip) } else { StatusChip(label: chip, color: BrahmaTheme.accent) }
                }
            }
            if row.hasCheck {
                GatedText(row.checkLabel).font(BrahmaTheme.monoTiny).foregroundStyle(checkColor(row.checkTone)).lineLimit(1)
            }
            if row.status == .blocked, let reason = row.blockedReason {
                GatedText(reason).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.danger).lineLimit(2)
            }
        }
        .padding(BrahmaTheme.spaceS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(hovered ? BrahmaTheme.bg4 : BrahmaTheme.bg3))
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(row.status.chipColor).frame(width: 2) }
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(BrahmaTheme.fast) { hovered = inside } }
        .onTapGesture { model.apply(.item(key: row.actionKey)) }
        // G9, final fix wave (should-fix 9): a drag carries the item's engine id only (a UUID the drop resolves): a key's
        // prefix is the company's text, and a drag's plain text can be dropped into any app.
        .draggable(row.id)
        .contextMenu {
            ForEach(OwnerMoves.targets(from: row.status), id: \.self) { target in
                Button { Task { _ = await model.moveItem(key: row.actionKey, to: target) } } label: { Text(shown: target.shownMoveTitle) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
