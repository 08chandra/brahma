import Foundation

/// Why a recursive removal was refused (Plan S step 0).
public struct BoundedRemovalError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var root: String
    public var reason: String
    public var description: String { "refusing to remove \(Store.flat(path, max: 300)): \(reason) (expected strictly below \(Store.flat(root, max: 300)))" }
}

/// Plan S step 0: a recursive removal names the root it must stay below. Refused (and nothing removed) when the root is not an
/// absolute folder other than `/`, when the target is the root itself, not under it, or reached through `.`/`..` or an empty
/// part, or when the root is (or lies in) a source tree (`SourceTreeGuard`, folder and ancestors). The removal itself is
/// `EngineFiles.removeNoFollow`: by descriptor, nothing on the way followed.
public enum BoundedRemoval {
    public static func check(_ target: URL, strictlyUnder root: URL) throws {
        let rootPath = root.path, targetPath = target.path
        func refuse(_ why: String) -> BoundedRemovalError { BoundedRemovalError(path: targetPath, root: rootPath, reason: why) }
        guard rootPath.hasPrefix("/"), targetPath.hasPrefix("/") else { throw refuse("not an absolute path") }
        let rootParts = rootPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        let targetParts = targetPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        func clean(_ parts: ArraySlice<Substring>) -> [Substring]? {
            var out = Array(parts)
            if out.last == "" { out.removeLast() }   // one trailing slash
            return out.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) ? nil : out
        }
        guard let r = clean(rootParts), let t = clean(targetParts) else { throw refuse("an empty, `.` or `..` part") }
        guard !r.isEmpty else { throw refuse("the root is /") }
        guard t.count > r.count, Array(t.prefix(r.count)) == r else {
            throw refuse(t == r ? "it is the root itself" : "it is not below the root")
        }
        if let why = SourceTreeGuard.refusal(root: root, what: "the root", variable: "BRAHMA_WORKSPACES", managed: [], children: false) {
            throw refuse(why)
        }
    }

    /// Checks, then removes `target` (a file, a link or a whole folder) by descriptor. Missing is fine.
    public static func remove(_ target: URL, strictlyUnder root: URL) throws {
        try check(target, strictlyUnder: root)
        if case .blocked(let problem) = try EngineFiles.removeNoFollow(target, under: root) { throw problem }
    }
}
