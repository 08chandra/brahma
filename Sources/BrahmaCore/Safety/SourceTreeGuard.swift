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
/// and data home, so neither may ever be a source tree it does not manage. Refused, never created:
/// - the folder itself, or any folder above it, holds a `.git` (a checkout, or a worktree of one);
/// - the folder holds a `Package.swift`;
/// - a folder right below it holds a `.git` and is not one of Brahma's (a company workspace the database lists, or the
///   engine's own `.brahma…` staging folders).
/// Checked as given and with links resolved, and compared by device and inode, so case and links cannot hide a match.
public enum SourceTreeGuard {
    /// Throws when the workspaces root or the data home is refused. `workspacePaths`: the company workspaces the database lists
    /// (the only checkouts the workspaces root may hold).
    public static func validate(paths: BrahmaPaths, workspacePaths: [String]) throws {
        if let why = refusal(root: paths.workspaces, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", managed: workspacePaths) {
            throw SourceTreeError(reason: why)
        }
        if let why = refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME", managed: []) {
            throw SourceTreeError(reason: why)
        }
    }

    /// Throws when `root` may not be used as the workspaces root (`Store.createCompany`).
    public static func validateWorkspacesRoot(_ root: URL, managed: [String]) throws {
        if let why = refusal(root: root, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", managed: managed) {
            throw SourceTreeError(reason: why)
        }
    }

    /// Why `root` may not be used as `what`, or nil.
    /// `children: false` checks only the folder, what it holds directly (`Package.swift`) and the folders above it (for a
    /// caller that knows no company list, `RepoImport.stage`).
    public static func refusal(root: URL, what: String, variable: String, managed: [String], children: Bool = true) -> String? {
        let given = root.standardizedFileURL.path
        guard !given.isEmpty, given.hasPrefix("/") else {
            return "\(what) \(Store.flat(given, max: 300)) is not an absolute path; set \(variable) to a folder of its own"
        }
        func refuse(_ detail: String) -> String {
            "\(what) \(Store.flat(given, max: 300)) \(detail); Brahma creates and removes folders there, so it must not be a "
                + "source tree: set \(variable) to an empty folder of its own (refusing to use or create it)"
        }
        let resolved = URL(fileURLWithPath: given).resolvingSymlinksInPath().standardizedFileURL.path
        for path in Set([given, resolved]) {
            if exists(path + "/Package.swift") { return refuse("holds a Package.swift") }
            // The folder itself and every folder above it (up to `/`, which is never refused for its own `.git`).
            var dir = path
            while dir != "/" && !dir.isEmpty {
                if exists(dir + "/.git") {
                    return refuse(dir == path ? "is a git checkout" : "lies inside the git checkout \(Store.flat(dir, max: 300))")
                }
                dir = (dir as NSString).deletingLastPathComponent
            }
            // The folders right below it.
            guard children else { continue }
            let managedIds = Set(managed.compactMap(identity))
            guard let names = listing(of: path) else { return refuse("can't be listed") }
            for name in names where !name.hasPrefix(".brahma") {
                let child = path + "/" + name
                guard exists(child + "/.git") else { continue }
                if let id = identity(child), managedIds.contains(id) { continue }
                return refuse("holds the git checkout \(Store.flat(child, max: 300)), which is not a Brahma company workspace")
            }
        }
        return nil
    }

    private struct Identity: Hashable { let dev: UInt64; let ino: UInt64 }

    private static func identity(_ path: String) -> Identity? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Identity(dev: UInt64(truncatingIfNeeded: st.st_dev), ino: UInt64(truncatingIfNeeded: st.st_ino))
    }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0
    }

    /// The names right below `path`: none when nothing is there yet, nil when it is there and can't be listed.
    private static func listing(of path: String) -> [String]? {
        guard exists(path) else { return [] }
        do { return try SandboxPath.entries(path) } catch { return nil }
    }
}

