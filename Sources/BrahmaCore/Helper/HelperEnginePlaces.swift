import Foundation

// `HelperReach` (the helper reach builder) lives in the kernel since Plan S Task S8 fix round 2 (Ruling S8-R1):
// `BrahmaSafety/Policy/HelperReach.swift`.

extension GitWorkspace {
    /// The repository's git common dir as an engine place of a helper call (Ruling S7-R2; S7 fix re-review m2): made from
    /// the repository record only (this workspace's root, resolved), a real directory `<root>/.git` reached without a link.
    /// A `.git` that is a link or a file (a linked worktree's) is refused.
    public func helperCommonDir() throws -> HelperEnginePlace {
        let resolved = URL(fileURLWithPath: SandboxPath.resolve(root.path), isDirectory: false)
        return HelperEnginePlace(place: try Place.verify(resolved.appending(path: ".git"), kind: .directory, under: resolved))
    }
}

extension Store {
    /// The company's workspace as a helper reach takes it (Ruling S8-R4): minted from the company row (`WHERE id = ?`), the
    /// workspace resolved and verified as a real directory. Nil when there is no such company; a workspace that is not a real
    /// directory throws.
    public func companyWorkspace(id companyId: String) throws -> CompanyWorkspace? {
        guard let company = try company(id: companyId) else { return nil }
        let resolved = URL(fileURLWithPath: SandboxPath.resolve(company.workspacePath), isDirectory: false)
        return CompanyWorkspace(companyId: company.id, place: try Place.verify(resolved, kind: .directory, under: resolved))
    }
}

/// The subjects of a helper call that names no place of theirs (Plan S Task S9: `loopbackHTTP`; S9b-R1: `httpsProbe`), with the reach
/// `HelperReach.of` built for them in their company's workspace (`Store.companyWorkspace`, Ruling S8-R4). A placeless op
/// (`HelperOp.placelessOps`) needs no reach, so the factory only checks that the one given is the set's own. No item is looked up for an agent (`itemKeys` empty): a call made with
/// these subjects names no target, so its reach admits no item place it would need. A company the store does not know gives
/// no reach (the factory then refuses an agent or owner set).
public struct HelperSubjects: Sendable {
    public let principals: PrincipalSet
    public let reach: Reach?

    public static func forPlacelessCall(_ principals: PrincipalSet, store: Store) throws -> HelperSubjects {
        guard let workspace = try store.companyWorkspace(id: principals.companyId) else {
            return HelperSubjects(principals: principals, reach: nil)
        }
        var handles: [String: String] = [:]
        for member in principals.members {
            guard case .agent(let a) = member, let agent = try store.agent(id: a.agentId), agent.companyId == principals.companyId else { continue }
            handles[a.agentId] = agent.name
        }
        let reach = HelperReach.of(principals, workspace: workspace) { agent in
            handles[agent.agentId].map { HelperReach.AgentLayout(handle: $0, itemKeys: []) }
        }
        return HelperSubjects(principals: principals, reach: reach)
    }
}
