import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Plan S step 0 fix round 1 (MUST 4): the engine's destructive git (`reset --hard`, `clean`, `checkout --force`) runs on a path
/// the database gave (`company.workspacePath`) or the engine derived (its merge tree). Before any of them, the place is
/// checked here and refused (`GitError`, fail closed) when it could be a source tree.
extension GitWorkspace {
    /// Why `path` may not be cleaned as a company workspace root, or nil. It must be a real folder strictly below its parent
    /// (the workspaces folder; the database records `<workspaces>/<slug>`), neither `/` nor the owner's home nor its parent by
    /// device and inode; its `.git` a real directory; its repository Brahma's own (`SourceTree.isBrahmaManaged`: the source
    /// checkout `~/brahma` is not); and its parent no source tree (`SourceTreeGuard.refusal`). With `workspaces` (the engine's
    /// `BRAHMA_WORKSPACES`, when the store knows it) the parent must be that very folder by device and inode, which refuses the
    /// workspaces folder itself and any place elsewhere on disk.
    static func companyRootRefusal(_ path: String, workspaces: URL? = nil, home: String = SourceTree.userHome) -> String? {
        let given = URL(fileURLWithPath: path).standardizedFileURL.path
        guard PathBytes.isAbsolute(given) else { return "\(GitWorkspace.shown(given)) is not an absolute path" }
        let real = SourceTree.resolve(given)
        let parent = (real as NSString).deletingLastPathComponent
        guard !PathBytes.equal(real, "/"), !parent.isEmpty, !PathBytes.equal(parent, real) else { return "\(GitWorkspace.shown(real)) is not below a workspaces folder" }
        func identity(_ p: String) -> (UInt64, UInt64)? {
            var st = stat()
            guard stat(p, &st) == 0 else { return nil }
            return (UInt64(truncatingIfNeeded: st.st_dev), UInt64(truncatingIfNeeded: st.st_ino))
        }
        guard let me = identity(real) else { return "\(GitWorkspace.shown(real)) is not there" }
        if let workspaces {
            guard let ws = identity(workspaces.path), let up = identity(parent), up == ws else {
                return "\(GitWorkspace.shown(real)) is not a folder of the workspaces folder \(GitWorkspace.shown(workspaces.path))"
            }
        }
        for other in ["/", home, parent] {
            if let id = identity(other), id == me { return "\(GitWorkspace.shown(real)) is \(other == parent ? "its own workspaces folder" : other)" }
        }
        guard SandboxPath.kind(real + "/.git") == .directory else {
            return "\(GitWorkspace.shown(real))/.git is not a real directory"
        }
        guard SourceTree.isBrahmaManaged(real) else {
            return "\(GitWorkspace.shown(real)) is not a Brahma company repository (its info/exclude does not list .brahma/)"
        }
        if let why = SourceTreeGuard.refusal(root: URL(fileURLWithPath: parent, isDirectory: true), what: "its workspaces folder",
                                             variable: "BRAHMA_WORKSPACES", home: home) {
            return why
        }
        return nil
    }

    /// Throws unless this workspace's root may be reset and cleaned (`companyRootRefusal`).
    func requireCompanyRoot(command: String) throws {
        if let why = Self.companyRootRefusal(root.path, workspaces: workspacesRoot) {
            throw GitError.failed(command: command, status: -1, stderr: "refusing to \(command): \(why)")
        }
    }

    /// Throws unless the engine's merge tree may be checked out by force and cleaned: it is no checkout of its own and lies in
    /// no source tree (`SourceTree.removalRefusal`), and it is strictly below the merge directory's parent.
    func requireEngineMergeTree(command: String) throws {
        // Re-review minor 1: the tree that is checked out by force and cleaned is `mergeWorktreePath` (`<merge>-wt`).
        let tree = SourceTree.resolve(mergeWorktreePath.standardizedFileURL.path)
        let parent = (tree as NSString).deletingLastPathComponent
        var why: String?
        if PathBytes.equal(tree, "/") || PathBytes.equal(parent, tree) || parent.isEmpty { why = "\(tree) is not below a folder of the engine" }
        else if SourceTree.isCheckout(tree) { why = "\(tree) is a git checkout" }
        else {
            for dir in SourceTree.ancestors(of: tree) where SourceTree.isCheckout(dir) {
                if !SourceTree.isBrahmaManaged(dir) { why = "\(tree) lies inside the git checkout \(dir)" }
                break
            }
        }
        if let why { throw GitError.failed(command: command, status: -1, stderr: "refusing to \(command): \(why)") }
    }
}
