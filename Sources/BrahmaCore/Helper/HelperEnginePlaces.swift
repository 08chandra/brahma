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
