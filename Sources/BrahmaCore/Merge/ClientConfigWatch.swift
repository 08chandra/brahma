import Foundation
import GRDB

/// Plan O second review item 3 (spec M8, E10): files an MCP client loads from a workspace. A landing that adds or changes
/// `.mcp.json` (any depth) or anything under `.claude/` (any depth) is HELD for the owner: one reserved ask per item and head
/// (`other`, category `prompt-change`, high risk, goal-changing, filed by the engine), and the request waits in the queue
/// while that ask is pending. Approval lets exactly that head land; rejection returns the item to its holder. Auto-merge,
/// autonomy presets and risk tiers never lift it (a reserved category is never preset-approved). `CLAUDE.md` and `AGENTS.md`
/// (any depth) land, with one engine alert per batch. No schema: the ask is the state.
public enum ClientConfigWatch {
    public static let holdCategory = "prompt-change"
    static let subjectPrefix = "config-hold:"

    /// The path as compared: hidden and format characters dropped (bidi, zero-width), NFKC, then folded as a macOS volume folds
    /// names (`PathFold`), so `.Claude/x` is `.claude/x`.
    static func normalized(_ path: String) -> String {
        let kept = path.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            !RefText.isHidden($0.value) && $0.properties.generalCategory != .format && $0.value != 0x00AD && $0.value != 0x180E
        }
        return PathFold.fold(String(String.UnicodeScalarView(kept)))
    }

    /// Names a client loads, compared per path component (normalized).
    static let heldNames: Set<String> = [".claude", ".mcp.json"]
    static let alertNames: Set<String> = ["claude.md", "agents.md", "claude.local.md"]

    static func components(_ raw: String) -> [String] {
        PathBytes.components(normalized(raw))
    }

    /// The paths whose landing is held: any component (the last one too) is `.claude` or `.mcp.json`, at any depth.
    /// So is a path longer than the volume can hold (`PathRules.maxPathBytes`), without folding it.
    public static func heldPaths(_ paths: [String]) -> [String] {
        paths.filter { $0.utf8.count > PathRules.maxPathBytes || !heldNames.isDisjoint(with: components($0)) }
    }

    /// Why a path too long to compare is among `paths`, as a sentence for the owner; "" when none is.
    static func longPathNote(_ paths: [String]) -> String {
        guard paths.contains(where: { $0.utf8.count > PathRules.maxPathBytes }) else { return "" }
        return " A path is longer than \(PathRules.maxPathBytes) bytes, more than a Mac can hold, so Brahma cannot tell whether a client would load it."
    }

    /// The paths that land with an alert: `CLAUDE.md`, `CLAUDE.local.md` and `AGENTS.md` at any depth. (A path too long to fold is held.)
    public static func alertPaths(_ paths: [String]) -> [String] {
        paths.filter { $0.utf8.count <= PathRules.maxPathBytes && components($0).last.map(alertNames.contains) ?? false }
    }

    /// The client-named links a landing from `base` to `head` adds, changes or removes. A listing cut short can miss a link
    /// (re-review S1), so the two trees' link entries are then compared in full; a tree too large to list throws, and the
    /// merge queue sends back only that request (fail closed).
    static func linksToRefuse(git: GitWorkspace, base: String, head: String, changed: ChangeStats,
                              treeLimit: Int = GitWorkspace.linkTreeLimit) throws -> [String] {
        var found = refusedLinks(changed)
        if changed.truncated {
            let before = try git.linkEntries(commit: base, limit: treeLimit), after = try git.linkEntries(commit: head, limit: treeLimit)
            let differing = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
            var stats = ChangeStats(); stats.linkPaths = differing.sorted()
            found = Array(Set(found).union(refusedLinks(stats))).sorted()
        }
        return found
    }

    /// The paths held for the owner's approval: client config files, and (re-review M1 ruling: hold) any submodule pointer
    /// added, bumped or removed, since a `.claude` inside a submodule never shows in the outer listing.
    static func heldForOwner(_ stats: ChangeStats) -> [String] {
        let held = heldPaths(stats.paths)
        return held + stats.gitlinkPaths.filter { !held.contains($0) }
    }

    /// Fix round 1 (B1): the changed symlink or submodule entries named like (or inside) a client file. Such an entry never
    /// lands, approval or not: what it points at could change later without another hold. The request is sent back and the
    /// owner is told.
    public static func refusedLinks(_ stats: ChangeStats) -> [String] {
        stats.linkPaths.filter { $0.utf8.count > PathRules.maxPathBytes || !heldNames.union(alertNames).isDisjoint(with: components($0)) }
    }

    public static func subject(itemId: String, head: String) -> String { subjectPrefix + itemId + "@" + head }

    public enum HoldState: Equatable, Sendable { case none, pending, approved, rejected }
}

extension Store {
    /// The owner's say on landing `head` of `itemId` with client config changes.
    func configHoldState(companyId: String, itemId: String, head: String) throws -> ClientConfigWatch.HoldState {
        try writer.read { db in
            let statuses = try String.fetchAll(db, sql: """
                SELECT status FROM ask WHERE companyId = ? AND kind = 'other' AND requesterId = 'system' AND subjectId = ?
                ORDER BY number DESC
                """, arguments: [companyId, ClientConfigWatch.subject(itemId: itemId, head: head)])
            guard let latest = statuses.first.flatMap(AskStatus.init(rawValue:)) else { return .none }
            switch latest {
            case .approved: return .approved
            case .pendingInternal, .pendingOwner: return .pending
            default: return .rejected
            }
        }
    }

    /// Files the hold ask (once per item and head) and puts the request back `queued` without counting.
    func holdForClientConfig(company: Company, item: WorkItem, request: MergeRequest, paths: [String], now: Date) throws {
        let shown = paths.prefix(5).map { Store.flat($0, max: 120) }.joined(separator: ", ") + (paths.count > 5 ? ", …" : "")
        try writer.write { db in
            let subject = ClientConfigWatch.subject(itemId: item.id, head: request.headCommit)
            let open = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM ask WHERE companyId = ? AND requesterId = 'system' AND subjectId = ? AND status IN ('pendingInternal', 'pendingOwner')
                """, arguments: [company.id, subject]) ?? 0
            if open == 0 {
                _ = try propose(db: db, companyId: company.id, by: .system, kind: .other, risk: .high,
                                category: ClientConfigWatch.holdCategory,
                                title: "Merge of \(item.key) changes files your MCP client may load",
                                summary: "\(item.key) changes \(shown). A client opened in this workspace could load them (servers, hooks, "
                                    + "permissions).\(ClientConfigWatch.longPathNote(paths)) Approve to let exactly this change land; reject to send it back.",
                                payload: nil, document: nil, itemId: item.id, subjectId: subject, supersedes: nil, requestId: nil,
                                decisionClass: .goalChanging, viaOwner: true, now: now)
            }
        }
        try requeueMerge(requestIds: [request.id], countsAsRequeue: false, now: now)
    }

    /// Fix round 1 (B1): the owner sees why a request with a client-file symlink or submodule was sent back.
    func alertRefusedClientLinks(company: Company, item: WorkItem, paths: [String], now: Date) throws {
        let shown = paths.prefix(5).map { Store.flat($0, max: 120) }.joined(separator: ", ") + (paths.count > 5 ? ", …" : "")
        let text = "Sent \(item.key) back: it adds a symlink or submodule where your MCP client loads its config (\(shown)). "
            + "Such an entry never lands, even with your approval." + ClientConfigWatch.longPathNote(paths)
        try writer.write { db in
            try fileEngineAlert(db, company: company, reason: "client-link:\(item.id)", text: text, now: now)
        }
    }

    /// One engine alert per landed batch that changed `CLAUDE.md` or `AGENTS.md`.
    func alertInstructionFiles(company: Company, keys: [String], paths: [String], now: Date) throws {
        guard !paths.isEmpty else { return }
        let shown = paths.prefix(5).map { Store.flat($0, max: 120) }.joined(separator: ", ") + (paths.count > 5 ? ", …" : "")
        let text = "Merged \(keys.count) item(s) that change files your own Claude Code may load: \(shown) (\(keys.joined(separator: ", "))). "
            + "Review before opening the workspace in a client."
        try writer.write { db in
            try fileEngineAlert(db, company: company, reason: "client-instructions:\(UUID().uuidString)", text: text, now: now)
        }
    }

    /// A queued request whose config hold is still pending is not claimed (SQL for `claimMergeBatch` and `hasMergeWork`).
    static let notConfigHeldSQL = """
        NOT EXISTS (SELECT 1 FROM ask WHERE ask.companyId = mergeRequest.companyId AND ask.requesterId = 'system'
            AND ask.subjectId = 'config-hold:' || mergeRequest.itemId || '@' || mergeRequest.headCommit
            AND ask.status IN ('pendingInternal', 'pendingOwner'))
        """
}
