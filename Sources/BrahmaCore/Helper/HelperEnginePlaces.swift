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
