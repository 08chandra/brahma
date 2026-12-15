import Testing
import Foundation
import BrahmaTestSupport

/// Plan R Task 1 (SVC-1): `MovedPaths`, the table of Plan R's `git mv`s that keeps the source-reading guards on the code they
/// guard. The lookups are checked on synthetic tables; `noUnroutedLiteralUnderAMove` checks the real one against every test
/// source, so the commit that moves a file also routes (or updates) every test literal that names it.
@Suite(.scratch) struct MovedPathsTests {
    static let table = [
        "Sources/BrahmaCore/Paths.swift": "Sources/BrahmaFoundation/Paths.swift",
        "Sources/BrahmaCore/Model": "Sources/BrahmaModel",
        "Sources/BrahmaModel/Old.swift": "Sources/BrahmaModel/New.swift",
    ]

    @Test func currentFollowsTheLongestKeyAndChains() {
        let t = Self.table
        #expect(MovedPaths.resolve("Sources/BrahmaCore/Paths.swift", in: t) == "Sources/BrahmaFoundation/Paths.swift")
        #expect(MovedPaths.resolve("Sources/BrahmaCore/Model/Agent.swift", in: t) == "Sources/BrahmaModel/Agent.swift")
        #expect(MovedPaths.resolve("Sources/BrahmaCore/Model/", in: t) == "Sources/BrahmaModel/")
        #expect(MovedPaths.resolve("Sources/BrahmaCore/Model/Old.swift", in: t) == "Sources/BrahmaModel/New.swift", "rows chain")
        #expect(MovedPaths.resolve("Sources/BrahmaCore/ModelX/A.swift", in: t) == "Sources/BrahmaCore/ModelX/A.swift", "whole components only")
        #expect(MovedPaths.resolve("Sources/BrahmaCore/Store/Store.swift", in: t) == "Sources/BrahmaCore/Store/Store.swift")
        #expect(MovedPaths.resolve("a", in: ["a": "b", "b": "a"]) != "", "a looping table stops")
    }

    @Test func expandedListsEveryHomeOfAScope() {
        #expect(MovedPaths.expand("Sources/BrahmaCore/", in: Self.table)
                == ["Sources/BrahmaCore/", "Sources/BrahmaModel/", "Sources/BrahmaFoundation/Paths.swift"])
        #expect(MovedPaths.expand("Sources/brahma", in: Self.table) == ["Sources/brahma"])
    }

    @Test func originalReadsTheTableBackwards() {
        #expect(MovedPaths.original("Sources/BrahmaFoundation/Paths.swift", in: Self.table) == "Sources/BrahmaCore/Paths.swift")
        #expect(MovedPaths.original("Sources/BrahmaModel/Agent.swift", in: Self.table) == "Sources/BrahmaCore/Model/Agent.swift")
        #expect(MovedPaths.original("Sources/BrahmaModel/New.swift", in: Self.table) == "Sources/BrahmaCore/Model/Old.swift", "rows chain")
        #expect(MovedPaths.original("Sources/BrahmaCore/Store/Store.swift", in: Self.table) == "Sources/BrahmaCore/Store/Store.swift")
    }

    @Test func targetRootsAreDirectories() {
        #expect(MovedPaths.targetRoots(of: "Sources/BrahmaCore", in: Self.table)
                == ["Sources/BrahmaCore", "Sources/BrahmaModel", "Sources/BrahmaFoundation"])
        #expect(MovedPaths.targetRoots(of: "Sources/BrahmaCore", in: [:]) == ["Sources/BrahmaCore"])
    }

    @Test func todayTheTableIsTheIdentity() {
        // Filled by each move commit (SVC-2 on); until then every lookup is the path itself.
        for p in ["Sources/BrahmaCore/Store/Store.swift", "Sources/BrahmaCore/", "Sources/brahma/RunCommand.swift"] {
            #expect(MovedPaths.current(p) == p || !MovedPaths.table.isEmpty)
        }
        #expect(MovedPaths.rekeyed(["Sources/x.swift": 1]).count == 1)
        for (old, new) in MovedPaths.table {
            #expect(old.hasPrefix("Sources/") && new.hasPrefix("Sources/"), "\(old) → \(new): repo-relative Sources paths only")
            #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: MovedPaths.current(old)).path), "\(old) → \(new) is missing")
        }
    }

    // MARK: Every test literal that names a moved path goes through MovedPaths

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Test files that name a root (or a moved path) on purpose without `MovedPaths.` on that line, each with its reason.
    static let exempt: [String: String] = [
        "Tests/BrahmaTestSupport/MovedPaths.swift": "the table itself",
        "Tests/BrahmaCoreTests/MovedPathsTests.swift": "this check and its synthetic tables",
        "Tests/BrahmaCoreTests/SafetyLintTests.swift":
            "routed by collection: every scope, exemption and allowlist goes through `Rule.zero`/`only`/`zeroExempt`/`siteExempt` (MovedPaths.expanded/rekeyed), the baseline loader re-keys, and the `unscanned` checks use synthetic roots",
        "Tests/BrahmaCoreTests/GuardAllowlistTests.swift": "pins the lint baseline by the root each file came from (`originRoot`, the table read backwards)",
        "Tests/BrahmaCoreTests/SafetyLintRootsTests.swift": "names the pre-Plan R roots to check they are still scanned through MovedPaths, and a synthetic manifest",
        "Tests/BrahmaCoreTests/GatewayFailOpenLintTests.swift":
            "`Sources/BrahmaCore` is only the base of its scopes `Runtime/`, `Gateway/`, `Net/`, none of which a light-split move touches",
        "Tests/BrahmaCoreTests/GatewayEgressLintTests.swift":
            "scans all of `Sources/`; the planted control copies `BrahmaCore` and its allowed sites are `Gateway/Upstream.swift` and the kernel",
    ]

    /// Routing a literal needs, by what the table did to it.
    enum Need: Equatable { case none, current, expanded }

    /// What routing `repo` (a repo path) needs. At or under a `table` key: any `MovedPaths.` lookup (`current`). A scope a row
    /// splits (some key below or beside it under the same name prefix, whose new home is not under the scope's own): `expanded`,
    /// `targetRoots` or `original`, since `current` alone would scan the old home and miss the moved file.
    static func need(_ repo: String, table: [String: String]) -> Need {
        if table.keys.contains(where: { repo == $0 || repo.hasPrefix($0 + "/") }) { return .current }
        let now = MovedPaths.resolve(repo, in: table)
        let splits = table.contains { key, _ in
            key != repo && key.hasPrefix(repo) && !MovedPaths.resolve(key, in: table).hasPrefix(now)
        }
        return splits ? .expanded : .none
    }

    /// `file:line: literal` for each string literal in `files` whose path `need`s routing its line does not do: no `MovedPaths.`
    /// for `.current`, no `MovedPaths.expanded(`/`targetRoots(`/`original(` for `.expanded`. A line that names a path on purpose
    /// and is routed elsewhere says so with `moved-paths:` and why. A literal is read as a repo path (`Sources/…`) or, when its
    /// first component is a `Sources` directory and it holds a `/`, as a `Sources`-relative one (`BrahmaCore/Access/Grants.swift`).
    /// Comment lines are skipped. Best effort: an interpolated path is not seen.
    static func unrouted(files: [(path: String, text: String)], table: [String: String], sourceDirs: Set<String>) -> [String] {
        var out: [String] = []
        for (path, text) in files where exempt[path] == nil {
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") || line.contains("moved-paths:") { continue }
                for lit in Self.pathLiterals(in: line, sourceDirs: sourceDirs) {
                    let routed: Bool = switch need(lit.repo, table: table) {
                    case .none: true
                    case .current: line.contains("MovedPaths.")
                    case .expanded: line.range(of: #"MovedPaths\.(expanded|targetRoots|original)\("#, options: .regularExpression) != nil
                    }
                    if !routed { out.append("\(path):\(n + 1): \(lit.literal)") }
                }
            }
        }
        return out
    }

    static let literal = try! NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)

    /// The string literals of `line` that read as a path in the package's `Sources`, with that repo path.
    static func pathLiterals(in line: String, sourceDirs: Set<String>) -> [(literal: String, repo: String)] {
        let ns = line as NSString
        var out: [(String, String)] = []
        for m in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            var lit = ns.substring(with: m.range(at: 1))
            if lit.contains("\\(") { continue }
            if lit.hasSuffix("/") { lit.removeLast() }
            let first = lit.split(separator: "/").first.map(String.init) ?? ""
            if lit.hasPrefix("Sources/") { out.append((lit, lit)) } else if lit.contains("/") && sourceDirs.contains(first) { out.append((lit, "Sources/" + lit)) }
        }
        return out
    }

    static func testSources() throws -> [(path: String, text: String)] {
        let tests = root.appending(path: "Tests")
        var out: [(String, String)] = []
        let walker = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        while let url = walker.nextObject() as? URL {
            guard url.pathExtension == "swift", !url.path.contains("/Fixtures/") else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            out.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    static func sourceDirs() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Sources").path))
    }

    @Test func noUnroutedLiteralUnderAMove() throws {
        let found = Self.unrouted(files: try Self.testSources(), table: MovedPaths.table, sourceDirs: try Self.sourceDirs())
        #expect(found.isEmpty, "route these through MovedPaths (current for a moved path; expanded/targetRoots/original for a scope a move split), or mark a line routed elsewhere `moved-paths:`, in the moving commit:\n\(found.joined(separator: "\n"))")
        for (path, reason) in Self.exempt {
            #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(path): stale exemption")
            #expect(!reason.isEmpty)
        }
    }

    // MARK: Every Sources path a test names exists

    /// Test files whose `Sources/…` literals are synthetic on purpose (planted modules, tables, manifests), each with its reason.
    /// A single planted line elsewhere says `synthetic-path:` and why.
    static let syntheticPaths: [String: String] = [
        "Tests/BrahmaCoreTests/MovedPathsTests.swift": "synthetic tables",
        "Tests/BrahmaCoreTests/SafetyLintTests.swift":
            "the matching tests plant files and scopes; its real scopes and exemptions are checked by SafetyLintRootsTests.scopesFollowMoves",
        "Tests/BrahmaCoreTests/SafetyLintRootsTests.swift": "a synthetic manifest, and spec §6.7's not-yet-created `BrahmaSafety/Principal/` scope",
    ]

    /// `file:line: literal` for each literal naming a path in one of the package's own `Sources` targets that exists neither at
    /// `MovedPaths.current` nor as the start of a source file's path (a file-name prefix used as a scope).
    static func missing(files: [(path: String, text: String)], sourceDirs: Set<String>, sourceFiles: [String], exists: (String) -> Bool) -> [String] {
        var out: [String] = []
        for (path, text) in files where syntheticPaths[path] == nil {
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") || line.contains("synthetic-path:") { continue }
                for lit in pathLiterals(in: line, sourceDirs: sourceDirs) where lit.literal.hasPrefix("Sources/") {
                    let parts = lit.repo.split(separator: "/")
                    guard parts.count >= 2, sourceDirs.contains(String(parts[1])) else { continue }
                    let now = MovedPaths.current(lit.repo)
                    if !exists(now) && !sourceFiles.contains(where: { $0.hasPrefix(now) }) { out.append("\(path):\(n + 1): \(lit.literal)") }
                }
            }
        }
        return out
    }

    @Test func everySourcesLiteralExists() throws {
        var sourceFiles: [String] = []
        let walker = try #require(FileManager.default.enumerator(at: Self.root.appending(path: "Sources"), includingPropertiesForKeys: nil))
        while let url = walker.nextObject() as? URL {
            sourceFiles.append(String(url.standardizedFileURL.path.dropFirst(Self.root.standardizedFileURL.path.count + 1)))
        }
        let found = Self.missing(files: try Self.testSources(), sourceDirs: try Self.sourceDirs(), sourceFiles: sourceFiles) {
            FileManager.default.fileExists(atPath: Self.root.appending(path: $0).path)
        }
        #expect(found.isEmpty, "these name no file or directory in Sources (a scan of them checks nothing): route them through MovedPaths, fix them, or mark a planted one `synthetic-path:`:\n\(found.joined(separator: "\n"))")
        for (path, reason) in Self.syntheticPaths {
            #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path) && !reason.isEmpty, "\(path): stale exemption")
        }
    }

    @Test func missingSourcesLiteralsAreFound() {
        let file = """
            let a = "Sources/BrahmaCore/Store/Store.swift"
            let b = "Sources/BrahmaCore/Gone.swift"
            let c = "Sources/BrahmaCore/Store/Store+"
            let d = "Sources/App/Planted.swift"
            let e = "Sources/BrahmaCore/X.swift"   // synthetic-path: planted
            """
        let found = Self.missing(files: [("Tests/X/Y.swift", file)], sourceDirs: ["BrahmaCore"],
                                 sourceFiles: ["Sources/BrahmaCore/Store/Store.swift", "Sources/BrahmaCore/Store/Store+Merge.swift"]) {
            $0 == "Sources/BrahmaCore/Store/Store.swift"
        }
        #expect(found == ["Tests/X/Y.swift:2: Sources/BrahmaCore/Gone.swift"])
    }

    @Test func unroutedLiteralsAreFound() {
        let file = """
            let a = "Sources/BrahmaCore/Paths.swift"
            let b = MovedPaths.current("Sources/BrahmaCore/Paths.swift")
            // "Sources/BrahmaCore/Paths.swift" in a comment
            let c = "Sources/BrahmaCore/Store/Store.swift"
            for d in ["Sources/BrahmaCore", "Sources/brahma"] {}
            let e = "BrahmaCore/Model/Agent.swift", f = "BrahmaCore"
            let g = MovedPaths.current("Sources/BrahmaCore")
            let h = MovedPaths.expanded("Sources/BrahmaCore/")
            let i = ["Sources/BrahmaCore"]   // moved-paths: routed through targetRoots where it is read
            let j = MovedPaths.original(path).hasPrefix("Sources/BrahmaCore/Pa")
            let k = path.hasPrefix(MovedPaths.current("Sources/BrahmaCore/Pa"))
            """
        #expect(Self.unrouted(files: [("Tests/X/Y.swift", file)], table: Self.table, sourceDirs: ["BrahmaCore", "brahma"]) == [
            "Tests/X/Y.swift:1: Sources/BrahmaCore/Paths.swift",
            "Tests/X/Y.swift:5: Sources/BrahmaCore",
            "Tests/X/Y.swift:6: BrahmaCore/Model/Agent.swift",
            "Tests/X/Y.swift:7: Sources/BrahmaCore",
            "Tests/X/Y.swift:11: Sources/BrahmaCore/Pa",
        ])
        #expect(Self.need("Sources/BrahmaCore/Model", table: Self.table) == .current)
        #expect(Self.need("Sources/BrahmaCore", table: Self.table) == .expanded)
        #expect(Self.need("Sources/BrahmaCore/Store", table: Self.table) == .none)
        // A row that stays under its scope does not split it.
        #expect(Self.need("Sources/BrahmaCore/PR", table: ["Sources/BrahmaCore/PR/A.swift": "Sources/BrahmaCore/PR/B.swift"]) == .none)
        #expect(Self.unrouted(files: [("Tests/X/Y.swift", file)], table: [:], sourceDirs: ["BrahmaCore"]).isEmpty, "no move, nothing to route")
    }
}
