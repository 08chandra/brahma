import Foundation
import BrahmaCore

/// Plan G (spec §6.5): the `Shown` projections of the presentation rows a view draws. Each is top-level (`Shown<Row>`), so it
/// can't shadow `Shown`; its company-derived fields are `Shown`, built by the company's `DisplayGate`; engine fields (a count,
/// a status code, a flag) stay typed. G3 adds the preview's rows; G5–G8 add the rest.
public enum ShownRows {
    /// A backlog, board or picker row as drawn (G5 H5, G6 D1): every company field (key, type, title, people, team, sprint,
    /// blocked reason) a gated line; the review flags each a gated line, and their hover text the joined flags through one
    /// multi-line `show` (never a join of gated parts, spec §6.2); the engine's words (status, priority, tier, check,
    /// intensity) engine text. `lines` memoizes repeated fields (a handle, a team, a type) within one projection.
    static func item(_ row: ItemRow, gate: DisplayGate, lines: LineCache? = nil) -> ShownItemRow {
        let cache = lines ?? LineCache(gate: gate)
        let tone = CheckTone(row.check)
        return ShownItemRow(
            id: row.id, actionKey: row.key, key: cache.line(row.key), type: cache.line(row.type), title: gate.line(row.title),
            depth: row.depth, status: row.status, statusTitle: statusTitle(row.status), priority: row.priority,
            priorityLabel: .engine("P\(row.priority)"), tier: tier(row.effortTier), tierChip: tierChip(row.effortTier),
            assignee: row.assignee.map { cache.line("@" + $0, max: 400) }, reviewer: row.reviewer.map { cache.line("@" + $0, max: 400) },
            team: row.team.map { cache.line($0, max: 400) }, sprintName: row.sprintName.map { cache.line($0, max: 400) },
            checkLabel: CheckText.shown(row.check), checkTone: tone, hasCheck: row.check.hasCheck || row.check.status != nil || row.check.merging,
            intensityChip: intensityChip(row.intensity, confirmed: row.specConfirmed), intensityUnconfirmed: !row.specConfirmed,
            unconfirmedNote: row.unconfirmedNote == nil ? nil : .engine("unconfirmed: runs as M until a manager confirms"),
            reviewFlags: row.reviewFlags.map { gate.line($0, max: 400) },
            reviewFlagsHelp: gate.show(row.reviewFlags.joined(separator: "\n")),
            blockedReason: row.blockedReason.map { gate.line($0, max: 400) },
            blockedLine: row.blockedReason.map { gate.line("Blocked: " + $0, max: 400) },
            hasChildren: row.hasChildren, external: row.external)
    }

    /// The backlog as drawn (G6): one line cache for the whole list.
    static func backlog(_ rows: [ItemRow], gate: DisplayGate) -> [ShownItemRow] {
        let cache = LineCache(gate: gate)
        return rows.map { item($0, gate: gate, lines: cache) }
    }

    /// G6–G9 fix round 1 (MUST 2): the backlog through a per-row memo under the gate's token: only the rows whose drawn fields
    /// changed are projected (one line cache for them).
    static func backlog(_ rows: [ItemRow], gate: DisplayGate, memo: ShownRowMemo<ShownItemRow>) -> [ShownItemRow] {
        memo.values(fingerprint: gate.fingerprint, keys: rows.map { memoKey([$0]) }) { missing in
            let cache = LineCache(gate: gate)
            return missing.map { item(rows[$0], gate: gate, lines: cache) }
        }
    }

    /// The memo key of a list of rows: every drawn field, in order (cheap: no reflection), hashed by `ShownMemo`.
    static func memoKey(_ rows: [ItemRow]) -> String {
        // Re-review minor: length-prefixed (`<UTF-16 count>:<text>`, `-` for nil), so no field's text — whatever control
        // characters it holds — can end it early or shift the next one: two different rows never share a key.
        var out = ""
        out.reserveCapacity(rows.count * 112)
        func field(_ f: String?) {
            guard let f else { out += "-"; return }
            out += String(f.utf16.count); out += ":"; out += f
        }
        for r in rows {
            field(r.external ? "x" : "-")
            for f in [r.id, r.key, r.title, r.type, r.assignee, r.reviewer, r.team, r.sprintName, r.blockedReason,
                      r.unconfirmedNote, r.status.rawValue, r.intensity.rawValue, r.effortTier.rawValue, r.check.status?.rawValue] {
                field(f)
            }
            field("\(r.depth),\(r.priority),\(r.hasChildren),\(r.check.flaky),\(r.check.merging),\(r.check.hasCheck),\(r.specConfirmed)")
            out += String(r.reviewFlags.count); out += "#"
            for f in r.reviewFlags { field(f) }
            out += ";"
        }
        return out
    }

    /// A board column as drawn: its engine title and its rows.
    static func column(_ c: BoardColumn, gate: DisplayGate, lines: LineCache) -> ShownBoardColumn {
        ShownBoardColumn(status: c.status, title: statusCaps(c.status), rows: c.rows.map { item($0, gate: gate, lines: lines) })
    }

    /// An item's read view (the backlog inspector and an item ref's card): the row, the check command, the detail and the
    /// MERGE lines, each gated as `gatedItemCard` gated them (lines at 400, the check tail a block).
    static func itemCard(item: WorkItem, row: ItemRow, detail: ItemDetail?, merge: ItemMergeDetail?, pr: ItemPRSource? = nil,
                         gate: DisplayGate, timeZone: TimeZone) -> ShownItemCard {
        ShownItemCard(row: Self.item(row, gate: gate), status: item.status,
                      checkCommand: item.checkSpec.map { gate.line("$ " + $0.command, max: 400) },
                      detail: detail.map { itemDetail($0, gate: gate, timeZone: timeZone) },
                      merge: mergeLines(merge?.lines ?? ItemMergeLines(), gate: gate),
                      pr: pr.map { $0.shown(gate) })
    }

    static func itemDetail(_ d: ItemDetail, gate: DisplayGate, timeZone: TimeZone) -> ShownItemDetail {
        let cache = LineCache(gate: gate)
        return ShownItemDetail(
            events: d.events.map { e in
                ShownItemDetail.Event(id: e.id, time: .engine("\(e.time, pattern: "HH:mm", timeZone: timeZone)"),
                                      actor: cache.line(e.actor, max: 400), text: gate.line(e.text.isEmpty ? e.kind : e.text, max: 400))
            },
            dependencies: d.dependencies.map { dep in
                ShownItemDetail.Dependency(id: dep.key, key: cache.line(dep.key), title: gate.line(dep.title, max: 400), status: dep.status)
            },
            checkTail: d.checkTail.map { gate.show($0) }, branch: d.branch.map { gate.line($0, max: 400) },
            worktree: d.worktree.map { gate.line($0, max: 400) }, parentKey: d.parentKey.map { gate.line($0, max: 400) },
            clientLine: d.clientLine.map { gate.line($0, max: 400) }, clientUnconfirmed: d.clientUnconfirmed)
    }

    static func mergeLines(_ l: ItemMergeLines, gate: DisplayGate) -> ShownItemMergeLines {
        func one(_ s: String) -> Shown { gate.line(s, max: 400) }
        return ShownItemMergeLines(branchLine: one(l.branchLine), aheadBehind: one(l.aheadBehind), diffLine: one(l.diffLine),
                                   verifiedLine: one(l.verifiedLine), statusTitle: l.statusTitle.map(one), tone: l.tone,
                                   requestRef: l.requestRef.map(one), mergeLine: l.mergeLine.map(one),
                                   failureTail: l.failureTail.map { gate.show($0) })
    }

    /// A merge queue row as drawn (G6): every text cell a gated line; the accessibility text built as one string and gated
    /// whole (never a join of gated cells).
    static func merge(_ r: MergeRow, gate: DisplayGate, timeZone: TimeZone, lines: LineCache) -> ShownMergeRow {
        ShownMergeRow(id: r.id, ref: lines.line(r.ref), itemKey: lines.line(r.itemKey), title: gate.line(r.title),
                      holder: lines.line(r.holder, max: 400), statusTitle: mergeStatusTitle(r.status), tone: r.tone,
                      position: r.position, detail: gate.line(r.detail, max: 400), commit: lines.line(r.commit),
                      when: .engine("\(r.enqueuedAt, pattern: "yyyy-MM-dd HH:mm", timeZone: timeZone)"), canRetry: r.canRetry,
                      status: r.status,
                      accessibility: gate.line("\(r.ref) \(r.itemKey) \(r.statusTitle) \(r.detail)", max: 400))
    }

    /// The merge queue's header strip as drawn: the engine's words engine text, everything read from the store or git (the
    /// hold's reason, main's head, the strategy, the main check command) gated as lines.
    static func mergeHeader(_ h: MergeHeader, openCount: Int, gate: DisplayGate) -> ShownMergeHeader {
        let title: Shown = h.canResume ? .engine("QUEUE HELD") : openCount > 0 ? .engine("\(openCount) IN QUEUE") : .engine("QUEUE IDLE")
        return ShownMergeHeader(title: title, tone: h.tone, detail: gate.line(h.detail, max: 400), canResume: h.canResume,
                                main: gate.line(h.main), batch: gate.line(h.batch), strategy: gate.line(h.strategy),
                                mainCheck: gate.line(h.mainCheck, max: 400), hasMainCheck: h.hasMainCheck,
                                held: h.held.map { gate.line($0, max: 400) }, unfinishedBatch: h.unfinishedBatch.map { gate.line($0) })
    }

    /// A release row as drawn (G6; L's inspector and a release ref): every text field a gated line, the rollback plan a
    /// block, and the rollback alert's title and message each composed whole and gated. `linkless` (a ref body) drops Open.
    static func release(_ r: ReleaseRow, gate: DisplayGate, timeZone: TimeZone, linkless: Bool = false) -> ShownReleaseRow {
        func one(_ s: String) -> Shown { gate.line(s, max: 400) }
        let open = linkless ? nil : r.openURL
        return ShownReleaseRow(
            id: r.id, releaseRef: r.ref, ref: .engine("\(EngineToken.ref(prefix: .R, number: r.number))"), version: one(r.version),
            statusTitle: releaseStatusTitle(r.status), status: r.status, commit: one(r.commit), urlHost: one(r.urlHost),
            smoke: one(r.smoke), smokeTone: CheckTone(label: r.smoke.lowercased()), proposer: one(r.proposer),
            when: .engine("\(r.createdAt, pattern: "yyyy-MM-dd HH:mm", timeZone: timeZone)"),
            rollbackTitle: r.rollbackStatus.map(rollbackTitle), canRollBack: r.canRollBack,
            rollbackDisplay: r.rollbackDisplay.isEmpty ? .engine("—") : gate.show(r.rollbackDisplay),
            openURL: open.flatMap { url in gate.holds(url.absoluteString) || gate.holds(r.openText ?? "") ? nil : url },
            openText: open == nil ? nil : r.openText.map(one),
            rollbackAlertTitle: gate.line("Roll back \(r.version)?", max: 400),
            rollbackAlertMessage: gate.show("The engine runs the rollback recorded before this deploy: \(r.rollbackDisplay). main is not changed."))
    }

    // MARK: Engine words

    static func statusTitle(_ s: WorkItemStatus) -> Shown {
        switch s {
        case .backlog: .engine("Backlog")
        case .ready: .engine("Ready")
        case .inProgress: .engine("In progress")
        case .inReview: .engine("In review")
        case .done: .engine("Done")
        case .blocked: .engine("Blocked")
        }
    }

    /// The title as a caps label draws it (a `Shown` is never re-cased after the gate).
    static func statusCaps(_ s: WorkItemStatus) -> Shown {
        switch s {
        case .backlog: .engine("BACKLOG")
        case .ready: .engine("READY")
        case .inProgress: .engine("IN PROGRESS")
        case .inReview: .engine("IN REVIEW")
        case .done: .engine("DONE")
        case .blocked: .engine("BLOCKED")
        }
    }

    static func tier(_ t: EffortTier) -> Shown {
        switch t {
        case .s: .engine("S")
        case .m: .engine("M")
        case .l: .engine("L")
        }
    }

    static func tierChip(_ t: EffortTier) -> Shown {
        switch t {
        case .s: .engine("Tier S")
        case .m: .engine("Tier M")
        case .l: .engine("Tier L")
        }
    }

    static func intensityChip(_ i: WorkIntensity, confirmed: Bool) -> Shown? {
        switch (i, confirmed) {
        case (.auto, _): nil
        case (.thorough, true): .engine("Thorough")
        case (.thorough, false): .engine("Thorough (unconfirmed)")
        case (.ultra, true): .engine("Ultra")
        case (.ultra, false): .engine("Ultra (unconfirmed)")
        }
    }

    static func mergeStatusTitle(_ s: MergeRequestStatus) -> Shown {
        switch s {
        case .queued: .engine("QUEUED")
        case .running: .engine("MERGING")
        case .landing: .engine("LANDING")
        case .merged: .engine("MERGED")
        case .bounced: .engine("BOUNCED")
        case .failed: .engine("FAILED")
        case .cancelled: .engine("CANCELLED")
        case .handedToPR: .engine("IN A PR")
        }
    }

    static func releaseStatusTitle(_ s: ReleaseStatus) -> Shown {
        switch s {
        case .proposed: .engine("PROPOSED")
        case .approved: .engine("APPROVED")
        case .building: .engine("BUILDING")
        case .deploying: .engine("DEPLOYING")
        case .smoking: .engine("SMOKE TESTING")
        case .deployed: .engine("DEPLOYED")
        case .failed: .engine("FAILED")
        case .rejected: .engine("REJECTED")
        case .cancelled: .engine("CANCELLED")
        case .interrupted: .engine("INTERRUPTED")
        case .rolledBack: .engine("ROLLED BACK")
        }
    }

    static func rollbackTitle(_ s: RollbackStatus) -> Shown {
        switch s {
        case .requested: .engine("ROLLBACK REQUESTED")
        case .running: .engine("ROLLING BACK")
        case .succeeded: .engine("ROLLED BACK")
        case .failed: .engine("ROLLBACK FAILED")
        case .interrupted: .engine("ROLLBACK INTERRUPTED")
        }
    }

    /// A grant ledger row as drawn (H6): the value (a domain or a path an agent asked for) and every other text cell gated as lines.
    static func grant(_ r: GrantRow, gate: DisplayGate) -> ShownGrantRow {
        ShownGrantRow(id: r.id, number: r.number, ref: gate.line(r.ref), kind: gate.line(r.kind), value: gate.line(r.value, max: 400),
                      scopeText: gate.line(r.scopeText), expiresText: gate.line(r.expiresText), approvedBy: gate.line(r.approvedBy),
                      uses: gate.line(r.uses), lastUsed: gate.line(r.lastUsed), isActive: r.isActive)
    }

    /// A backend smoke request as the pane draws it (H2): method, path and error gated as lines.
    static func smoke(_ r: SmokeRow, gate: DisplayGate) -> ShownSmokeRow {
        ShownSmokeRow(method: gate.line(r.method, max: 16), path: gate.line(r.path, max: 400), statusTitle: gate.line(r.statusTitle, max: 8),
                      millis: r.millis, ok: r.ok, error: r.error.flatMap { $0.isEmpty ? nil : gate.line($0, max: 400) })
    }

    /// An operation of the backend's OpenAPI copy (agent-authored, H2): method, path and summary gated as lines.
    static func operation(_ o: OpenAPIOperation, gate: DisplayGate) -> ShownOpenAPIOperation {
        ShownOpenAPIOperation(method: gate.line(o.method, max: 16), path: gate.line(o.path, max: 400),
                              summary: o.summary.flatMap { $0.isEmpty ? nil : gate.line($0, max: 400) })
    }
}

extension WorkItemStatus {
    /// Plan G6: the status's title as engine text.
    public var shownTitle: Shown { ShownRows.statusTitle(self) }

    /// "Move to <title>" (the board's context menu), engine text.
    public var shownMoveTitle: Shown {
        switch self {
        case .backlog: .engine("Move to Backlog")
        case .ready: .engine("Move to Ready")
        case .inProgress: .engine("Move to In progress")
        case .inReview: .engine("Move to In review")
        case .done: .engine("Move to Done")
        case .blocked: .engine("Move to Blocked")
        }
    }
}

/// Plan G6: repeated fields of one projection (a handle, a team, an item type) gated once. Gate-scoped and short-lived; a
/// hit is the `Shown` the same call made, so it changes nothing that is drawn.
final class LineCache {
    let gate: DisplayGate
    private var memo: [Int: [String: Shown]] = [:]
    init(gate: DisplayGate) { self.gate = gate }
    func line(_ raw: String, max: Int = SafeTitle.max) -> Shown {
        if let hit = memo[max]?[raw] { return hit }
        let made = gate.line(raw, max: max)
        memo[max, default: [:]][raw] = made
        return made
    }
}

/// A check or smoke line's tone (Plan G6): the view picks the color from it, never from the drawn text.
public enum CheckTone: Sendable, Equatable {
    case neutral, success, warning, danger

    init(_ i: CheckText.Inputs) { self.init(label: CheckText.shown(i).text) }

    /// The rule `checkColor` applied to a label: failures `danger`, flaky or inconclusive `warning`, a pass `success`.
    init(label: String) {
        if label.contains("failed") || label.contains("timed out") || label.contains("error") { self = .danger }
        else if label.contains("(flaky)") || label.contains("inconclusive") { self = .warning }
        else if label.contains("passed") { self = .success }
        else { self = .neutral }
    }
}

/// `ItemRow` as drawn (Plan G5, G6). `id` and `actionKey` are action values (select, drag, move), never drawn.
public struct ShownItemRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var actionKey: String
    public var key: Shown
    public var type: Shown
    public var title: Shown
    public var depth: Int
    public var status: WorkItemStatus
    public var statusTitle: Shown
    public var priority: Int
    public var priorityLabel: Shown
    public var tier: Shown
    public var tierChip: Shown
    /// `@handle`, gated whole.
    public var assignee: Shown?
    public var reviewer: Shown?
    public var team: Shown?
    public var sprintName: Shown?
    public var checkLabel: Shown
    public var checkTone: CheckTone
    /// False for "No check" (the board leaves the line out).
    public var hasCheck: Bool
    public var intensityChip: Shown?
    public var intensityUnconfirmed: Bool
    public var unconfirmedNote: Shown?
    public var reviewFlags: [Shown]
    public var reviewFlagsHelp: Shown
    public var blockedReason: Shown?
    /// `Blocked: <reason>`, gated whole.
    public var blockedLine: Shown?
    public var hasChildren: Bool
    /// Task 10 fix round 1 (X8-51): the item is outside content; the row carries the EXTERNAL chip (narrow: an icon whose help
    /// is `EngineLabels.externalHelp`).
    public var external: Bool = false
}

/// A live agent's handle (a picker's value, never drawn) and its `@handle` as drawn (Plan G6).
public struct ShownHandleChoice: Sendable {
    public var handle: String
    public var shown: Shown
}

public struct ShownBoardColumn: Equatable, Identifiable, Sendable {
    public var status: WorkItemStatus
    public var title: Shown
    public var rows: [ShownItemRow]
    public var id: WorkItemStatus { status }
}

/// An item's read view as drawn (the backlog inspector, an item ref's card).
public struct ShownItemCard: Equatable, Sendable {
    public var row: ShownItemRow
    public var status: WorkItemStatus
    /// `$ <command>`, gated whole.
    public var checkCommand: Shown?
    public var detail: ShownItemDetail?
    public var merge: ShownItemMergeLines
    /// Plan X8 Task 10: the PR and ORIGIN lines (nil or empty: no section).
    public var pr: ItemPRLines? = nil
}

public struct ShownItemDetail: Equatable, Sendable {
    public struct Event: Equatable, Sendable, Identifiable {
        public var id: Int64
        public var time: Shown
        public var actor: Shown
        /// The event's text, or its kind when it has none.
        public var text: Shown
    }

    public struct Dependency: Equatable, Sendable, Identifiable {
        /// The raw key (an action value, never drawn).
        public var id: String
        public var key: Shown
        public var title: Shown
        public var status: WorkItemStatus
    }

    public var events: [Event]
    public var dependencies: [Dependency]
    public var checkTail: Shown?
    public var branch: Shown?
    public var worktree: Shown?
    public var parentKey: Shown?
    /// Final review half B: who filed it when the owner's MCP client did, gated (`ClientLabel.line`).
    public var clientLine: Shown? = nil
    public var clientUnconfirmed = false
}

public struct ShownItemMergeLines: Equatable, Sendable {
    public var branchLine: Shown
    public var aheadBehind: Shown
    public var diffLine: Shown
    public var verifiedLine: Shown
    public var statusTitle: Shown?
    public var tone: MergeTone?
    public var requestRef: Shown?
    public var mergeLine: Shown?
    public var failureTail: Shown?
}

/// `MergeRow` as drawn (Plan G6). `id` is the request id (Retry's action value).
public struct ShownMergeRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var ref: Shown
    public var itemKey: Shown
    public var title: Shown
    public var holder: Shown
    public var statusTitle: Shown
    public var tone: MergeTone
    public var position: Int?
    public var detail: Shown
    public var commit: Shown
    public var when: Shown
    public var canRetry: Bool
    public var status: MergeRequestStatus
    /// `<ref> <key> <status> <detail>`, composed whole and gated.
    public var accessibility: Shown
}

public struct ShownMergeHeader: Equatable, Sendable {
    public var title: Shown
    public var tone: MergeTone
    public var detail: Shown
    public var canResume: Bool
    public var main: Shown
    public var batch: Shown
    public var strategy: Shown
    public var mainCheck: Shown
    public var hasMainCheck: Bool
    public var held: Shown?
    public var unfinishedBatch: Shown?
}

/// `ReleaseRow` as drawn (Plan G6). `id` and `releaseRef` are action values (select, roll back), never drawn.
public struct ShownReleaseRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var releaseRef: String
    public var ref: Shown
    public var version: Shown
    public var statusTitle: Shown
    public var status: ReleaseStatus
    public var commit: Shown
    public var urlHost: Shown
    public var smoke: Shown
    public var smokeTone: CheckTone
    public var proposer: Shown
    public var when: Shown
    public var rollbackTitle: Shown?
    public var canRollBack: Bool
    public var rollbackDisplay: Shown
    /// Ruling FW-B6-4: the engine-parsed https deploy URL; nil in a ref body, or when it holds a value.
    public var openURL: URL?
    public var openText: Shown?
    /// `Roll back <version>?`, composed whole and gated.
    public var rollbackAlertTitle: Shown
    /// The alert's message, composed whole (with the rollback plan) and gated.
    public var rollbackAlertMessage: Shown
}

/// `GrantRow` as drawn (Plan G5): its cells gated; the number and the active flag are the engine's.
public struct ShownGrantRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var number: Int
    public var ref: Shown
    public var kind: Shown
    public var value: Shown
    public var scopeText: Shown
    public var expiresText: Shown
    public var approvedBy: Shown
    public var uses: Shown
    public var lastUsed: Shown
    public var isActive: Bool
}

/// `SmokeRow` as drawn (Plan G3).
public struct ShownSmokeRow: Equatable, Sendable {
    public var method: Shown
    public var path: Shown
    /// The HTTP status, or "—" (engine-written), as drawn.
    public var statusTitle: Shown
    public var millis: Int
    public var ok: Bool
    public var error: Shown?
}

/// `OpenAPIOperation` as drawn (Plan G3).
public struct ShownOpenAPIOperation: Equatable, Sendable {
    public var method: Shown
    public var path: Shown
    public var summary: Shown?
}
