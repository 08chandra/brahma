import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The company's items as a tree table (epic, its tasks, ...) with an inspector for the selected one.
struct BacklogView: View {
    @Bindable var model: AppModel
    @State private var shown = BacklogView.pageSize

    static let pageSize = 200
    private static let keyWidth: CGFloat = 72
    private static let typeWidth: CGFloat = 44
    private static let statusWidth: CGFloat = 84
    private static let pWidth: CGFloat = 26
    private static let tierWidth: CGFloat = 32
    private static let ownerWidth: CGFloat = 70

    /// While the inspector shows HISTORY, the table keeps only its Key, Title and Status columns and the inspector takes the
    /// rest of the width.
    private var compact: Bool { model.selectedItem.map { model.isReplaying(itemId: $0.id) } ?? false }

    /// X8-51: the inspector is open (DETAIL or HISTORY), so the title column is narrow: outside content is an icon, not a chip.
    private var narrow: Bool { model.selectedItemID != nil }

    var body: some View {
        let rows = model.backlogRows
        HStack(spacing: 0) {
            Panel(title: "Backlog", padded: false, accessory: {
                HStack(spacing: BrahmaTheme.spaceM) {
                    Toggle(isOn: $model.showDoneItems) {
                        Text(verbatim: "Show done").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    Button { model.presentedSheet = .newItem } label: { Label("New Item", systemImage: "plus") }
                        .buttonStyle(.brahma)
                }
            }, content: { table(rows) })
            .frame(width: compact ? 360 : nil)
            if let item = model.selectedItem {
                Hairline(axis: .vertical)
                ItemInspector(model: model, item: item)
                    .id(item.key)
                    .frame(minWidth: compact ? 420 : 380, maxWidth: compact ? .infinity : 380)
                    .frame(maxHeight: .infinity)
                    .background(BrahmaTheme.bg2)
            }
        }
        .padding(BrahmaTheme.spaceS)
    }

    @ViewBuilder private func table(_ rows: [ShownItemRow]) -> some View {
        if rows.isEmpty {
            MonoEmptyState("No items yet", detail: "New Item adds the first one; agents can add more.")
        } else {
            let visible = Array(rows.prefix(shown))
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    ColumnHeader("Key").frame(width: Self.keyWidth, alignment: .leading)
                    if !compact { ColumnHeader("Type").frame(width: Self.typeWidth, alignment: .leading) }
                    ColumnHeader("Title").frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
                    ColumnHeader("Status").frame(width: Self.statusWidth, alignment: .leading)
                    if !compact {
                        ColumnHeader("P").frame(width: Self.pWidth, alignment: .leading)
                        ColumnHeader("Tier").frame(width: Self.tierWidth, alignment: .leading)
                        ColumnHeader("Owner").frame(width: Self.ownerWidth, alignment: .leading)
                        ColumnHeader("Check").frame(width: 100, alignment: .leading)
                    }
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.rowHeight)
                .background(BrahmaTheme.bg3)
                .overlay(alignment: .bottom) { Hairline() }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, row in
                            rowView(row)
                                .tableRow(index: index, selected: row.itemID == model.selectedItemID)
                                .onTapGesture { model.selectedItemID = row.itemID }
                        }
                    }
                }
                Hairline()
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel(model.work.truncated ? Shown.engine("SHOWING \(visible.count) OF \(rows.count)+") : Shown.engine("SHOWING \(visible.count) OF \(rows.count)"),
                              color: BrahmaTheme.text1)
                    Spacer()
                    if visible.count < rows.count {
                        Button("Load more") { shown += Self.pageSize }.buttonStyle(.brahma)
                    }
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.panelHeaderHeight)
                .background(BrahmaTheme.bg3)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func rowView(_ row: ShownItemRow) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            HStack(spacing: 3) {
                if row.reviewFlags.isEmpty {
                    Color.clear.frame(width: 10)
                } else {
                    Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(BrahmaTheme.warning)
                        .help(shown: row.reviewFlagsHelp)
                }
                GatedText(row.key).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0).lineLimit(1)
            }
            .frame(width: Self.keyWidth, alignment: .leading)
            if !compact {
                GatedText(row.type).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                    .frame(width: Self.typeWidth, alignment: .leading)
            }
            HStack(spacing: 6) {
                // Plan G over Task 10 fix round 2 (Ruling 5): the title is the row's gated line, through the company's gate.
                GatedText(row.title)
                    .font(row.hasChildren ? BrahmaTheme.bodyStrong : BrahmaTheme.body)
                    .foregroundStyle(row.status == .done ? BrahmaTheme.text2 : BrahmaTheme.text0)
                    .lineLimit(1)
                // Task 10 fix round 1 (X8-51): outside content is marked on the row itself.
                // Narrow (inspector open): an icon, so the title keeps its width; wide: the text chip.
                if row.external {
                    if narrow {
                        Image(systemName: "shield.lefthalf.filled").font(.system(size: 10)).foregroundStyle(BrahmaTheme.warning)
                            .help(shown: EngineLabels.externalHelp).accessibilityLabel(shown: EngineLabels.externalHelp)
                    } else {
                        ExternalChip(note: nil).fixedSize()
                    }
                }
                if let chip = row.intensityChip {
                    if row.intensityUnconfirmed { WarningChip(label: chip) } else { StatusChip(label: chip, color: BrahmaTheme.accent) }
                }
            }
            .padding(.leading, CGFloat(row.depth) * 14)
            .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            ItemStatusChip(status: row.status).frame(width: Self.statusWidth, alignment: .leading)
            if !compact { trailingColumns(row) }
        }
        .accessibilityElement(children: .combine)
    }

    /// P, Tier, Owner and Check (left out of the compact table).
    @ViewBuilder private func trailingColumns(_ row: ShownItemRow) -> some View {
        GatedText(row.priorityLabel).font(BrahmaTheme.monoSmall).foregroundStyle(row.priority < 2 ? BrahmaTheme.warning : BrahmaTheme.text1)
            .frame(width: Self.pWidth, alignment: .leading)
        GatedText(row.tier).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
            .frame(width: Self.tierWidth, alignment: .leading)
        GatedText(row.assignee ?? .engine("—")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
            .lineLimit(1).frame(width: Self.ownerWidth, alignment: .leading)
        GatedText(row.checkLabel).font(BrahmaTheme.monoSmall).foregroundStyle(checkColor(row.checkTone))
            .lineLimit(1).frame(width: 100, alignment: .leading)
    }
}

/// Form, check line, branch and worktree, dependencies, the last 20 events and the owner's status moves.
private struct ItemInspector: View {
    let model: AppModel
    let item: WorkItem
    /// Plan G10 (D6): the form as `fresh` opened it (redacted where the item holds a stored value); nil when the values
    /// can't be read (no editor shows).
    @State private var form: ItemForm?
    @State private var detail: ItemDetail?
    @State private var merge: ItemMergeDetail?
    /// Plan X8 Task 10: the PR and ORIGIN section's inputs (drawn through the company's gate with the card).
    @State private var prSource: ItemPRSource?
    @State private var saving = false
    /// Final fix wave (MUST 2): set when a gate change redacted a field mid-edit.
    @State private var gateNotice: Shown?

    var body: some View {
        let card = model.itemCard(item, detail: detail, merge: merge, pr: prSource)
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: card.row.key) {
                // HISTORY: the item's whole history (owner only), in place of the detail.
                Segmented(options: [(false, "Detail" as StaticString), (true, "History")], selection: model.isReplaying(itemId: item.id),
                          label: "Inspector view") { on in
                    if on { model.openReplay(itemKey: item.key) } else { model.closeReplay() }
                }
                if !model.isReplaying(itemId: item.id) {
                    // Plan O Task O10: a redacted, shareable replay of this item.
                    Button { model.presentedSheet = .replayExport(itemKey: item.key) } label: {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(BrahmaTheme.text1)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Export replay…")
                    .accessibilityLabel("Export replay")
                }
                Button { model.selectedItemID = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(BrahmaTheme.text1)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close inspector")
            }
            if model.isReplaying(itemId: item.id), let replay = model.replay {
                ReplayView(replay: replay) { model.presentedSheet = .replayExport(itemKey: item.key) }
            } else {
                detailScroll(card)
            }
        }
        // The form opens again only when the item changes (main's rule).
        .task(id: item.updatedAt) {
            form = fresh
            gateNotice = nil
            detail = await model.itemDetail(key: item.key)
            merge = await model.itemMergeDetail(itemKey: item.key)
            prSource = await model.itemPRSource(itemKey: item.key)
        }
        // Final fix wave (MUST 2, D6): a gate change keeps the owner's edits. Only a field that holds a value now is redacted or
        // locked (and the notice says so); unread values hide the form (paused) without dropping it.
        .onChange(of: model.displayGate(for: item).fingerprint) {
            guard let current = form else { form = fresh; return }
            let (next, notice) = current.regated(by: model.displayGate(for: item))
            if let notice { form = next; gateNotice = notice }
        }
        .onChange(of: model.work.latestRuns[item.id]?.status) {
            Task { detail = await model.itemDetail(key: item.key) }
        }
        // The queue moves without touching the item until it lands or bounces: follow the snapshot's merge state too.
        .onChange(of: model.snapshot.merge) {
            Task { merge = await model.itemMergeDetail(itemKey: item.key); prSource = await model.itemPRSource(itemKey: item.key) }
        }
    }

    private func detailScroll(_ card: ShownItemCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                // Final wave B6 (item 18): the read view is shared with an item ref's body (which draws a gated copy).
                // X8-51: the header title is the card's gated one.
                ItemReadView(card: card, onSkipComment: { requestId in
                    Task {
                        if await model.skipIssueComment(requestId: requestId) { prSource = await model.itemPRSource(itemKey: item.key) }
                    }
                })
                Hairline()
                moves
                if form != nil, !model.displayGate(for: item).isRead {
                    Text(shown: EngineLabels.editingPaused)
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let current = form {
                    if let gateNotice {
                        Text(shown: gateNotice)
                            .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ItemFormFields(form: Binding(get: { form ?? current }, set: { form = $0 }), handles: model.handleChoices,
                                   unconfirmedNote: card.row.unconfirmedNote)
                    let refusal = current.saveRefusal(opened: fresh, gate: model.displayGate(for: item))
                    HStack {
                        if let refusal {
                            GatedText(refusal)
                                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Save") {
                            saving = true
                            Task { _ = await model.updateItem(key: item.key, current); saving = false }
                        }
                        .buttonStyle(.brahmaPrimary)
                        .disabled(saving || current == fresh || refusal != nil
                                  || current.validate(knownHandles: Set(model.snapshot.agents.map(\.name))) != nil)
                    }
                }
                if let events = card.detail?.events, !events.isEmpty {
                    Hairline()
                    ItemEventsView(events: events)
                }
            }
            .padding(BrahmaTheme.spaceM)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The form as the stored item would fill it in, through the company's gate (Plan G10: redacted, or locked per field).
    private var fresh: ItemForm? {
        ItemForm(item: item, handles: model.handles, gate: model.displayGate(for: item))
    }

    @ViewBuilder private var moves: some View {
        let targets = OwnerMoves.targets(from: item.status)
        if !targets.isEmpty {
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel("Move to")
                ForEach(targets, id: \.self) { target in
                    Button { Task { _ = await model.moveItem(key: item.key, to: target) } } label: { Text(shown: target.shownTitle) }
                        .buttonStyle(.brahma)
                }
            }
        }
    }
}

// MARK: - Item read view (3a), shared with item ref bodies

/// The 3a item sheet's read view: title and chips (status, priority, tier, intensity), the blocked reason and review flags, the
/// check line and command with its tail, owner / reviewer / team / sprint / parent / branch / worktree, the MERGE section and
/// what the item waits for. Plan G6: it draws only the card's `Shown` fields (`AppModel.itemCard`, `RefItemCard.shown`).
struct ItemReadView: View {
    let card: ShownItemCard
    /// X8-54: the owner's Skip on a held status comment (the inspector's only).
    var onSkipComment: ((EntityID) -> Void)? = nil

    private var row: ShownItemRow { card.row }

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            header
            Hairline()
            checkSection
            Hairline()
            where_
            Hairline()
            ItemMergeSection(lines: card.merge)
            if let pr = card.pr, !pr.isEmpty {
                Hairline()
                ItemPRSection(lines: pr, onSkipComment: onSkipComment)
            }
            if let deps = card.detail?.dependencies, !deps.isEmpty {
                Hairline()
                CapsLabel("Waits for")
                ForEach(deps) { dep in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(dep.key).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0)
                        GatedText(dep.title).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                        Spacer(minLength: 4)
                        ItemStatusChip(status: dep.status)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            GatedText(row.title).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                .textSelection(.enabled)
            HStack(spacing: BrahmaTheme.spaceS) {
                ItemStatusChip(status: card.status)
                StatusChip(label: row.priorityLabel, color: row.priority < 2 ? BrahmaTheme.warning : BrahmaTheme.text2)
                StatusChip(label: row.tierChip, color: BrahmaTheme.text2)
                if let chip = row.intensityChip {
                    if row.intensityUnconfirmed { WarningChip(label: chip) } else { StatusChip(label: chip, color: BrahmaTheme.accent) }
                }
            }
            // Final review half B: an item the owner's MCP client filed says so, with the command that confirms it.
            if let client = card.detail?.clientLine {
                GatedText(client).font(BrahmaTheme.monoSmall)
                    .foregroundStyle(card.detail?.clientUnconfirmed == true ? BrahmaTheme.warning : BrahmaTheme.text1)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let blocked = row.blockedLine, card.status == .blocked {
                GatedText(blocked).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.danger)
            }
            if !row.reviewFlags.isEmpty {
                ForEach(Array(row.reviewFlags.enumerated()), id: \.offset) { _, flag in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(BrahmaTheme.warning)
                        GatedText(flag).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.warning)
                    }
                }
            }
        }
    }

    private var checkSection: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            CapsLabel("Check")
            GatedText(row.checkLabel).font(BrahmaTheme.mono).foregroundStyle(checkColor(row.checkTone))
            if let command = card.checkCommand {
                GatedText(command).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                    .textSelection(.enabled)
            }
            if let tail = card.detail?.checkTail { MonoBlock(text: tail) }
        }
    }

    private var where_: some View {
        var rows = [KeyValueRow(label: "Owner", value: row.assignee ?? .engine("unassigned")),
                    KeyValueRow(label: "Reviewer", value: row.reviewer ?? .engine("none"))]
        if let team = row.team { rows.append(KeyValueRow(label: "Team", value: team)) }
        if let sprint = row.sprintName { rows.append(KeyValueRow(label: "Sprint", value: sprint, mono: true)) }
        if let parent = card.detail?.parentKey { rows.append(KeyValueRow(label: "Parent", value: parent, mono: true)) }
        if let branch = card.detail?.branch { rows.append(KeyValueRow(label: "Branch", value: branch, mono: true)) }
        if let worktree = card.detail?.worktree { rows.append(KeyValueRow(label: "Worktree", value: worktree, mono: true)) }
        return KeyValueGrid(rows: rows)
    }
}

/// The item's last events, newest first (the 3a inspector's list; an item ref's card).
struct ItemEventsView: View {
    let events: [ShownItemDetail.Event]

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            CapsLabel(Shown.engine("LAST \(events.count) EVENTS"))
            ForEach(events.reversed()) { e in
                HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                    GatedText(e.time).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    GatedText(e.actor).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                    GatedText(e.text).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
