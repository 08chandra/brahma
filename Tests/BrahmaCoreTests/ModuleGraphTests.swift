import Testing
import Foundation

/// `Package.swift`'s targets, read from the manifest's text (Plan R Task 1): each `.target(`, `.executableTarget(` and
/// `.testTarget(` call with its name, its `path:` and its dependencies (`"Name"`, `.target(name:)`, `.product(name:)`).
/// Comments are blanked first. `ModuleGraphProcessTests` checks this reading against `swift package dump-package`.
enum PackageManifest {
    enum Kind: String, Sendable { case regular, executable, test }

    struct Target: Equatable, Sendable {
        let name: String
        let kind: Kind
        let path: String?
        let dependencies: [String]

        /// The repo-relative directory holding the target's sources (SwiftPM's default unless `path:` names another).
        var sourceDirectory: String { path ?? (kind == .test ? "Tests/\(name)" : "Sources/\(name)") }
    }

    static let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    static func targets(root: URL = packageRoot) throws -> [Target] {
        try parse(String(contentsOf: root.appending(path: "Package.swift"), encoding: .utf8))
    }

    static func parse(_ manifest: String) throws -> [Target] {
        let code = EngineGitGuardTests.code(manifest) as NSString
        let opener = try NSRegularExpression(pattern: #"\.(target|executableTarget|testTarget)\("#)
        var out: [Target] = []
        var lastClose = -1
        for m in opener.matches(in: code as String, range: NSRange(location: 0, length: code.length)) {
            // A `.target(name:)` inside an earlier declaration's dependency list is not a declaration.
            if m.range.location < lastClose { continue }
            let open = m.range.location + m.range.length - 1
            guard let close = closing(from: open, in: code) else { throw ManifestError.unbalanced(m.range.location) }
            lastClose = close
            let body = code.substring(with: NSRange(location: open + 1, length: close - open - 1)) as NSString
            guard let name = try firstString(after: #"\bname\s*:\s*"#, in: body) else { throw ManifestError.unnamed(m.range.location) }
            let kind: Kind = switch code.substring(with: m.range(at: 1)) {
            case "executableTarget": .executable
            case "testTarget": .test
            default: .regular
            }
            var dependencies: [String] = []
            if let deps = try list(after: #"\bdependencies\s*:\s*\["#, in: body) {
                // In the manifest's order (as `dump-package` lists them): a product by its name, else each quoted name.
                let entry = try NSRegularExpression(pattern: #"\.product\(\s*name\s*:\s*"([^"]+)"[^)]*\)|"([^"]+)""#)
                dependencies = entry.matches(in: deps as String, range: NSRange(location: 0, length: deps.length)).map { m in
                    deps.substring(with: m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2))
                }
            }
            out.append(Target(name: name, kind: kind, path: try firstString(after: #"\bpath\s*:\s*"#, in: body), dependencies: dependencies))
        }
        return out
    }

    enum ManifestError: Error { case unbalanced(Int), unnamed(Int) }

    /// The index of the bracket closing the one at `open` (`(` or `[`), skipping string literals.
    private static func closing(from open: Int, in ns: NSString) -> Int? {
        let o = ns.character(at: open), c: unichar = o == 0x28 ? 0x29 : 0x5D
        var depth = 0, inString = false
        for i in open..<ns.length {
            let ch = ns.character(at: i)
            if ch == 0x22 { inString.toggle(); continue }
            if inString { continue }
            if ch == o { depth += 1 } else if ch == c { depth -= 1; if depth == 0 { return i } }
        }
        return nil
    }

    private static func firstString(after label: String, in body: NSString) throws -> String? {
        let re = try NSRegularExpression(pattern: label + #""([^"]+)""#)
        guard let m = re.firstMatch(in: body as String, range: NSRange(location: 0, length: body.length)) else { return nil }
        return body.substring(with: m.range(at: 1))
    }

    /// The text between the `[` that ends `label`'s match and its matching `]`.
    private static func list(after label: String, in body: NSString) throws -> NSString? {
        let re = try NSRegularExpression(pattern: label)
        guard let m = re.firstMatch(in: body as String, range: NSRange(location: 0, length: body.length)) else { return nil }
        let open = m.range.location + m.range.length - 1
        guard let close = closing(from: open, in: body) else { return nil }
        return body.substring(with: NSRange(location: open + 1, length: close - open - 1)) as NSString
    }
}

/// Plan R Task 1 (SVC-1): the package's target graph stays layered. `Fixtures/module-graph.json` lists, for every target
/// Plan R's light graph (rev 4, owner decision C3) has or will have, the targets and products it may depend on. Every target
/// the manifest declares must be listed there, and each of its dependencies must be one of the allowed; a listed target the
/// manifest does not declare yet is ignored, so the test passes before the split and pins every step of it.
@Suite(.scratch) struct ModuleGraphTests {
    static let graphURL = PackageManifest.packageRoot.appending(path: "Tests/BrahmaCoreTests/Fixtures/module-graph.json")

    struct GraphFile: Decodable { let edges: [String: [String]] }

    /// Target → the targets and products it may depend on.
    static var allowedEdges: [String: Set<String>] {
        get throws { try JSONDecoder().decode(GraphFile.self, from: Data(contentsOf: graphURL)).edges.mapValues(Set.init) }
    }

    /// The dependencies the manifest declares that the graph does not allow (`target -> dependency`), and the targets it does
    /// not list at all.
    static func violations(_ targets: [PackageManifest.Target], allowed: [String: Set<String>]) -> [String] {
        var out: [String] = []
        for t in targets {
            guard let ok = allowed[t.name] else { out.append("\(t.name): not in module-graph.json"); continue }
            for d in t.dependencies where !ok.contains(d) { out.append("\(t.name) -> \(d)") }
        }
        return out
    }

    @Test func graphIsLayered() throws {
        let targets = try PackageManifest.targets()
        #expect(targets.count >= 15, "\(targets.map(\.name))")
        #expect(Self.violations(targets, allowed: try Self.allowedEdges) == [])
    }

    /// The allowed graph itself has no cycle (a layer never reaches back up), and every name it allows is a listed target or a
    /// package product.
    @Test func allowedGraphIsAcyclic() throws {
        let allowed = try Self.allowedEdges
        let products: Set<String> = ["GRDB", "ArgumentParser"]
        for (target, deps) in allowed {
            for d in deps { #expect(allowed[d] != nil || products.contains(d), "\(target) -> \(d): not a target or product") }
        }
        var state: [String: Int] = [:]   // 1 visiting, 2 done
        var cycle: [String] = []
        func visit(_ n: String, _ path: [String]) {
            if state[n] == 2 || !cycle.isEmpty { return }
            if state[n] == 1 { cycle = path + [n]; return }
            state[n] = 1
            for d in (allowed[n] ?? []).sorted() { visit(d, path + [n]) }
            state[n] = 2
        }
        for n in allowed.keys.sorted() { visit(n, []) }
        #expect(cycle.isEmpty, "\(cycle.joined(separator: " -> "))")
    }

    /// The light graph's layers depend only downwards (spot checks a fixture edit cannot quietly undo).
    @Test func lightLayersPointDown() throws {
        let allowed = try Self.allowedEdges
        let layers = ["BrahmaSafety", "BrahmaFoundation", "BrahmaModel", "BrahmaCore"]
        for (i, layer) in layers.enumerated() {
            let above = Set(layers[(i + 1)...]).union(["BrahmaService", "BrahmaAppModel", "BrahmaKeychain"])
            #expect((allowed[layer] ?? []).isDisjoint(with: above), "\(layer) may depend on a layer above it")
        }
        // The client sits below BrahmaCore (whose lock sites call `EngineSuspension`), so it never reaches up into it.
        #expect(allowed["BrahmaEngineClient"] == ["BrahmaModel", "BrahmaFoundation", "BrahmaSafety"], "the client stays thin, below BrahmaCore")
        #expect(allowed["BrahmaCore"]?.contains("BrahmaEngineClient") == true)
        #expect(allowed["BrahmaService"]?.isDisjoint(with: ["BrahmaAppModel", "BrahmaKeychain", "BrahmaApp", "brahma"]) == true,
                "the service sits below the app and the CLI")
        #expect(allowed["brahma-helper"] == ["BrahmaSafety"], "the helper links the kernel alone")
        #expect(allowed["BrahmaTestSupport"] == [], "the test support library depends on nothing (MovedPaths only)")
        // Rev 4 cut the codebase-wide split: none of graph B's other targets may appear.
        for cut in ["BrahmaGit", "BrahmaDomain", "BrahmaAgentTools", "BrahmaEngine", "BrahmaGuardTests"] {
            #expect(allowed[cut] == nil, "\(cut) is not a target of the light graph")
        }
    }

    /// Plan R Task 3: the kernel boundary, read from the manifest itself (not the allowed graph). `BrahmaSafety` links
    /// `CSandboxCheck` alone; the helper links the kernel alone (`KernelBoundaryTests.helperDependsOnlyOnKernel` also pins
    /// it); and no target below BrahmaCore reaches BrahmaCore, directly or through another target.
    @Test func kernelBoundary() throws {
        let targets = try PackageManifest.targets()
        let deps = Dictionary(uniqueKeysWithValues: targets.map { ($0.name, $0.dependencies) })
        #expect(deps["BrahmaSafety"] == ["CSandboxCheck"])
        #expect(deps["brahma-helper"] == ["BrahmaSafety"])
        func closure(_ start: String) -> Set<String> {
            var seen: Set<String> = []
            var todo = deps[start] ?? []
            while let n = todo.popLast() {
                if seen.insert(n).inserted { todo += deps[n] ?? [] }
            }
            return seen
        }
        // Every name here must be a target (a missing one fails, never skips). `BrahmaEngineClient` joins the list in the
        // commit that adds the target.
        let below = ["CSandboxCheck", "BrahmaSafety", "BrahmaFoundation", "BrahmaModel", "brahma-helper"]
        for name in below {
            #expect(deps[name] != nil, "\(name) is not a target of the manifest")
            #expect(!closure(name).contains("BrahmaCore"), "\(name) reaches BrahmaCore")
        }
        #expect(deps["BrahmaFoundation"] == ["BrahmaSafety"])
        #expect(closure("BrahmaModel") == ["BrahmaFoundation", "BrahmaSafety", "CSandboxCheck", "GRDB"])
    }

    @Test func violationsAreReported() throws {
        let t = [PackageManifest.Target(name: "BrahmaModel", kind: .regular, path: nil, dependencies: ["BrahmaCore", "GRDB"]),
                 PackageManifest.Target(name: "BrahmaEngineClient", kind: .regular, path: nil, dependencies: ["BrahmaCore"]),
                 PackageManifest.Target(name: "Stray", kind: .regular, path: nil, dependencies: [])]
        #expect(Self.violations(t, allowed: try Self.allowedEdges)
                == ["BrahmaModel -> BrahmaCore", "BrahmaEngineClient -> BrahmaCore", "Stray: not in module-graph.json"])
    }

    @Test func manifestParse() throws {
        let manifest = """
            // .target(name: "Commented")
            let package = Package(name: "X", targets: [
                .target(name: "A", dependencies: [.product(name: "GRDB", package: "GRDB.swift"), "B"]),
                .target(name: "B"),
                .executableTarget(name: "c-d", dependencies: [.target(name: "A"), .product(name: "AP", package: "swift-argument-parser")]),
                .target(name: "S", path: "Tests/S"),
                .testTarget(name: "ATests", dependencies: ["A"], resources: [.copy("Fixtures")]),
            ])
            """
        #expect(try PackageManifest.parse(manifest) == [
            .init(name: "A", kind: .regular, path: nil, dependencies: ["GRDB", "B"]),
            .init(name: "B", kind: .regular, path: nil, dependencies: []),
            .init(name: "c-d", kind: .executable, path: nil, dependencies: ["A", "AP"]),
            .init(name: "S", kind: .regular, path: "Tests/S", dependencies: []),
            .init(name: "ATests", kind: .test, path: nil, dependencies: ["A"]),
        ])
        #expect(try PackageManifest.targets().first { $0.name == "BrahmaTestSupport" }?.sourceDirectory == "Tests/BrahmaTestSupport")
    }
}
