import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Path resolution and comparison for sandbox scopes. Every path is resolved like realpath(3): links followed (`/tmp`
/// becomes `/private/tmp`), `.` and `..` removed. A path that does not exist (yet) keeps its missing tail, appended to its
/// longest existing resolved parent; a dangling link on the way is followed by its text.
public enum SandboxPath {
    /// `'`, `"`, `\`, every C0 control (NUL, tab, line breaks, ESC …) and DEL: no sandbox profile (SBPL string escapes) or
    /// settings file may carry them. Also `%00`: `URL.path` keeps a NUL percent-encoded.
    public static func isUnsafe(_ path: String) -> Bool {
        path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0 == "'" || $0 == "\"" || $0 == "\\" }
            || path.contains("%00")
    }

    /// The resolved form of an absolute path. A relative or unsafe path is returned unchanged (validation refuses it).
    public static func resolve(_ path: String) -> String {
        guard PathBytes.isAbsolute(path), !isUnsafe(path) else { return path }
        var hops = 0
        return resolve(parts: PathBytes.components(path), hops: &hops)
    }

    private static func resolve(parts: [String], hops: inout Int) -> String {
        let joined = "/" + parts.joined(separator: "/")
        if let real = realpathString(joined) { return real }
        guard let last = parts.last else { return "/" }
        let parent = resolve(parts: Array(parts.dropLast()), hops: &hops)
        switch last {
        case ".": return parent
        case "..": return parentOf(parent)
        default: break
        }
        let candidate = PathBytes.equal(parent, "/") ? "/" + last : parent + "/" + last
        // A dangling link: what it names is where a later write would land.
        if hops < 40, let target = readLink(candidate) {
            hops += 1
            let next = PathBytes.isAbsolute(target) ? target : (PathBytes.equal(parent, "/") ? "/" : parent + "/") + target
            return resolve(parts: PathBytes.components(next), hops: &hops)
        }
        return candidate
    }

    /// Ruling S15-R6: realpath(3) of an existing path (every link followed), nil when it does not exist or cannot be resolved.
    /// Only for an owner-configured folder at registration or at the engine's start (the workspaces root); never a turn-time
    /// fallback.
    public static func canonical(_ path: String) -> String? {
        guard PathBytes.isAbsolute(path), !isUnsafe(path) else { return nil }
        return realpathString(path)
    }

    /// By bytes: a Character search skips a `/` that a combining mark follows.
    private static func parentOf(_ path: String) -> String {
        let bytes = Array(path.utf8)
        guard let slash = bytes.lastIndex(of: PathBytes.slash), !PathBytes.equal(path, "/") else { return "/" }
        return slash == 0 ? "/" : String(decoding: bytes[..<slash], as: UTF8.self)
    }

    private static func realpathString(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    private static func readLink(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFLNK else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = readlink(path, &buffer, buffer.count - 1)
        guard n > 0 else { return nil }
        return String(decoding: buffer[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The first component of `path` below `root` that is a symbolic link (or a `.`/`..` part, or `path` itself when it is
    /// not under `root`); nil when there is none. A missing component ends the walk: what does not exist cannot be a link.
    public static func linkedComponent(_ path: String, under root: String) -> String? {
        guard path != root else { return nil }
        guard let parts = PathBytes.components(of: path, under: root) else { return path }
        var current = root
        for part in parts {
            current += "/" + part
            if part == "." || part == ".." { return current }
            switch kind(current) {
            case .link: return current
            case .missing: return nil
            default: continue
            }
        }
        return nil
    }

    /// Paths compare on Darwin as the default volume compares them (`PathFold`: case-folded, normalization-insensitive): an
    /// overlap that differs only in case or spelling is still one. For comparing only: never opened, and not `path`'s length.
    public static func key(_ path: String) -> String {
        #if canImport(Darwin)
        return PathFold.fold(path)
        #else
        return path
        #endif
    }

    /// `a` is `b` or lies inside it (trailing slashes ignored). A union of two comparisons, so either one finds the overlap:
    /// by UTF-8 bytes, which see a part under `b` that starts with a combining mark (`b/\u{301}x`: a Character `hasPrefix`
    /// misses the fused `/`), and by Characters, which see an NFC and an NFD spelling of one name as equal (`caf\u{E9}` and
    /// `cafe\u{301}` are one APFS path; their bytes differ).
    public static func isInside(_ a: String, _ b: String) -> Bool {
        let a = PathBytes.trimmingTrailingSlashes(key(a)), b = PathBytes.trimmingTrailingSlashes(key(b))
        return PathBytes.isInside(a, b) || a == b || a.hasPrefix(b + "/")
    }

    public static func overlaps(_ a: String, _ b: String) -> Bool { isInside(a, b) || isInside(b, a) }

    /// The parts of `path` below `root` in `path`'s own spelling (`[]` when it is `root`), compared part by part as `key`
    /// compares; nil when `path` is not `root` or below it. What a caller opens comes from here, never from a `key`.
    public static func components(of path: String, under root: String) -> [String]? {
        guard PathBytes.isAbsolute(path), PathBytes.isAbsolute(root) else { return nil }
        let parts = PathBytes.components(path), base = PathBytes.components(root)
        guard parts.count >= base.count, zip(parts, base).allSatisfy({ PathBytes.equal(key($0), key($1)) }) else { return nil }
        return Array(parts[base.count...])
    }

    /// `~` and `~/…` against `userHome`; an absolute path as is; anything else throws `.invalidPath`.
    public static func expand(_ raw: String, userHome: URL) throws -> URL {
        if isUnsafe(raw) { throw SandboxError.unsafePathCharacter(raw) }
        if raw == "~" { return userHome }
        if let rest = PathBytes.dropping(raw, prefix: "~/") { return userHome.appending(path: rest) }
        guard PathBytes.isAbsolute(raw) else { throw SandboxError.invalidPath(raw) }
        return URL(fileURLWithPath: raw, isDirectory: false)
    }

    public enum Kind: Sendable { case missing, directory, file, link, other }

    /// What `lstat` finds at `path`; `.missing` when it fails for any reason (see `judgedKind(_:)`).
    public static func kind(_ path: String) -> Kind { judgedKind(path) ?? .missing }

    /// `kind(_:)` where only `ENOENT` is `.missing`: nil when `lstat` fails for any other reason (`EACCES`, `ENOTDIR`,
    /// `ELOOP`, `ENAMETOOLONG`…), which says nothing about what is there; a caller refuses on nil.
    public static func judgedKind(_ path: String) -> Kind? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT ? .missing : nil }
        switch st.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        case S_IFLNK: return .link
        default: return .other
        }
    }

    // MARK: Aliases and identity

    /// Spellings `realpath` leaves alone that name another place: the Data volume's firmlinked view
    /// (`/System/Volumes/Data/Users/…` is `/Users/…`) and the kernel's alias namespaces. No allowed entry may use one.
    static let aliasPrefixes = ["/System/Volumes", "/.nofollow", "/.resolve", "/.vol"]

    /// The alias prefix `path` is spelled under, if any.
    static func alias(_ path: String) -> String? { aliasPrefixes.first { isInside(path, $0) } }

    /// A file system object: compared by device and inode, two spellings of one directory (a firmlink, an alias namespace)
    /// are the same place.
    public struct Identity: Hashable, Sendable { let dev: UInt64; let ino: UInt64 }

    /// The identity of what `path` names (links followed); nil when it does not exist.
    public static func identity(_ path: String) -> Identity? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Identity(dev: UInt64(truncatingIfNeeded: st.st_dev), ino: UInt64(truncatingIfNeeded: st.st_ino))
    }

    /// The identities of `/` and of every existing prefix of `path`, `path` itself last (the walk stops at a missing part).
    public static func lineage(_ path: String) -> [Identity] {
        var out: [Identity] = identity("/").map { [$0] } ?? []
        var current = ""
        for part in PathBytes.components(path) {
            current += "/" + part
            guard let id = identity(current) else { break }
            out.append(id)
        }
        return out
    }

    /// Roots compared by identity: whatever spelling a path uses, it overlaps a root when it is the root, lies inside it, or
    /// contains it.
    public struct IdentityRoots: Sendable {
        private let roots: [(path: String, id: Identity, lineage: Set<Identity>)]

        /// Each root's lineage is built from its resolved path (a root spelled through a link is the place it names). A root
        /// that does not exist (yet) is kept with the lineage of its existing part, so a path that contains where it would
        /// be still overlaps it.
        private let missing: [(path: String, lineage: Set<Identity>)]

        public init(_ urls: [URL]) {
            var seen: Set<Identity> = []
            var kept: [(path: String, id: Identity, lineage: Set<Identity>)] = []
            var absent: [(path: String, lineage: Set<Identity>)] = []
            for url in urls {
                let resolved = SandboxPath.resolve(url.path)
                if let id = SandboxPath.identity(resolved) {
                    if seen.insert(id).inserted { kept.append((url.path, id, Set(SandboxPath.lineage(resolved)))) }
                } else {
                    absent.append((url.path, Set(SandboxPath.lineage(resolved))))
                }
            }
            roots = kept
            missing = absent
        }

        /// The first root `path` equals, lies inside or contains.
        public func overlapping(_ path: String) -> String? {
            let mine = SandboxPath.lineage(path)
            let inside = Set(mine)
            let id = SandboxPath.identity(path)
            let hit = roots.first { root in
                if inside.contains(root.id) { return true }
                // `path` contains the root only when `path` exists (has an identity) and is in the root's lineage. A path with
                // no identity is missing, and a missing path contains no existing root.
                guard let id else { return false }
                return root.lineage.contains(id)
            }
            if let hit { return hit.path }
            // A missing root: `path` contains it when `path` is an existing ancestor of it.
            return id.flatMap { id in missing.first { $0.lineage.contains(id) }?.path }
        }

        /// The first root `path` equals or contains.
        func containedIn(_ path: String) -> String? {
            guard let id = SandboxPath.identity(path) else { return nil }
            return (roots.first { $0.lineage.contains(id) }?.path) ?? (missing.first { $0.lineage.contains(id) }?.path)
        }
    }

    /// An existing directory reached without a symbolic link or an alias spelling: absolute and safe, it resolves to itself,
    /// and an `lstat` walk from `/` finds a real directory at every part. A read-path grant must stay this. By bytes, not `key`:
    /// `resolve` answers in the volume's own spelling, so any other spelling of the directory is refused.
    public static func isPinnedDirectory(_ path: String) -> Bool {
        guard PathBytes.isAbsolute(path), !isUnsafe(path), alias(path) == nil, PathBytes.equal(resolve(path), path) else { return false }
        var current = ""
        for part in PathBytes.components(path) {
            if part == "." || part == ".." { return false }
            current += "/" + part
            guard kind(current) == .directory else { return false }
        }
        return true
    }

    /// The names in a directory (not following a link at `path`), sorted; empty when it is missing or not a real directory.
    /// Throws when it is a real directory that cannot be listed: the callers deny, refuse or protect per entry, so an
    /// unreadable directory is never taken for an empty one (fail closed, spec §6.7). One that went away meanwhile is missing.
    public static func entries(_ path: String) throws -> [String] {
        guard kind(path) == .directory else { return [] }
        do {
            return try FileManager.default.contentsOfDirectory(atPath: path).sorted()
        } catch {
            if kind(path) != .directory { return [] }
            throw error
        }
    }
}

extension URL {
    /// This path resolved for a sandbox scope (`SandboxPath.resolve`), as a file URL without a directory hint.
    public var resolvedForSandbox: URL { URL(fileURLWithPath: SandboxPath.resolve(path), isDirectory: false) }

}

extension SandboxPath {
    public static func checkAllowed(_ entry: URL, protected: [URL], deniedRoots: [URL]) throws {
        try checkAllowed(entry, protected: protected, deniedRoots: deniedRoots,
                         byIdentity: (SandboxPath.IdentityRoots(protected), SandboxPath.IdentityRoots(deniedRoots)))
    }

    /// The overlap checks by spelling and by identity (device and inode: a firmlink or alias spelling of a protected place is
    /// that place), and no alias spelling at all (`SandboxPath.aliasPrefixes`). Every allowed entry goes through here: cwd,
    /// writable, readable, read-only, toolchain and grant read paths.
    public static func checkAllowed(_ entry: URL, protected: [URL], deniedRoots: [URL],
                             byIdentity: (protected: SandboxPath.IdentityRoots, denied: SandboxPath.IdentityRoots)) throws {
        if let prefix = SandboxPath.alias(entry.path) { throw SandboxError.aliasSpelling(path: entry.path, alias: prefix) }
        if let hit = protected.first(where: { SandboxPath.overlaps(entry.path, $0.path) }) {
            throw SandboxError.overlapsProtected(path: entry.path, protected: hit.path)
        }
        if let hit = deniedRoots.first(where: { SandboxPath.isInside($0.path, entry.path) }) {
            throw SandboxError.overlapsProtected(path: entry.path, protected: hit.path)
        }
        if let hit = byIdentity.protected.overlapping(entry.path) {
            throw SandboxError.overlapsProtected(path: entry.path, protected: hit)
        }
        if let hit = byIdentity.denied.containedIn(entry.path) {
            throw SandboxError.overlapsProtected(path: entry.path, protected: hit)
        }
    }
}
