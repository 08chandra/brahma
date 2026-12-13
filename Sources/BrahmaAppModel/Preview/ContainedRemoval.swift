import Foundation

/// Safety audit (after the 2026-12-12 repo loss): a recursive delete in the app model removes only what is strictly below its
/// expected root. Never the root itself, never a sibling that merely shares the root's path as a prefix, never a `..` escape,
/// and never anything reached through a link on the way down (the last component may be a link: removing it removes the link).
/// G re-review minor: the removal is a descriptor walk. The root is opened `O_NOFOLLOW`; each directory below it is opened
/// relative to its parent's descriptor (`openat`, `O_NOFOLLOW`); every entry is removed against its own directory's
/// descriptor (`unlinkat`), recursing by descriptor. No path is resolved again once the root is open, so a directory
/// swapped for a link mid-walk is refused (or removed as the link it now is), never followed.
enum ContainedRemoval {
    /// A root this shallow (`/`, `/Users`, `/private`) is never a removal root.
    static let minimumRootDepth = 3
    /// A tree deeper than this below the target is left in place (nothing a Plan G copy makes comes close).
    static let maximumDepth = 128

    /// `name` is one path component, by bytes: not empty, not `.` or `..`, no `/` and no NUL.
    static func isComponent(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return !bytes.isEmpty && name != "." && name != ".." && !bytes.contains(UInt8(ascii: "/")) && !bytes.contains(0)
    }

    /// The components of `target` below `root`, lexically (standardized: `.` and `..` resolved), or nil when `target` is not
    /// strictly below `root` or the root is too shallow.
    static func componentsBelow(_ target: URL, root: URL) -> [String]? {
        let r = root.standardizedFileURL.pathComponents, t = target.standardizedFileURL.pathComponents
        guard r.count >= minimumRootDepth, t.count > r.count, Array(t.prefix(r.count)) == r else { return nil }
        let rest = Array(t.dropFirst(r.count))
        guard rest.allSatisfy(isComponent) else { return nil }
        return rest
    }

    /// `target` is strictly below `root`, by its standardized components and with every directory between `root` and
    /// `target`'s last component a real directory (no link followed on the way down), checked by descriptor.
    static func isStrictlyBelow(_ target: URL, root: URL) -> Bool {
        guard let rest = componentsBelow(target, root: root), let parent = openParent(rest, root: root) else { return false }
        close(parent)
        return true
    }

    /// Removes `target` (a file, a link or a whole tree) only when it is strictly below `root`; true when it was removed.
    @discardableResult
    static func removeTree(_ target: URL, below root: URL) -> Bool {
        guard let rest = componentsBelow(target, root: root), let parent = openParent(rest, root: root) else { return false }
        defer { close(parent) }
        return removeEntry(rest[rest.count - 1], in: parent)
    }

    /// Opens the root (`O_NOFOLLOW`) and walks down to the directory holding the last of `rest`, each step relative to the
    /// last descriptor: that directory's descriptor (the caller closes it), or nil when any step is not a real directory.
    private static func openParent(_ rest: [String], root: URL) -> Int32? {
        var dir = open(root.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        for part in rest.dropLast() {
            let next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(dir)
            guard next >= 0 else { return nil }
            dir = next
        }
        return dir
    }

    /// Removes the entry `name` (one component) of the directory open at `dir`: a file or a link is unlinked; a directory is
    /// opened relative to `dir` without following a link, emptied by descriptor, then removed. True when it is gone.
    static func removeEntry(_ name: String, in dir: Int32) -> Bool {
        guard isComponent(name) else { return false }
        return removeEntry(cName: Array(name.utf8CString), in: dir, depth: 0)
    }

    private static func removeEntry(cName: [CChar], in dir: Int32, depth: Int) -> Bool {
        var st = stat()
        guard fstatat(dir, cName, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        guard st.st_mode & S_IFMT == S_IFDIR else { return unlinkat(dir, cName, 0) == 0 }
        guard depth < maximumDepth else { return false }
        let sub = openat(dir, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard sub >= 0 else {
            // Swapped for a link (or something else) since the stat: remove what is there now as a plain entry.
            return errno == ELOOP || errno == ENOTDIR ? unlinkat(dir, cName, 0) == 0 : false
        }
        defer { close(sub) }
        for child in entryNames(sub) { _ = removeEntry(cName: child, in: sub, depth: depth + 1) }
        return unlinkat(dir, cName, AT_REMOVEDIR) == 0
    }

    /// The names in the directory open at `dir` (not `.` or `..`), as the bytes the file system holds (nothing re-encoded),
    /// read from a duplicate of the descriptor (the caller's stays open).
    static func entryNames(_ dir: Int32) -> [[CChar]] {
        let copy = dup(dir)
        guard copy >= 0 else { return [] }
        guard let stream = fdopendir(copy) else { close(copy); return [] }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [[CChar]] = []
        while let entry = readdir(stream) {
            let name: [CChar] = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                let bytes = raw.bindMemory(to: CChar.self)
                let length = Int(entry.pointee.d_namlen)
                return Array(bytes.prefix(length)) + [0]
            }
            if name == [46, 0] || name == [46, 46, 0] { continue }
            names.append(name)
        }
        return names
    }
}
