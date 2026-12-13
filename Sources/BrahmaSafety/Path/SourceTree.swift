import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Plan S step 0 (after the loss of 2026-12-12): what a source tree is, for the engine's guards. A folder is a checkout when it
/// holds a `.git` (a directory, or the file of a linked worktree). A checkout is Brahma's own when its repository's
/// `info/exclude` lists `.brahma/` (`GitWorkspace.ensureExclude` writes it into every company repository; no source checkout
/// has it), or its root holds `.brahma` and its attributes are the engine's override; a linked worktree is Brahma's when its common directory is. Folders at or above the owner's home are never
/// looked at as ancestors: a home that is itself a checkout (a dotfiles repository) does not make everything below it one.
public enum SourceTree {
    /// The owner's home, resolved (ancestors at or above it are ignored).
    public static var userHome: String {
        let home = NSHomeDirectory()
        return resolve(home)
    }

    public static func resolve(_ path: String) -> String { SandboxPath.resolve(path) }

    static func exists(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0
    }

    static func isDirectory(_ path: String) -> Bool {
        SandboxPath.kind(path) == .directory
    }

    /// Whether `dir` holds a `.git` (followed: on a case-insensitive volume `~/Brahma/.git` is `~/brahma/.git`).
    public static func isCheckout(_ dir: String) -> Bool { exists(dir + "/.git") }

    /// Whether `dir` holds a `Package.swift`.
    public static func holdsPackage(_ dir: String) -> Bool { exists(dir + "/Package.swift") }

    /// Whether the checkout at `dir` is one of Brahma's company repositories (or a linked worktree of one).
    public static func isBrahmaManaged(_ dir: String) -> Bool {
        let dotGit = dir + "/.git"
        if isDirectory(dotGit) { return excludesEngineDirectory(commonDir: dotGit) }
        // A linked worktree: `.git` is a file `gitdir: <common>/worktrees/<name>`.
        guard let text = smallText(dotGit), let named = PathBytes.dropping(text, prefix: "gitdir: ") else { return false }
        var gitdir = named.trimmingCharacters(in: .whitespacesAndNewlines)
        if !PathBytes.isAbsolute(gitdir) { gitdir = dir + "/" + gitdir }
        let common = URL(fileURLWithPath: gitdir).deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
        return URL(fileURLWithPath: gitdir).deletingLastPathComponent().lastPathComponent == "worktrees"
            && excludesEngineDirectory(commonDir: common)
    }

    /// The repository at `commonDir` (`<root>/.git`) is the engine's: its `info/exclude` lists `.brahma/`, or (an exclude an
    /// agent rewrote) its root holds the engine's `.brahma` directory and its `info/attributes` is the engine's override
    /// (`* -filter …`). A source checkout has neither.
    /// The engine's attributes override (`GitWorkspace.attributesOverride`), compared whole (re-review minor 6).
    public static let engineAttributes = "* -filter !diff merge=text -export-ignore -export-subst\n"

    private static func excludesEngineDirectory(commonDir: String) -> Bool {
        if let text = smallText(commonDir + "/info/exclude"),
           text.split(whereSeparator: \.isNewline).contains(where: { PathBytes.equal($0.trimmingCharacters(in: .whitespaces), ".brahma/") }) {
            return true
        }
        let root = (commonDir as NSString).deletingLastPathComponent
        guard isDirectory(root + "/.brahma"), let attributes = smallText(commonDir + "/info/attributes") else { return false }
        return attributes == engineAttributes
    }

    /// A small regular file's text (at most 64 KiB), or nil.
    private static func smallText(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 65_536 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(st.st_size))
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard n >= 0 else { return nil }
        return String(decoding: buffer.prefix(n), as: UTF8.self)
    }

    /// The folders above `path`, nearest first, that are looked at: never `/`, and never the home or a folder above it.
    public static func ancestors(of path: String, home: String = userHome) -> [String] {
        var out: [String] = []
        var dir = (path as NSString).deletingLastPathComponent
        let homes = Set([home, resolve(home)])
        while !PathBytes.equal(dir, "/") && !dir.isEmpty {
            if homes.contains(dir) || homes.contains(where: { PathBytes.hasPrefix($0, dir: dir) }) { break }
            out.append(dir)
            dir = (dir as NSString).deletingLastPathComponent
        }
        return out
    }

    /// Why a recursive removal below `root` (a resolved, real path) is refused, or nil: the root is a checkout that is not
    /// Brahma's, or holds a `Package.swift` without being a checkout of Brahma's, or lies inside a checkout that is not
    /// Brahma's (the nearest enclosing checkout decides; ancestors at or above the home are ignored).
    public static func removalRefusal(root: String, home: String = userHome) -> String? {
        if isCheckout(root) {
            if !isBrahmaManaged(root) { return "\(root) is a git checkout Brahma does not manage" }
            return nil
        }
        if holdsPackage(root) { return "\(root) holds a Package.swift" }
        for dir in ancestors(of: root, home: home) where isCheckout(dir) {
            return isBrahmaManaged(dir) ? nil : "\(root) lies inside the git checkout \(dir), which Brahma does not manage"
        }
        return nil
    }
}
