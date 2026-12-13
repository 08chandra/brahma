import Foundation
import BrahmaCore

/// What an item's last check run (and merge) looks like to the owner.
public enum CheckText {
    /// Plan G6: what an item's check label is made from (engine state only).
    struct Inputs: Equatable, Sendable {
        var status: VerificationStatus?
        var flaky = false
        var merging = false
        var hasCheck = true
    }

    /// `label` as an engine `Shown` (the same words; pinned by `ShownRowsTests`).
    static func shown(_ i: Inputs) -> Shown {
        if i.merging { return .engine("Merging") }
        guard let status = i.status else { return i.hasCheck ? .engine("No check run yet") : .engine("No check") }
        switch status {
        case .queued: return .engine("Check queued")
        case .running: return .engine("Checking")
        case .passed: return i.flaky ? .engine("Check passed (flaky)") : .engine("Check passed")
        case .failed: return .engine("Check failed")
        case .timedOut: return .engine("Check timed out")
        case .inconclusive: return .engine("Check inconclusive")
        case .error: return .engine("Check error")
        }
    }

    public static func label(status: VerificationStatus?, flaky: Bool = false, mergeState: MergeState = .none,
                             hasCheck: Bool = true) -> String {
        if mergeState != .none { return "Merging" }
        guard let status else { return hasCheck ? "No check run yet" : "No check" }
        switch status {
        case .queued: return "Check queued"
        case .running: return "Checking"
        case .passed: return flaky ? "Check passed (flaky)" : "Check passed"
        case .failed: return "Check failed"
        case .timedOut: return "Check timed out"
        case .inconclusive: return "Check inconclusive"
        case .error: return "Check error"
        }
    }
}

public enum IntensityText {
    public static func title(_ i: WorkIntensity) -> String {
        switch i {
        case .auto: "Auto"
        case .thorough: "Thorough"
        case .ultra: "Ultra"
        }
    }

    /// The note shown when an agent-authored tier L or P0/P1 item has not been confirmed by a manager or the owner.
    public static let unconfirmedNote = "unconfirmed: runs as M until a manager confirms"
}

/// One line of the backlog, board or a picker, raw (Plan G6, spec §6.5: internal; a view draws `ShownItemRow`).
struct ItemRow: Equatable, Identifiable, Sendable {
    var id: String
    var key: String
    var title: String
    var type: String
    var depth: Int
    var status: WorkItemStatus
    var statusTitle: String
    var priority: Int
    var priorityLabel: String
    var tier: String
    var assignee: String?
    var reviewer: String?
    var team: String?
    var sprintName: String?
    var checkLabel: String
    /// "Thorough" or "Ultra"; nil for Auto.
    var intensityChip: String?
    var intensity: WorkIntensity
    /// Nil when the spec was set or confirmed by someone the engine trusts; else the note that tier L / P0 run as M.
    var unconfirmedNote: String?
    var reviewFlags: [String]
    var blockedReason: String?
    var hasChildren: Bool
    /// Plan G6: the engine's inputs of the drawn engine words (`ShownRows.item` draws them as `Shown.engine`).
    var effortTier: EffortTier = .m
    var check: CheckText.Inputs = CheckText.Inputs()
    var specConfirmed: Bool = true
    /// Task 10 fix round 1 (X8-51): the item is outside content (`WorkItem.untrustedMarker`: an untrusted import, or written
    /// by a session that read outside content) — the row carries the EXTERNAL chip.
    var external: Bool = false

    /// X8-51: the narrow row's EXTERNAL icon says this (tooltip and accessibility label); the wide row draws the text chip.
    /// Plan G: drawn as `EngineLabels.externalHelp` (the same literal).
    static let externalHelp = "External: imported from outside, untrusted"
}

enum ItemRows {
    /// Priority first (0 is most urgent), then creation order.
    private static func before(_ a: WorkItem, _ b: WorkItem) -> Bool {
        a.priority != b.priority ? a.priority < b.priority : a.number < b.number
    }

    static func row(_ item: WorkItem, depth: Int = 0, handles: [String: String], run: VerificationRun?,
                    sprints: [String: String] = [:], hasChildren: Bool = false) -> ItemRow {
        var note: String?
        if item.specConfirmedBy == nil, item.tier == .l || item.priority < 2 { note = IntensityText.unconfirmedNote }
        return ItemRow(
            id: item.id, key: item.key, title: item.title, type: item.type.rawValue, depth: depth, status: item.status,
            statusTitle: item.status.title, priority: item.priority, priorityLabel: "P\(item.priority)", tier: item.tier.label,
            assignee: item.ownerId.map { handles[$0] ?? $0 }, reviewer: item.reviewerId.map { handles[$0] ?? $0 },
            team: item.team, sprintName: item.sprintId.flatMap { sprints[$0] },
            checkLabel: CheckText.label(status: run?.status, flaky: run?.flaky ?? false, mergeState: item.mergeState,
                                        hasCheck: item.checkSpec != nil),
            intensityChip: item.intensity == .auto ? nil : IntensityText.title(item.intensity)
                + (item.specConfirmedBy == nil ? " (unconfirmed)" : ""),
            intensity: item.intensity, unconfirmedNote: note, reviewFlags: item.reviewFlags, blockedReason: item.blockedReason,
            hasChildren: hasChildren, effortTier: item.tier,
            check: CheckText.Inputs(status: run?.status, flaky: run?.flaky ?? false, merging: item.mergeState != .none,
                                    hasCheck: item.checkSpec != nil),
            specConfirmed: item.specConfirmedBy != nil, external: item.untrustedMarker != nil)
    }

    /// The backlog as a tree: a parent, then its children, each level by priority and creation. Done items are left out unless
    /// asked for; an item whose parent is not shown becomes a root.
    static func backlog(items: [WorkItem], handles: [String: String], runs: [String: VerificationRun] = [:],
                        sprints: [Sprint] = [], includeDone: Bool = false) -> [ItemRow] {
        let shown = items.filter { includeDone || $0.status != .done }
        let ids = Set(shown.map(\.id))
        var children: [String: [WorkItem]] = [:]
        var roots: [WorkItem] = []
        for item in shown {
            if let p = item.parentId, ids.contains(p), p != item.id { children[p, default: []].append(item) } else { roots.append(item) }
        }
        let names = Dictionary(sprints.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var out: [ItemRow] = []
        var visited = Set<String>()
        func walk(_ item: WorkItem, _ depth: Int) {
            guard visited.insert(item.id).inserted else { return }
            let kids = (children[item.id] ?? []).sorted(by: before)
            out.append(row(item, depth: depth, handles: handles, run: runs[item.id], sprints: names, hasChildren: !kids.isEmpty))
            for k in kids { walk(k, depth + 1) }
        }
        for r in roots.sorted(by: before) { walk(r, 0) }
        return out
    }
}

/// A board column, raw (Plan G6: internal; a view draws `ShownBoardColumn`).
struct BoardColumn: Equatable, Identifiable, Sendable {
    var status: WorkItemStatus
    var title: String
    var rows: [ItemRow]
    var id: WorkItemStatus { status }
}

enum BoardColumns {
    public static let order: [WorkItemStatus] = [.backlog, .ready, .inProgress, .inReview, .blocked, .done]
    /// The Done column shows the newest this many.
    public static let doneLimit = 30

    /// One column per status in `order`. With `sprintId` only that sprint's items are shown.
    static func make(items: [WorkItem], handles: [String: String], runs: [String: VerificationRun] = [:],
                     sprints: [Sprint] = [], sprintId: String? = nil) -> [BoardColumn] {
        let names = Dictionary(sprints.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let scoped = sprintId == nil ? items : items.filter { $0.sprintId == sprintId }
        return order.map { status in
            var picked = scoped.filter { $0.status == status }
            if status == .done {
                picked.sort { ($0.doneAt ?? $0.updatedAt) > ($1.doneAt ?? $1.updatedAt) }
                picked = Array(picked.prefix(doneLimit))
            } else {
                picked.sort { $0.priority != $1.priority ? $0.priority < $1.priority : $0.number < $1.number }
            }
            let rows = picked.map { ItemRows.row($0, handles: handles, run: runs[$0.id], sprints: names) }
            return BoardColumn(status: status, title: status.title, rows: rows)
        }
    }
}

public enum SprintText {
    public static func statusTitle(_ s: SprintStatus) -> String {
        switch s {
        case .pendingApproval: "awaiting approval"
        case .active: "active"
        case .review: "in review"
        case .closed: "closed"
        case .rejected: "rejected"
        }
    }

    /// "Sprint 3 · core · active · 5/9 done".
    public static func line(_ sprint: Sprint, items: [WorkItem]) -> String {
        let mine = items.filter { $0.sprintId == sprint.id }
        let done = mine.filter { $0.status == .done }.count
        return "\(sprint.name) · \(sprint.scopeLabel) · \(statusTitle(sprint.status)) · \(done)/\(mine.count) done"
    }
}

public enum HoldText {
    public static func banner(_ hold: EngineHold) -> String {
        switch hold.reason {
        case .network: "Offline — Brahma paused all agents and will resume when the connection returns."
        case .account: "Claude Code is logged out or the plan changed. Log in with claude in Terminal, then press Retry."
        case .cli: "Claude Code changed (\(hold.detail)). Brahma is checking it before scheduling again."
        case .disk: "Disk space is low (\(hold.detail)). Brahma resumes at 6 GB free."
        }
    }

    /// G10–G12a fix round 1 (MUST 1): the banner as drawn. The engine's sentences are `Shown.engine`; one with a detail is
    /// gated through `gate` and, when the gate can't pass it (values unread, or it holds one), drawn without the detail.
    public static func shownBanner(_ hold: EngineHold, gate: DisplayGate) -> Shown {
        switch hold.reason {
        case .network: .engine("Offline — Brahma paused all agents and will resume when the connection returns.")
        case .account: .engine("Claude Code is logged out or the plan changed. Log in with claude in Terminal, then press Retry.")
        case .cli, .disk:
            gate.isRead && !gate.holds(banner(hold)) ? gate.show(banner(hold))
                : hold.reason == .cli ? .engine("Claude Code changed. Brahma is checking it before scheduling again.")
                : .engine("Disk space is low. Brahma resumes at 6 GB free.")
        }
    }

    /// Only an account or CLI hold has something to retry.
    public static func canRetry(_ hold: EngineHold) -> Bool { hold.reason == .account || hold.reason == .cli }
}

public enum OrgErrorText {
    public static func message(_ error: Error) -> String {
        guard let e = error as? OrgError else {
            if let w = error as? WorkError { return w.message }
            if case StoreError.notFound = error { return "That agent no longer exists." }
            return "\(error)"
        }
        switch e {
        case .cycle: return "That would make a reporting loop: a manager cannot report to someone below them."
        case .tooManyReports(let manager, let count):
            return "@\(manager) would have \(count) direct reports; the limit is \(OrgGenerator.maxReports)."
        case .managerKilled: return "That manager has left the company."
        case .countOutOfRange: return "Agents must be 0 (add them later) or 5–500"
        case .unknownPack: return "That industry pack isn't installed."
        case .invalidPlan(let issues): return issues.map(\.message).joined(separator: "; ")
        }
    }
}

/// The status changes the owner can make by hand. `inReview` and `done` are written only by the engine, and a blocked item
/// goes back to `inProgress` only while its holder has the lease, so neither is ever offered here.
public enum OwnerMoves {
    public static func targets(from status: WorkItemStatus) -> [WorkItemStatus] {
        switch status {
        case .backlog: [.ready, .blocked]
        case .ready: [.backlog, .blocked]
        case .inProgress: [.ready, .blocked]
        case .inReview: [.blocked]
        case .blocked: [.ready]
        case .done: [.ready]
        }
    }

    public static func allows(from: WorkItemStatus, to: WorkItemStatus) -> Bool { targets(from: from).contains(to) }
}
