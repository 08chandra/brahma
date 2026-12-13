import Foundation

/// Safety audit (after the 2026-12-12 repo loss): a recursive delete in the app model removes only what is strictly below its
/// expected root. Never the root itself, never a sibling that merely shares the root's path as a prefix, never a `..` escape,
/// and never anything reached through a link on the way down (the last component may be a link: removing it removes the link).
enum ContainedRemoval {
    /// A root this shallow (`/`, `/Users`, `/private`) is never a removal root.
    static let minimumRootDepth = 3

    /// `target` is strictly below `root`, by its standardized components (lexically: `.` and `..` resolved) and with every
    /// directory between `root` and `target`'s last component a real directory (no link followed on the way down).
    static func isStrictlyBelow(_ target: URL, root: URL) -> Bool {
        let r = root.standardizedFileURL.pathComponents, t = target.standardizedFileURL.pathComponents
        guard r.count >= minimumRootDepth, t.count > r.count, Array(t.prefix(r.count)) == r else { return false }
        let rest = t.dropFirst(r.count)
        guard rest.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { return false }
        // Every directory from the root down to the target's parent: a real directory, not a link.
        var walk = root.standardizedFileURL, dirs = [walk]
        for part in rest.dropLast() { walk = walk.appending(path: part); dirs.append(walk) }
        for dir in dirs {
            var st = stat()
            guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        return true
    }

    /// Removes `target` (a file, a link or a whole tree) only when it is strictly below `root`; true when it was removed.
    @discardableResult
    static func removeTree(_ target: URL, below root: URL) -> Bool {
        guard isStrictlyBelow(target, root: root) else { return false }
        return (try? FileManager.default.removeItem(at: target.standardizedFileURL)) != nil
    }
}
