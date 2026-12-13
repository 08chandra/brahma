import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why a recursive removal was refused (Plan S step 0).
public struct BoundedRemovalError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var root: String
    public var reason: String
    public var description: String { "refusing to remove \(Store.flat(path, max: 300)): \(reason) (expected strictly below \(Store.flat(root, max: 300)))" }
}

/// Plan S step 0: a recursive removal names the root it must stay below. Refused (and nothing removed) when the root is not an
/// absolute folder other than `/`, the owner's home or a folder that holds it (final minors, 5), when the target is the root itself, not under it (compared exactly: a case variant is not
/// under it), or reached through `.`/`..` or an empty part, or when the root, opened and resolved through its descriptor, is a
/// source tree (`SourceTree.removalRefusal`: a checkout Brahma does not manage, a `Package.swift`, or inside such a checkout).
/// The removal itself is `EngineFiles.removeNoFollow` (by descriptor, nothing on the way followed), which checks a
/// directory's root the same way again right before it removes it.
public enum BoundedRemoval {
    public static func check(_ target: URL, strictlyUnder root: URL) throws {
        let rootPath = root.path, targetPath = target.path
        func refuse(_ why: String) -> BoundedRemovalError { BoundedRemovalError(path: targetPath, root: rootPath, reason: why) }
        guard PathBytes.isAbsolute(rootPath), PathBytes.isAbsolute(targetPath) else { throw refuse("not an absolute path") }
        // Split on the bytes, never on Characters: a "/" followed by a combining mark (U+0301) is one Character, so a Character
        // split would hide a `..` part (`../\u{301}y`) or join two parts into one.
        guard let r = Self.parts(rootPath), let t = Self.parts(targetPath) else {
            throw refuse("an empty, `.` or `..` part, or a NUL byte")
        }
        guard !r.isEmpty else { throw refuse("the root is /") }
        // Plan S final minors (5): never the owner's home folder or a folder that holds it (`/Users`), as given or resolved.
        let homes = Self.homeParts()
        if Self.holdsHome(r, homes) { throw refuse(Self.homeRefusal) }
        guard t.count > r.count, Array(t.prefix(r.count)) == r else {
            throw refuse(t == r ? "it is the root itself" : "it is not below the root")
        }
        // The root as it is now: opened (following the owner's own links to it), then judged by the path of that descriptor.
        let fd = open(rootPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return }
            throw refuse("the root cannot be opened")
        }
        defer { close(fd) }
        guard let real = EngineFiles.path(of: fd) else { throw refuse("the root's place cannot be read") }
        guard !PathBytes.equal(real, "/") else { throw refuse("the root is /") }
        if let rp = Self.parts(real), Self.holdsHome(rp, homes) { throw refuse(Self.homeRefusal) }
        if let why = SourceTree.removalRefusal(root: real) { throw refuse(why) }
        // Re-review minor 7: the target's folder, opened, is the root or below it, compared on the bytes of both descriptors'
        // paths (a link on the way to somewhere else, or a case variant that names another folder, refuses).
        let parentPath = "/" + t.dropLast().map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
        let pfd = open(parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard pfd >= 0 else {
            if errno == ENOENT { return }
            throw refuse("the target's folder cannot be opened")
        }
        defer { close(pfd) }
        guard let parentReal = EngineFiles.path(of: pfd), let rp = Self.parts(real), let pp = Self.parts(parentReal) else {
            throw refuse("the target's folder cannot be placed")
        }
        guard pp.count >= rp.count, Array(pp.prefix(rp.count)) == rp else { throw refuse("it is not below the root") }
    }

    static let homeRefusal = "the root is the home folder or a folder that holds it"

    /// The owner's home folder, as the account names it (`getpwuid`) and as `HOME` does, each as given and resolved: split
    /// into parts (`parts`). An unreadable or relative one is skipped.
    static func homeParts() -> [[[UInt8]]] {
        var spellings: [String] = []
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { spellings.append(String(cString: dir)) }
        if let env = ProcessInfo.processInfo.environment["HOME"] { spellings.append(env) }
        var out: [[[UInt8]]] = []
        for home in spellings {
            for form in [home, SandboxPath.canonical(home)].compactMap({ $0 }) {
                if let p = parts(form), !p.isEmpty, !out.contains(p) { out.append(p) }
            }
        }
        return out
    }

    /// Whether the root's parts are a home's, or a prefix of one (the root holds it).
    static func holdsHome(_ root: [[UInt8]], _ homes: [[[UInt8]]]) -> Bool {
        homes.contains { home in home.count >= root.count && Array(home.prefix(root.count)) == root }
    }

    /// The parts of an absolute path, split on the "/" byte: nil when a part is empty (one trailing slash aside), `.`, `..`, or
    /// holds a NUL byte. A part never holds a "/" byte, by construction.
    static func parts(_ path: String) -> [[UInt8]]? {
        var bytes = Array(path.utf8)
        guard bytes.first == UInt8(ascii: "/") else { return nil }
        bytes.removeFirst()
        if bytes.last == UInt8(ascii: "/") { bytes.removeLast() }   // one trailing slash
        if bytes.isEmpty { return [] }
        let out = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map(Array.init)
        let dot = [UInt8(ascii: ".")], dotdot = [UInt8(ascii: "."), UInt8(ascii: ".")]
        guard !out.contains(where: { $0.isEmpty || $0 == dot || $0 == dotdot || $0.contains(0) || $0.contains(UInt8(ascii: "/")) })
        else { return nil }
        return out
    }

    /// Checks, then removes `target` (a file, a link or a whole folder) by descriptor. Missing is fine.
    public static func remove(_ target: URL, strictlyUnder root: URL) throws {
        try check(target, strictlyUnder: root)
        if case .blocked(let problem) = try EngineFiles.removeNoFollow(target, under: root) { throw problem }
    }
}
