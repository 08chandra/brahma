import Foundation
import GRDB
import BrahmaSafety

/// Ruling S15-R6: a company's workspace path is stored real. The owner's workspaces root (`BRAHMA_WORKSPACES`, or the app's
/// default) may sit behind the owner's own link; it is canonicalised (realpath) only where the owner configures it: when a
/// company is created and when the engine reads its config at start (`BrahmaPaths.ownerCanonical`). The slug is appended
/// after, and the leaf is never resolved. Nothing canonicalises at turn time or as a fallback when a descriptor walk
/// refuses (`EngineFiles.openRealPath` is unchanged), so a link put on the way later still refuses. Rows stored through a
/// link before this ruling are reported by `brahma doctor` and fixed only by the owner's `brahma workspaces repair-paths`.
extension Store {
    /// The realpath of an existing workspaces root.
    public static func canonicalWorkspacesRoot(_ root: URL) throws -> URL {
        guard let real = SandboxPath.canonical(root.path) else {
            throw WorkError.invalid("the workspaces folder \(root.path) cannot be resolved")
        }
        return URL(fileURLWithPath: real, isDirectory: true)
    }

    /// A company's workspace `dir` (canonical root + slug) may not overlap the data home or another company's workspace,
    /// compared by spelling (each as given and resolved) and by identity (device and inode).
    static func checkWorkspacePlacement(_ dir: String, others: [String], dataHome: URL?) throws {
        let home = dataHome.map { [$0] } ?? []
        let workspaces = others.map { URL(fileURLWithPath: $0, isDirectory: true) }
        for root in home + workspaces {
            let spellings = [root.path, SandboxPath.resolve(root.path)]
            guard spellings.contains(where: { SandboxPath.overlaps(dir, $0) }) else { continue }
            throw WorkError.invalid(placementRefusal(dir, root, isHome: home.contains(root)))
        }
        if let hit = SandboxPath.IdentityRoots(home).overlapping(dir) {
            throw WorkError.invalid(placementRefusal(dir, URL(fileURLWithPath: hit), isHome: true))
        }
        if let hit = SandboxPath.IdentityRoots(workspaces).overlapping(dir) {
            throw WorkError.invalid(placementRefusal(dir, URL(fileURLWithPath: hit), isHome: false))
        }
    }

    private static func placementRefusal(_ dir: String, _ root: URL, isHome: Bool) -> String {
        "the workspace \(dir) would overlap \(isHome ? "the data home" : "another company's workspace") (\(root.path)); "
            + "choose another workspaces folder"
    }

    /// A stored workspace path whose parent goes through a link, and the path it names (the parent canonical, the leaf as
    /// stored).
    public struct WorkspacePathRepair: Equatable, Sendable {
        public let companyId: String
        public let slug: String
        public let old: String
        public let new: String
    }

    /// The rows `repairWorkspacePaths` would change. Read-only.
    public func workspacePathRepairs() throws -> [WorkspacePathRepair] {
        try companies().compactMap(Self.repair(for:))
    }

    static func repair(for company: Company) -> WorkspacePathRepair? {
        let stored = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        let leaf = stored.lastPathComponent
        guard !leaf.isEmpty, !PathBytes.equal(leaf, "/"), let parent = SandboxPath.canonical(stored.deletingLastPathComponent().path) else { return nil }
        let new = URL(fileURLWithPath: parent, isDirectory: true).appending(path: leaf, directoryHint: .isDirectory).path
        guard new != company.workspacePath else { return nil }
        return WorkspacePathRepair(companyId: company.id, slug: company.slug, old: company.workspacePath, new: new)
    }

    /// The owner's explicit repair (never a migration): every row of `workspacePathRepairs` rewritten to its real path, each
    /// re-checked against the data home and the other workspaces, in one write. Refused in an agent process.
    @discardableResult
    public func repairWorkspacePaths(owner: OwnerPrincipal) throws -> [WorkspacePathRepair] {
        try ProcessRole.refuseInAgentProcess()
        let planned = try workspacePathRepairs()
        guard !planned.isEmpty else { return [] }
        return try writer.write { db in
            var applied: [WorkspacePathRepair] = []
            for fix in planned {
                guard let row = try Company.fetchOne(db, key: fix.companyId), row.workspacePath == fix.old else { continue }
                let others = try String.fetchAll(db, sql: "SELECT workspacePath FROM company WHERE id != ?", arguments: [fix.companyId])
                try Store.checkWorkspacePlacement(fix.new, others: others, dataHome: dataHome)
                try db.execute(sql: "UPDATE company SET workspacePath = ? WHERE id = ?", arguments: [fix.new, fix.companyId])
                applied.append(fix)
            }
            return applied
        }
    }
}
