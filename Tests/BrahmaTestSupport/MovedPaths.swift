/// Plan R Task 1: where a source path pinned by a test lives now. The static guards (the safety lint, the git and main
/// guards, the source-reading tests) name files and directories by their path before Plan R's moves; each of them reads that
/// path through `current` (or `expanded` for a scan scope), and each move task records its `git mv` in `table`, so a guard
/// keeps checking the same code after it moves, and a count it pins cannot change because a file was renamed.
///
/// Paths are repo-relative and spelled with `/` (`Sources/BrahmaCore/Store/Store.swift`); a directory may be written with or
/// without its trailing `/`, and the answer keeps the spelling it was given. Every path here is ASCII.
public enum MovedPaths {
    /// Old path → new path, one row per `git mv` of Plan R (a file, or a whole directory without its trailing `/`). Rows chain:
    /// a file moved into a directory that moves later resolves through both. Empty until SVC-2 (Task 1b).
    public static let table: [String: String] = [
        // SVC-2, Task 1b group 2: files pulled down into Model/ (in place, still BrahmaCore).
        "Sources/BrahmaCore/Turns/TurnTokenFormat.swift": "Sources/BrahmaCore/Model/TurnTokenFormat.swift",
        "Sources/BrahmaCore/MCP/JSONValue.swift": "Sources/BrahmaCore/Model/JSONValue.swift",
        // `LandingMode` went to Model/LandingMode.swift; the file keeps `LandingSwitch` and its grant types (one module may not
        // hold two files of one name).
        "Sources/BrahmaCore/PR/LandingMode.swift": "Sources/BrahmaCore/PR/LandingSwitch.swift",
        // SVC-2, Task 2: BrahmaFoundation and BrahmaModel leave BrahmaCore (whole directories where a directory moves).
        "Sources/BrahmaCore/Util": "Sources/BrahmaFoundation/Util",
        "Sources/BrahmaCore/Platform": "Sources/BrahmaFoundation/Platform",
        "Sources/BrahmaCore/Paths.swift": "Sources/BrahmaFoundation/Paths.swift",
        "Sources/BrahmaCore/TerminalText.swift": "Sources/BrahmaFoundation/TerminalText.swift",
        "Sources/BrahmaCore/OrchestratorLock.swift": "Sources/BrahmaFoundation/EngineLock.swift",
        "Sources/BrahmaCore/Model": "Sources/BrahmaModel",
        // SVC-7, Task 17: the foreground engine becomes `brahma engine run` (`brahma run` stays its alias).
        "Sources/brahma/RunCommand.swift": "Sources/brahma/EngineRunCommand.swift",
    ]

    /// Where `oldPath` lives now: the longest `table` key that is the path itself, or a directory above it, is replaced by its
    /// value, until no key applies. A path no move touched comes back unchanged.
    public static func current(_ oldPath: String) -> String { resolve(oldPath, in: table) }

    /// `current` of each path, in order.
    public static func current(_ oldPaths: [String]) -> [String] { oldPaths.map { current($0) } }

    /// A `Sources`-relative path (`BrahmaCore/Access/Grants.swift`, as a walk of `Sources/` spells it), where it lives now,
    /// still `Sources`-relative.
    public static func current(underSources path: String) -> String {
        String(current("Sources/" + path).dropFirst("Sources/".count))
    }

    /// The same dictionary with every key at its current path. Two old keys that land on one path keep the first in key order
    /// (a guard's table never names one file twice).
    public static func rekeyed<Value>(_ byPath: [String: Value]) -> [String: Value] {
        var out: [String: Value] = [:]
        for key in byPath.keys.sorted() where out[current(key)] == nil { out[current(key)] = byPath[key] }
        return out
    }

    /// A scan scope (a directory, or one file) and every place its contents moved to: `current(scope)` first, then the current
    /// home of every `table` key under it, in key order, without repeats. A guard that scanned `Sources/BrahmaCore/` keeps
    /// scanning everything that came from it once it is split across targets.
    public static func expanded(_ scope: String) -> [String] { expand(scope, in: table) }

    /// `expanded` of each scope, in order, without repeats.
    public static func expanded(_ scopes: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for path in scopes.flatMap(expanded) where seen.insert(path).inserted { out.append(path) }
        return out
    }

    /// A whole target root (`Sources/BrahmaCore`, no trailing `/`) and the root of every target a move took code from it to,
    /// in `expanded` order, without repeats: what a guard that scanned the whole target scans once it is split. Unlike
    /// `expanded`, every answer is a directory (a moved file contributes its target's root), so a directory walker can take
    /// each one.
    public static func targetRoots(of root: String) -> [String] { targetRoots(of: root, in: table) }

    // MARK: The lookup, on an explicit table (tested on a synthetic one)

    /// `current` against `table`. Bounded: a table that loops (a mistake) stops after one pass per row.
    public static func resolve(_ path: String, in table: [String: String]) -> String {
        let slash = path.hasSuffix("/") && path.count > 1
        var now = slash ? String(path.dropLast()) : path
        for _ in 0...table.count {
            guard let key = table.keys.filter({ now == $0 || now.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }),
                  let target = table[key] else { break }
            let next = target + now.dropFirst(key.count)
            if next == now { break }
            now = next
        }
        return slash ? now + "/" : now
    }

    /// `expanded` against `table`.
    public static func expand(_ scope: String, in table: [String: String]) -> [String] {
        let slash = scope.hasSuffix("/") && scope.count > 1
        let base = slash ? String(scope.dropLast()) : scope
        var out = [resolve(scope, in: table)]
        for key in table.keys.sorted() where key.hasPrefix(base + "/") {
            let moved = resolve(key, in: table)
            let spelled = slash && !moved.hasSuffix(".swift") ? moved + "/" : moved
            if !out.contains(spelled) { out.append(spelled) }
        }
        return out
    }

    /// Where `path` (a current path) was before any Plan R move: `table` read backwards, rows chained. A path no move made comes
    /// back unchanged. For a guard that names a file-name prefix rather than a directory
    /// (`original(path).hasPrefix("Sources/BrahmaCore/Orchestrator")`), so a file renamed away from the prefix is still checked.
    public static func original(_ path: String) -> String { original(path, in: table) }

    /// `original` against `table`.
    public static func original(_ path: String, in table: [String: String]) -> String {
        var inverse: [String: String] = [:]
        for (old, new) in table { inverse[new] = old }
        return resolve(path, in: inverse)
    }

    /// `targetRoots` against `table`.
    public static func targetRoots(of root: String, in table: [String: String]) -> [String] {
        var out: [String] = []
        for path in expand(root, in: table) {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            let dir = parts.count >= 2 ? "\(parts[0])/\(parts[1])" : path
            if !out.contains(dir) { out.append(dir) }
        }
        return out
    }
}
