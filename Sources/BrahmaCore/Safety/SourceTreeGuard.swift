import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why a workspaces root or a data home is refused: it is, sits inside, or holds a source checkout Brahma does not manage.
public struct SourceTreeError: Error, Equatable, CustomStringConvertible {
    public var reason: String
    public var description: String { reason }
}

/// Plan S step 0 (after the loss of 2026-12-12): Brahma's default workspaces root, `~/Brahma`, is on a case-insensitive volume
/// the same folder as a source checkout at `~/brahma`. The engine creates, cleans and removes folders below its workspaces root
/// and data home, so neither may ever be a source tree. Refused, never created:
/// - the folder itself is a checkout (a `.git`, or a linked worktree's `.git` file), or holds a `Package.swift`;
/// - a folder above it, below the owner's home, is a checkout (fix round 1: the home and the folders above it are never looked
///   at, so a home that is a dotfiles repository does not refuse everything below it; `SourceTree.ancestors`).
/// Checked as given and with links resolved; `.git` is looked up through the volume, so a case variant (`~/Brahma` of
/// `~/brahma`) is the same folder. A checkout right below the workspaces folder that the database does not list is not refused
/// (a fresh database, a reset home, a restore): it is a warning (`warnings`: the doctor and the engine's start log), and
/// `Store.createCompany` never adopts a folder that is already there and not empty.
public enum SourceTreeGuard {
    /// Throws when the workspaces root or the data home is refused.
    public static func validate(paths: BrahmaPaths, workspacePaths: [String], home: String = SourceTree.userHome) throws {
        if let why = refusal(root: paths.workspaces, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", home: home) {
            throw SourceTreeError(reason: why)
        }
        if let why = refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME", home: home) {
            throw SourceTreeError(reason: why)
        }
    }

    /// `validate` without a company list, for the processes that start before (or without) the database: `brahma mcp`,
    /// `owner init`, `backup`/`restore`, the app's store reopen. (The helper needs none: it acts only on the places the
    /// engine names in each request, which the engine checked, and never on the workspaces folder or the data home itself.)
    public static func check(paths: BrahmaPaths) throws { try validate(paths: paths, workspacePaths: []) }

    /// Throws when `root` may not be used as the workspaces root (`Store.createCompany`).
    public static func validateWorkspacesRoot(_ root: URL, home: String = SourceTree.userHome) throws {
        if let why = refusal(root: root, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", home: home) {
            throw SourceTreeError(reason: why)
        }
    }

    /// Why `root` may not be used as `what`, or nil.
    public static func refusal(root: URL, what: String, variable: String, home: String = SourceTree.userHome) -> String? {
        let given = root.standardizedFileURL.path
        guard !given.isEmpty, PathBytes.isAbsolute(given) else {
            return "\(what) \(Store.flat(given, max: 300)) is not an absolute path; set \(variable) to a folder of its own"
        }
        func refuse(_ detail: String) -> String {
            "\(what) \(Store.flat(given, max: 300)) \(detail); Brahma creates and removes folders there, so it must not be a "
                + "source tree: set \(variable) to an empty folder of its own (refusing to use or create it)"
        }
        let resolved = SourceTree.resolve(given)
        for path in Set([given, resolved]) {
            if SourceTree.holdsPackage(path) { return refuse("holds a Package.swift") }
            if SourceTree.isCheckout(path) { return refuse("is a git checkout") }
            for dir in SourceTree.ancestors(of: path, home: home) where SourceTree.isCheckout(dir) {
                return refuse("lies inside the git checkout \(Store.flat(dir, max: 300))")
            }
        }
        return nil
    }

    /// The checkouts right below the workspaces folder that the database does not list (by device and inode), as warning
    /// lines. The engine's own `.brahma…` folders are skipped.
    public static func warnings(workspaces root: URL, managed: [String]) -> [String] {
        let path = SourceTree.resolve(root.standardizedFileURL.path)
        let managedIds = Set(managed.compactMap(identity))
        let names: [String]
        do { names = try SandboxPath.entries(path) } catch { return ["the workspaces folder \(Store.flat(path, max: 300)) can't be listed"] }
        var out: [String] = []
        for name in names where !name.hasPrefix(".brahma") {
            let child = path + "/" + name
            guard SourceTree.isCheckout(child) else { continue }
            if let id = identity(child), managedIds.contains(id) { continue }
            out.append("the workspaces folder holds the git checkout \(Store.flat(child, max: 300)), which no company of this database "
                + "uses; Brahma leaves it alone and will not create a company there (move it out, or set BRAHMA_WORKSPACES apart)")
        }
        return out
    }

    private struct Identity: Hashable { let dev: UInt64; let ino: UInt64 }

    private static func identity(_ path: String) -> Identity? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Identity(dev: UInt64(truncatingIfNeeded: st.st_dev), ino: UInt64(truncatingIfNeeded: st.st_ino))
    }
}
