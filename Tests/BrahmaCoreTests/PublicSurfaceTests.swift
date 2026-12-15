import Testing
import Foundation

/// Plan R Task 1 (SVC-1): the umbrella's public names do not change while Plan R moves code (Global Constraint: never `public`
/// to make something compile; `package` instead). `Fixtures/public-surface.txt` lists every `public`/`open` declaration of the
/// umbrella (`BrahmaCore` and the targets it re-exports, `umbrellaTargets`) as `<kind> <Enclosing.Name>`,
/// one per line, sorted and without repeats: overloads share a line, and a declaration's file or target does not show, so a
/// move or a forwarder keeps the surface and a widened access adds a line. Read from the sources (comments and string
/// contents blanked), not from `swift package dump-symbol-graph`: the same names, in a unit-tier time.
@Suite(.scratch) struct PublicSurfaceTests {
    static let fixtureURL = PackageManifest.packageRoot.appending(path: "Tests/BrahmaCoreTests/Fixtures/public-surface.txt")
    static let regenerateCommand = "BRAHMA_REGEN_GOLDEN=1 swift test --filter PublicSurfaceTests/surfaceUnchanged"

    /// The umbrella: `BrahmaCore` and the targets it re-exports (an `@_exported import <Target>` in its sources: today
    /// `Exports.swift`), and theirs, recursively; only the package's own regular targets. Controller ruling 4 on Plan R rev 4:
    /// a target BrahmaCore merely depends on (the engine client, SVC-6) is not part of the umbrella's surface.
    static func umbrellaTargets(_ targets: [PackageManifest.Target], root: URL = PackageManifest.packageRoot) throws -> [PackageManifest.Target] {
        let byName = Dictionary(targets.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<String> = [], order: [PackageManifest.Target] = []
        func visit(_ name: String) throws {
            guard let t = byName[name], t.kind == .regular, seen.insert(name).inserted else { return }
            order.append(t)
            for (_, text) in try SafetyLint.sources(under: t.sourceDirectory, root: root) {
                try reexports(inCode: SourceLint.code(text)).forEach(visit)
            }
        }
        try visit("BrahmaCore")
        return order
    }

    static let reexport = try! NSRegularExpression(pattern: #"(?m)^\s*@_exported\s+import\s+(\w+)"#)

    /// The module names a file's code re-exports (`@_exported import X`).
    static func reexports(inCode code: String) -> [String] {
        let ns = code as NSString
        return reexport.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    static let modifier = #"(?:(?:public|open|private|fileprivate|internal|package|static|class|final|override|nonisolated|mutating|"#
        + #"nonmutating|convenience|required|indirect|lazy|weak|unowned|dynamic|optional|prefix|postfix|infix|consuming|borrowing)"#
        + #"(?:\([^)]*\))?\s+)*"#
    static let declaration = try! NSRegularExpression(pattern: #"^\s*(?:@[\w.]+(?:\([^)\n]*\))?\s+)*("# + modifier + #")"#
        + #"(struct|class|enum|actor|protocol|extension|typealias|func|init|var|let|subscript)\b[\s?!]*([^\s(<:{,]*)"#)

    /// `<kind> <Enclosing.Name>` for each public or open declaration in one file's code (comments and strings blanked).
    static func publicNames(inCode code: String) -> [String] {
        var out: [String] = []
        var depth = 0
        // `publicExtension`: a `public extension`, whose direct members are public unless they say otherwise.
        var contexts: [(name: String, depth: Int, publicExtension: Bool)] = []
        var pending: (name: String, publicExtension: Bool)?
        // Read segment by segment (code between `{`, `}`, `;` and line ends), so a declaration after a brace on the same line
        // (`struct Inner { public func f() {} }`) is read too.
        func read(_ segment: String) {
            let ns = segment as NSString
            guard let m = declaration.firstMatch(in: segment, range: NSRange(location: 0, length: ns.length)) else { return }
            let mods = ns.substring(with: m.range(at: 1)), kind = ns.substring(with: m.range(at: 2))
            var name = ns.substring(with: m.range(at: 3))
            if kind == "init" || kind == "subscript" { name = kind }
            let explicitPublic = mods.range(of: #"\b(public|open)\b(?!\()"#, options: .regularExpression) != nil
            let explicitOther = mods.range(of: #"\b(private|fileprivate|internal|package)\b(?!\()"#, options: .regularExpression) != nil
            let inPublicExtension = contexts.last.map { $0.publicExtension && $0.depth == depth } ?? false
            let isPublic = explicitPublic || (inPublicExtension && !explicitOther)
            if ["struct", "class", "enum", "actor", "protocol", "extension"].contains(kind) {
                pending = (name, kind == "extension" && explicitPublic)
            }
            if isPublic, kind != "extension", !name.isEmpty {
                out.append("\(kind) " + (contexts.map(\.name) + [name]).joined(separator: "."))
            }
        }
        var segment = ""
        for ch in code {
            guard ch == "{" || ch == "}" || ch == ";" || ch == "\n" else { segment.append(ch); continue }
            read(segment)
            segment = ""
            if ch == "{" {
                depth += 1
                if let p = pending { contexts.append((p.name, depth, p.publicExtension)); pending = nil }
            } else if ch == "}" {
                if contexts.last?.depth == depth { contexts.removeLast() }
                depth -= 1
            }
            // A type whose `{` never came on this line (a `where` clause, a wrapped conformance list) waits for the next `{`;
            // a protocol requirement or a typealias has none and is cleared by the next declaration.
        }
        read(segment)
        return out
    }

    /// The surface of the umbrella as the sources are now: sorted, without repeats.
    static func surface(root: URL = PackageManifest.packageRoot) throws -> [String] {
        var names = Set<String>()
        for target in try umbrellaTargets(try PackageManifest.targets(root: root), root: root) {
            for (_, text) in try SafetyLint.sources(under: target.sourceDirectory, root: root) {
                names.formUnion(publicNames(inCode: SourceLint.code(text)))
            }
        }
        return names.sorted()
    }

    @Test func surfaceUnchanged() throws {
        let now = try Self.surface().joined(separator: "\n") + "\n"
        if ProcessInfo.processInfo.environment["BRAHMA_REGEN_GOLDEN"] == "1" {
            try Data(now.utf8).write(to: Self.fixtureURL)
            return
        }
        let golden = try String(contentsOf: Self.fixtureURL, encoding: .utf8)
        let was = Set(golden.split(separator: "\n").map(String.init)), is_ = Set(now.split(separator: "\n").map(String.init))
        #expect(is_.subtracting(was).sorted() == [], "public names added (use `package`); intended: \(Self.regenerateCommand)")
        #expect(was.subtracting(is_).sorted() == [], "public names removed (a forwarder keeps a moved name); intended: \(Self.regenerateCommand)")
    }

    @Test func umbrellaCoversItsLayers() throws {
        let names = try Self.umbrellaTargets(try PackageManifest.targets()).map(\.name)
        #expect(names.first == "BrahmaCore" && names.contains("BrahmaSafety"), "\(names)")
        #expect(!names.contains("BrahmaKeychain") && !names.contains("BrahmaAppModel") && !names.contains("BrahmaTestSupport"))
        #expect(!names.contains("BrahmaEngineClient") && !names.contains("BrahmaService"), "not re-exported: not the umbrella's surface")
    }

    /// Ruling 4: the umbrella follows `@_exported import`, not the dependency list.
    @Test func umbrellaFollowsReexportsOnly() throws {
        let root = try tempDir()
        func write(_ path: String, _ text: String) throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("Sources/BrahmaCore/Exports.swift", "// @_exported import Commented\n@_exported import Low\nimport Client\n")
        try write("Sources/Low/Low.swift", "@_exported import Lower\npublic struct L {}\n")
        try write("Sources/Lower/Lower.swift", "public struct M {}\n")
        try write("Sources/Client/Client.swift", "public struct C {}\n")
        let targets = ["BrahmaCore", "Low", "Lower", "Client"].map {
            PackageManifest.Target(name: $0, kind: .regular, path: nil, dependencies: $0 == "BrahmaCore" ? ["Low", "Client"] : [])
        }
        #expect(try Self.umbrellaTargets(targets, root: root).map(\.name) == ["BrahmaCore", "Low", "Lower"])
    }

    @Test func declarationsAreRead() {
        let code = """
            public struct A: Sendable {
                public init(x: Int) {}
                public private(set) var count = 0
                package var hidden = 1
                public static func == (l: A, r: A) -> Bool { true }
                struct Inner { public func f() {} }
                @MainActor public final class Box<T> where T: Sendable
                {
                    open func g<U>(_ u: U) {}
                }
            }
            extension A { public func h() {} }
            public extension A {
                func implicit() {}
                internal func notPublic() {}
                private(set) var stillPublic: Int { 1 }
                struct Nested { func memberStaysInternal() {} }
            }
            public typealias Alias = A
            class Plain { func p() {} }
            """
        #expect(Self.publicNames(inCode: code) == [
            "struct A", "init A.init", "var A.count", "func A.==", "func A.Inner.f", "class A.Box", "func A.Box.g",
            "func A.h", "func A.implicit", "var A.stillPublic", "struct A.Nested", "typealias Alias",
        ])
    }
}
