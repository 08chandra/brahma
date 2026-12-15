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

    /// `file:line: literal` for each string literal in `files` that names a path at or under a `table` key, or a whole target
    /// root (`Sources/X`) that has a key under it, on a line that does not go through `MovedPaths.`. A literal is read as a
    /// repo path (`Sources/…`) or, when its first component is a `Sources` directory and it holds a `/`, as a `Sources`-relative
    /// one (`BrahmaCore/Access/Grants.swift`). Comment lines are skipped. Best effort: an interpolated path is not seen.
    static func unrouted(files: [(path: String, text: String)], table: [String: String], sourceDirs: Set<String>) -> [String] {
        let literal = try! NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        var out: [String] = []
        for (path, text) in files where exempt[path] == nil {
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || line.contains("MovedPaths.") { continue }
                let ns = line as NSString
                for m in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    var lit = ns.substring(with: m.range(at: 1))
                    if lit.hasSuffix("/") { lit.removeLast() }
                    let first = lit.split(separator: "/").first.map(String.init) ?? ""
                    let repo: String
                    if lit.hasPrefix("Sources/") { repo = lit } else if lit.contains("/") && sourceDirs.contains(first) { repo = "Sources/" + lit } else { continue }
                    let underMove = table.keys.contains { repo == $0 || repo.hasPrefix($0 + "/") }
                    let isRoot = repo.split(separator: "/").count == 2
                    let rootWithMoves = isRoot && table.keys.contains { $0.hasPrefix(repo + "/") }
                    if underMove || rootWithMoves { out.append("\(path):\(n + 1): \(lit)") }
                }
            }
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
        #expect(found.isEmpty, "route these through MovedPaths.current/expanded/targetRoots (or update them) in the moving commit:\n\(found.joined(separator: "\n"))")
        for (path, reason) in Self.exempt {
            #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(path): stale exemption")
            #expect(!reason.isEmpty)
        }
    }

    @Test func unroutedLiteralsAreFound() {
        let file = """
            let a = "Sources/BrahmaCore/Paths.swift"
            let b = MovedPaths.current("Sources/BrahmaCore/Paths.swift")
            // "Sources/BrahmaCore/Paths.swift" in a comment
            let c = "Sources/BrahmaCore/Store/Store.swift"
            for d in ["Sources/BrahmaCore", "Sources/brahma"] {}
            let e = "BrahmaCore/Model/Agent.swift", f = "BrahmaCore"
            """
        #expect(Self.unrouted(files: [("Tests/X/Y.swift", file)], table: Self.table, sourceDirs: ["BrahmaCore", "brahma"]) == [
            "Tests/X/Y.swift:1: Sources/BrahmaCore/Paths.swift",
            "Tests/X/Y.swift:5: Sources/BrahmaCore",
            "Tests/X/Y.swift:6: BrahmaCore/Model/Agent.swift",
        ])
        #expect(Self.unrouted(files: [("Tests/X/Y.swift", file)], table: [:], sourceDirs: ["BrahmaCore"]).isEmpty, "no move, nothing to route")
    }
}
