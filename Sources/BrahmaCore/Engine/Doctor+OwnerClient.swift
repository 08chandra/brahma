import Foundation
import GRDB

/// Plan O Task O5 (spec M3, M8): two doctor items, warn-only (they never fail the doctor), printed only when they warn.
extension Doctor {
    /// The empty tree: the base an unreviewed `main` is compared against.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// `owner-client-weak-profile`: a client is paired and a company runs an agent on the Workspace or Full profile.
    public static func ownerClientWeakProfileItem(store: Store) -> DoctorItem? {
        guard let clients = try? store.ownerClients().filter({ $0.revokedAt == nil }), !clients.isEmpty,
              let weak = try? store.weakProfileCompanies(), !weak.isEmpty else { return nil }
        let allowed = (try? store.ownerClientOnWeakProfiles()) == true
        let detail = "\(weak.joined(separator: ", ")) run an agent on the Workspace or Full profile; its shell could start your MCP "
            + "client's server itself. " + (allowed ? "You allowed clients anyway: what they file is marked unauthenticated."
                                                    : "Your client is refused until it runs on Sandboxed (or you allow it).")
        return DoctorItem(name: "owner-client-weak-profile", status: .warn, detail: detail)
    }

    /// `workspace-client-config`: a company's `main` holds `.mcp.json`, `.claude/**`, `CLAUDE.md` or `AGENTS.md` changed since the
    /// owner last acknowledged it (`brahma doctor --ack-client-config <company>`). Read through the engine's git.
    public static func workspaceClientConfigItems(store: Store) -> [DoctorItem] {
        var out: [DoctorItem] = []
        for company in (try? store.companies()) ?? [] {
            let git = GitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true))
            guard let head = company.mainCommit ?? (try? git.revParse("main")) ?? nil else { continue }
            let reviewed = (try? store.clientConfigReviewedCommit(companyId: company.id)) ?? nil
            guard reviewed != head else { continue }
            if let detail = workspaceClientConfigDetail(slug: company.slug, changed: try? git.changeStats(base: reviewed ?? emptyTree, head: head)) {
                out.append(DoctorItem(name: "workspace-client-config", status: .warn, detail: detail))
            }
        }
        return out
    }

    /// The warning for one company, or nil. Fail closed (fix round 1, C8): a change listing that was cut short or could not be
    /// read warns too, since a client file may be in the part not seen.
    static func workspaceClientConfigDetail(slug: String, changed: ChangeStats?) -> String? {
        let ack = "then run brahma doctor --ack-client-config \(slug)"
        guard let changed, !changed.truncated else {
            return "\(slug): main changed more than Brahma could list, so a client file there may be unreviewed; review "
                + ".mcp.json, .claude, CLAUDE.md, CLAUDE.local.md and AGENTS.md, " + ack
        }
        let files = ClientConfigWatch.heldPaths(changed.paths) + ClientConfigWatch.alertPaths(changed.paths)
        guard !files.isEmpty else { return nil }
        let shown = files.prefix(5).map { Store.flat($0, max: 120) }.joined(separator: ", ") + (files.count > 5 ? ", …" : "")
        return "\(slug): main holds \(shown), which a client opened there may load; review them, " + ack
    }
}

extension Store {
    public func clientConfigReviewedCommit(companyId: String) throws -> String? {
        try writer.read { db in
            try String.fetchOne(db, sql: "SELECT reviewedCommit FROM clientConfigReview WHERE companyId = ?", arguments: [companyId])
        }
    }

    /// The owner acknowledges the client config files in `main` as it is now.
    public func acknowledgeClientConfig(companyId: String, commit: String, owner: OwnerPrincipal, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        _ = owner
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO clientConfigReview (companyId, reviewedCommit, reviewedAt) VALUES (?, ?, ?)
                ON CONFLICT(companyId) DO UPDATE SET reviewedCommit = excluded.reviewedCommit, reviewedAt = excluded.reviewedAt
                """, arguments: [companyId, commit, now])
        }
    }
}
