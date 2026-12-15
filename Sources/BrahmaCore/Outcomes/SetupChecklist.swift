import Foundation
import GRDB

/// Plan O Task O15 (spec §6.7, decision 9): the setup checklist. Six stages, each **derived** from the store on every read
/// (no table of stage states): done or not by the §6.7 table, the first not done is `next`, a later stage already done shows
/// done, and a later stage waiting on the owner says so. Only the card's dismissal and its "complete since" stamp are stored
/// (`setupDismissal`).
public enum SetupStageID: String, Codable, CaseIterable, Sendable {
    case goal, repo, team, firstCheck, firstPreview, firstDeploy

    public var title: String {
        switch self {
        case .goal: "Goal"
        case .repo: "Repo"
        case .team: "Team"
        case .firstCheck: "First check"
        case .firstPreview: "First preview"
        case .firstDeploy: "First deploy"
        }
    }
}

/// Whose move a stage is.
public enum SetupActor: String, Codable, Sendable {
    case you, agents, yourApproval

    public var label: String {
        switch self {
        case .you: "You"
        case .agents: "Agents"
        case .yourApproval: "Needs your approval"
        }
    }
}

public enum SetupState: Equatable, Codable, Sendable {
    case done, next, later
    /// A later stage that is waiting on the owner (the reason names the ask).
    case waiting(String)

    /// The CLI's tag.
    public var tag: String {
        switch self {
        case .done: "done"
        case .next: "next"
        case .waiting: "wait"
        case .later: "later"
        }
    }
}

/// Where a stage's action goes (the app maps it to its own target).
public enum SetupAction: Equatable, Codable, Sendable {
    case settings, releases, agents, backlog, preview
    /// The ask, by its ref (`A-<n>`).
    case ask(String)
}

public struct SetupStage: Equatable, Codable, Sendable {
    public var id: SetupStageID
    public var actor: SetupActor
    public var state: SetupState
    /// Engine words; may name an ask (`A-<n>`) or a release (`R-<n>`).
    public var detail: String
    public var action: SetupAction?
    public var title: String { id.title }
    public var isDone: Bool { state == .done }
}

/// What the app's card shows.
public struct SetupCard: Equatable, Sendable {
    public enum Visibility: Equatable, Sendable { case full, completeLine, hidden }
    public var stages: [SetupStage]
    public var visibility: Visibility
    public var dismissed: Bool
}

public enum SetupChecklist {
    /// How long the "Setup complete" line stays before the card hides itself.
    public static let completeShownFor: TimeInterval = 7 * 86_400

    public static func derive(store: Store, companyId: String) throws -> [SetupStage] {
        try store.writer.read { db in try derive(db, companyId: companyId) }
    }

    /// The six stages, in order. Each `raw` stage says whether it is done and, if not, whose move it is.
    static func derive(_ db: Database, companyId: String) throws -> [SetupStage] {
        guard let company = try Company.fetchOne(db, key: companyId) else { throw WorkError.notFound("no such company") }
        func pending(_ kinds: [AskKind], ownerOnly: Bool = false) throws -> Ask? {
            let statuses = ownerOnly ? [AskStatus.pendingOwner] : [.pendingOwner, .pendingInternal]
            return try Ask.filter(Column("companyId") == companyId && kinds.map(\.rawValue).contains(Column("kind"))
                                  && statuses.map(\.rawValue).contains(Column("status")))
                .order(Column("number")).fetchOne(db)
        }
        func waitingOn(_ ask: Ask) -> (SetupActor, String, SetupAction?) {
            ask.status == .pendingOwner
                ? (.yourApproval, "Approve \(ask.ref) (\(ask.kind.title))", .ask(ask.ref))
                : (.agents, "\(ask.ref) (\(ask.kind.title)) is with an internal approver", .ask(ask.ref))
        }
        func exists(_ sql: String) throws -> Bool { try Row.fetchOne(db, sql: sql + " LIMIT 1", arguments: [companyId]) != nil }

        var raw: [(id: SetupStageID, done: Bool, actor: SetupActor, detail: String, action: SetupAction?, ownerAsk: Ask?)] = []

        // Goal: the goal written and the PRD approved (a small company needs only the goal).
        let goalSet = !company.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let small = try Store.companyIsSmall(db, companyId: companyId)
        let prdApproved = try Store.hasApproved(db: db, companyId: companyId, kind: .prd)
        if goalSet && (small || prdApproved) {
            raw.append((.goal, true, .you, small ? "Goal set" : "Goal set and the PRD approved", nil, nil))
        } else if !goalSet {
            raw.append((.goal, false, .you, "Write the company's goal", .settings, nil))
        } else if let prd = try pending([.prd]) {
            let (actor, detail, action) = waitingOn(prd)
            raw.append((.goal, false, actor, detail, action, prd.status == .pendingOwner ? prd : nil))
        } else {
            raw.append((.goal, false, .agents, "The agents write the PRD", nil, nil))
        }

        // Repo: main has a commit.
        if company.mainCommit != nil {
            raw.append((.repo, true, .agents, "Main has its first commit", nil, nil))
        } else {
            raw.append((.repo, false, .agents, "The agents make the first commit", .releases, nil))
        }

        // Team: at least one live agent and no staffing ask open.
        let live = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM agent WHERE companyId = ? AND state != 'killed'", arguments: [companyId]) ?? 0
        if let staffing = try pending([.staffing]) {
            let (actor, detail, action) = waitingOn(staffing)
            raw.append((.team, false, actor, detail, action, staffing.status == .pendingOwner ? staffing : nil))
        } else if live == 0 {
            raw.append((.team, false, .you, "Hire the first agent", .agents, nil))
        } else {
            raw.append((.team, true, .agents, live == 1 ? "1 agent" : "\(live) agents", nil, nil))
        }

        // First check: the main check passed, or a passed verification of a merged item.
        let checked = try exists("SELECT 1 FROM mainSmokeRun WHERE companyId = ? AND status = 'passed'")
            || exists("""
                SELECT 1 FROM verificationRun v WHERE v.companyId = ?1 AND v.status = 'passed'
                AND EXISTS (SELECT 1 FROM workItemEvent e WHERE e.itemId = v.itemId AND e.kind = 'merged')
                """)
        if checked {
            raw.append((.firstCheck, true, .agents, "A check passed", nil, nil))
        } else if let blocker = try pending([.staffing, .role], ownerOnly: true) {
            let (actor, detail, action) = waitingOn(blocker)
            raw.append((.firstCheck, false, actor, detail, action, blocker))
        } else {
            raw.append((.firstCheck, false, .agents, "An agent sets the check", .backlog, nil))
        }

        // First preview: a surface that ever ran. O19 final review: read from the evidence a run left, not only the `everRan`
        // flag (the upgrade sets it 0 on every surface, and one running since then never set it): the flag, a state that is
        // running or ran now, or the runner's own line for a surface of the company (`Preview <name> running at …`, a CLI
        // surface's `Preview <name> ran at …`; a name is a validated token, so another line can't spell one).
        let ran = try exists("""
            SELECT 1 FROM previewSurface s WHERE s.companyId = ?1 AND (s.everRan = 1
              OR EXISTS (SELECT 1 FROM previewState st WHERE st.surfaceId = s.id AND st.status IN ('running', 'ran'))
              OR EXISTS (SELECT 1 FROM activityEvent e WHERE e.companyId = ?1 AND e.kind = 'preview'
                         AND (substr(e.text, 1, length('Preview ' || s.name || ' running at ')) = 'Preview ' || s.name || ' running at '
                              OR substr(e.text, 1, length('Preview ' || s.name || ' ran at ')) = 'Preview ' || s.name || ' ran at ')))
            """)
        if ran {
            raw.append((.firstPreview, true, .agents, "A preview ran", nil, nil))
        } else {
            raw.append((.firstPreview, false, .agents, "An agent sets up the preview", .preview, nil))
        }

        // First deploy: a deployed release.
        if let n = try Int.fetchOne(db, sql: "SELECT MIN(number) FROM release WHERE companyId = ? AND status = 'deployed'",
                                    arguments: [companyId]) {
            raw.append((.firstDeploy, true, .you, "R-\(n) deployed", nil, nil))
        } else if let deploy = try pending([.deploy]) {
            let (actor, detail, action) = waitingOn(deploy)
            raw.append((.firstDeploy, false, actor, detail, action, deploy.status == .pendingOwner ? deploy : nil))
        } else {
            raw.append((.firstDeploy, false, .you, "Set up hosting, then approve a deploy", .releases, nil))
        }

        var seenNext = false
        return raw.map { r in
            let state: SetupState
            if r.done { state = .done }
            else if !seenNext { seenNext = true; state = .next }
            else if let ask = r.ownerAsk { state = .waiting("\(ask.ref) needs your approval") }
            else { state = .later }
            return SetupStage(id: r.id, actor: r.actor, state: state, detail: r.detail, action: r.action)
        }
    }

    /// `brahma setup`'s six lines: `[tag]  <Stage>  <actor>  <detail>`, the first three columns padded.
    public static func lines(_ stages: [SetupStage]) -> [String] {
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + "  " : s + String(repeating: " ", count: n - s.count + 2) }
        return stages.map { s in
            pad("[\(s.state.tag)]", 7) + pad(s.title, 13) + pad(s.actor.label, 19) + s.detail
        }
    }
}

extension Store {
    /// The card as the app shows it: hidden once dismissed; when every stage is done, one "Setup complete" line for
    /// `SetupChecklist.completeShownFor`, then hidden. The first read with every stage done stamps `completedAt`; a read
    /// with one undone again clears it (the card comes back).
    public func setupCard(companyId: String, now: Date = Store.now()) throws -> SetupCard {
        // Round 2: a read; the write happens only when the stamp changes (the first complete read, or undone after it).
        func read(_ db: Database) throws -> (stages: [SetupStage], dismissed: Bool, completedAt: Date?) {
            let stages = try SetupChecklist.derive(db, companyId: companyId)
            let row = try Row.fetchOne(db, sql: "SELECT dismissedAt, completedAt FROM setupDismissal WHERE companyId = ?", arguments: [companyId])
            return (stages, (row?["dismissedAt"] as Date?) != nil, row?["completedAt"])
        }
        func stale(_ r: (stages: [SetupStage], dismissed: Bool, completedAt: Date?)) -> Bool {
            r.stages.allSatisfy(\.isDone) != (r.completedAt != nil)
        }
        var r = try writer.read(read)
        if stale(r) {
            r = try writer.write { db in
                var r = try read(db)
                guard stale(r) else { return r }
                if r.stages.allSatisfy(\.isDone) {
                    r.completedAt = now
                    try db.execute(sql: """
                        INSERT INTO setupDismissal (companyId, completedAt) VALUES (?, ?)
                        ON CONFLICT(companyId) DO UPDATE SET completedAt = excluded.completedAt
                        """, arguments: [companyId, now])
                } else {
                    r.completedAt = nil
                    try db.execute(sql: "UPDATE setupDismissal SET completedAt = NULL WHERE companyId = ?", arguments: [companyId])
                }
                return r
            }
        }
        let visibility: SetupCard.Visibility
        if r.dismissed { visibility = .hidden }
        else if let completedAt = r.completedAt {
            visibility = now.timeIntervalSince(completedAt) < SetupChecklist.completeShownFor ? .completeLine : .hidden
        } else { visibility = .full }
        return SetupCard(stages: r.stages, visibility: visibility, dismissed: r.dismissed)
    }

    /// The owner hides the card (Settings → "Show setup checklist" or `brahma setup --restore` brings it back).
    public func dismissSetup(companyId: String, now: Date = Store.now(), owner: OwnerPrincipal) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            guard try Company.fetchOne(db, key: companyId) != nil else { throw WorkError.notFound("no such company") }
            try db.execute(sql: """
                INSERT INTO setupDismissal (companyId, dismissedAt) VALUES (?, ?)
                ON CONFLICT(companyId) DO UPDATE SET dismissedAt = excluded.dismissedAt
                """, arguments: [companyId, now])
        }
    }

    public func restoreSetup(companyId: String, owner: OwnerPrincipal) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            guard try Company.fetchOne(db, key: companyId) != nil else { throw WorkError.notFound("no such company") }
            // Round 2: clearing `completedAt` too means a finished checklist shows its complete line again (the next read
            // stamps it afresh), so "Show setup checklist" shows something even after the line expired.
            try db.execute(sql: "UPDATE setupDismissal SET dismissedAt = NULL, completedAt = NULL WHERE companyId = ?", arguments: [companyId])
        }
    }
}
