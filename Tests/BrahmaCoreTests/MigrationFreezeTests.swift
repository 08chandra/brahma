import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaTestSupport

/// DB-1 Task 2 (spec §5.2): a registered migration is frozen, so it may call no live code, whose later changes would
/// change what an old migration does on an old database. Static lint over `Sources/BrahmaCore/Store/Migrations*.swift`.
@Suite(.scratch) struct MigrationFreezeTests {
    /// Spec §5.2's list: GRDB's, the standard library's and the module's own migration types, plus `GRDB` and `Foundation`
    /// (imports).
    static let allowed: Set<String> = [
        "Database", "DatabaseMigrator", "Row", "ColumnType", "DatabaseValueConvertible", "Configuration",
        "String", "Int", "Int64", "Double", "Bool", "Set", "Array", "Dictionary", "Date", "Error", "CustomStringConvertible",
        "Self", "Migrations", "MigrationRefused", "GRDB", "Foundation",
    ]
    /// Live symbols already called by shipped migrations. Extended only by a controller ruling.
    static let grandfathered: Set<String> = ["TaintHistory"]

    static func migrationFiles() throws -> [(path: String, text: String)] {
        try EngineGitGuardTests.sources(under: "Sources/BrahmaCore/Store").filter {
            URL(fileURLWithPath: $0.path).lastPathComponent.hasPrefix("Migrations")
        }
    }

    /// The capitalized identifiers of `source`'s code: comments and string literals removed, but the code inside a string
    /// interpolation (`\( … )`) kept, since it runs.
    static func codeTokens(_ source: String) -> Set<String> {
        let code = stripLiterals(Array(source))
        let regex = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#)
        let ns = code as NSString
        return Set(regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) })
    }

    /// F7: the module's lowercase live symbols a migration could call without naming a capitalized type: free functions and
    /// top-level constants, and the members of the module's extensions on the allowed types (`Database`, `String`, …).
    static func liveLowercaseSymbols(_ files: [(path: String, text: String)]) -> Set<String> {
        let decl = try! NSRegularExpression(pattern: #"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|private|fileprivate|nonisolated(?:\(unsafe\))?|static|class|final|mutating|@discardableResult)\s+)*(?:func|var|let)\s+([a-z_][A-Za-z0-9_]*)"#)
        let ext = try! NSRegularExpression(pattern: #"^(?:(?:public|internal|private|fileprivate)\s+)*extension\s+([A-Za-z_][A-Za-z0-9_]*)"#)
        var out: Set<String> = []
        for file in files where !URL(fileURLWithPath: file.path).lastPathComponent.hasPrefix("Migrations") {
            var inAllowedExtension = false
            for line in stripLiterals(Array(file.text)).components(separatedBy: "\n") {
                let ns = line as NSString
                let whole = NSRange(location: 0, length: ns.length)
                if let m = ext.firstMatch(in: line, range: whole) {
                    inAllowedExtension = allowed.contains(ns.substring(with: m.range(at: 1))); continue
                }
                if line.hasPrefix("}") { inAllowedExtension = false; continue }
                let topLevel = !line.hasPrefix(" ")
                let member = inAllowedExtension && line.hasPrefix("    ") && !line.hasPrefix("     ")
                guard topLevel || member else { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let tns = trimmed as NSString
                if let m = decl.firstMatch(in: trimmed, range: NSRange(location: 0, length: tns.length)) {
                    out.insert(tns.substring(with: m.range(at: 1)))
                }
            }
        }
        return out
    }

    /// The lowercase identifiers `source`'s code uses (comments and literals removed): every member `.name`, and every bare
    /// `name` (a call `name(`, a trailing-closure call `name { }`, a reference `let f = name`) that the source does not declare
    /// itself (`let`/`var`/`func`/`case` names, tuple bindings, `for` variables, closure and function parameters). An
    /// argument label (`name:`) is not a use.
    static func lowercaseUses(_ source: String) -> Set<String> {
        let code = stripLiterals(Array(source))
        let ns = code as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func captures(_ pattern: String) -> [String] {
            try! NSRegularExpression(pattern: pattern).matches(in: code, range: whole).compactMap { m in
                m.range(at: 1).location == NSNotFound ? nil : ns.substring(with: m.range(at: 1))
            }
        }
        let ident = #"[a-z_][A-Za-z0-9_]*"#
        func identifiers(inList list: String) -> [String] {
            list.split(separator: ",").compactMap { part in
                // `label name: Type` / `name: Type` / `name`: the binding is the last word before any `:`.
                let head = part.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
                let word = head.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).last.map(String.init) ?? ""
                return word.range(of: "^" + ident + "$", options: .regularExpression) == nil ? nil : word
            }
        }
        let members = Set(captures(#"\.\s*("# + ident + ")"))
        let bare = Set(captures(#"(?<![.\w])("# + ident + #")\b(?!\s*:(?!:))"#))
        var declared = Set(captures(#"\b(?:let|var|func|case)\s+("# + ident + ")"))
        declared.formUnion(captures(#"\bfor\s+(?:case\s+)?(?:let\s+)?("# + ident + #")\s+in\b"#))
        for list in captures(#"\b(?:let|var)\s*\(([^)]*)\)"#) + captures(#"\{\s*\(?([a-z_][A-Za-z0-9_,\s]*)\)?\s+in\b"#)
            + captures(#"\bfunc\s+\w+\s*(?:<[^>]*>)?\(([^)]*)\)"#) {
            declared.formUnion(identifiers(inList: list))
        }
        return members.union(bare.subtracting(declared))
    }

    /// `chars` with `//` and `/* */` comments and the text of `"…"` and `"""…"""` literals replaced by spaces.
    private static func stripLiterals(_ chars: [Character]) -> String {
        var out = ""
        var i = 0
        func at(_ k: Int, _ s: String) -> Bool {
            let p = Array(s)
            return k + p.count <= chars.count && Array(chars[k..<k + p.count]) == p
        }
        /// Skips a string literal starting at `i` (on its opening quote), appending only its interpolations' code.
        func skipString() {
            let delimiter = at(i, "\"\"\"") ? "\"\"\"" : "\""
            i += delimiter.count
            out += " "
            while i < chars.count {
                if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "(" {
                    // Interpolation: the code up to the matching parenthesis, nested strings stripped.
                    i += 2
                    var depth = 1
                    out += " ("
                    while i < chars.count && depth > 0 {
                        if chars[i] == "\"" { skipString(); continue }
                        if chars[i] == "(" { depth += 1 }
                        if chars[i] == ")" { depth -= 1 }
                        out.append(chars[i])
                        i += 1
                    }
                    continue
                }
                if chars[i] == "\\" { i += 2; continue }
                if at(i, delimiter) { i += delimiter.count; out += " "; return }
                if chars[i] == "\n" { out += "\n" }
                i += 1
            }
        }
        while i < chars.count {
            if at(i, "//") {
                while i < chars.count && chars[i] != "\n" { i += 1 }
            } else if at(i, "/*") {
                while i < chars.count && !at(i, "*/") { i += 1 }
                i += 2
                out += " "
            } else if chars[i] == "\"" {
                skipString()
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    @Test func migrationsCallNoLiveCode() throws {
        let files = try Self.migrationFiles()
        #expect(files.contains { $0.path == "Sources/BrahmaCore/Store/Migrations.swift" })
        for file in files {
            let offenders = Self.codeTokens(file.text).subtracting(Self.allowed).subtracting(Self.grandfathered)
            for token in offenders.sorted() {
                Issue.record("\(file.path): migration code names \(token), which is live code; use a literal or a migration-local copy")
            }
        }
    }

    /// F7: a lowercase live call (a free function, or the module's extension on `Database` / `String`) is live code too.
    @Test func migrationsCallNoLowercaseLiveCode() throws {
        // Plan R: the module's code, wherever a move put it (BrahmaCore and every target split out of it).
        let module = try MovedPaths.targetRoots(of: "Sources/BrahmaCore").flatMap { try EngineGitGuardTests.sources(under: $0) }
        let live = Self.liveLowercaseSymbols(module)
        #expect(live.contains("leftPadded") && live.contains("closeDescriptor"), "the scan finds the module's symbols: \(live.sorted())")
        for file in try Self.migrationFiles() {
            for name in Self.lowercaseUses(file.text).intersection(live).sorted() {
                Issue.record("\(file.path): migration code calls \(name), which is live code; use a literal or a migration-local copy")
            }
        }
    }

    @Test func lintCatchesLowercaseLiveCall() {
        let module: [(path: String, text: String)] = [
            ("Sources/BrahmaCore/X.swift",   // synthetic-path: a planted module, never read from disk
             """
                func helper(_ x: Int) -> Int { x }
                public let table = "t"
                package func pkgHelper() {}
                func closureHelper(_ body: () -> Int) -> Int { body() }
                extension Database {
                    func liveInsert() throws {}
                    static func liveStatic() {}
                    final func liveFinal() {}
                    class func liveClass() {}
                }
                extension String {
                    var shouted: String { uppercased() }
                }
                extension Agent {
                    func notAllowedType() {}
                }
                """),
            ("Sources/BrahmaCore/Store/Migrations+X.swift", "func migrationLocal() {}"),   // synthetic-path: planted, as above
        ]
        let live = Self.liveLowercaseSymbols(module)
        #expect(live == ["helper", "table", "pkgHelper", "closureHelper", "liveInsert", "liveStatic", "liveFinal", "liveClass", "shouted"])
        let migration = #"m.registerMigration("x") { db in try db.liveInsert(); _ = helper(1); _ = "a".shouted; _ = Database.liveStatic; try db.execute(sql: "helper(2)") }"#
        #expect(Self.lowercaseUses(migration).intersection(live) == ["liveInsert", "helper", "shouted", "liveStatic"])
        // A trailing-closure call and a bare reference are uses too.
        let more = #"m.registerMigration("y") { db in _ = closureHelper { 1 }; let f = pkgHelper; f() }"#
        #expect(Self.lowercaseUses(more).intersection(live) == ["closureHelper", "pkgHelper"])
        // A name the migration declares itself (a local, a parameter, a loop variable) or uses as a label is not live code.
        let local = #"""
            func copy(_ table: String, helper: Int) { _ = table; _ = helper }
            m.registerMigration("z") { db in let liveFinal = 1; _ = liveFinal; for liveClass in [1] { _ = liveClass }; _ = f(table: 1) }
            """#
        #expect(Self.lowercaseUses(local).intersection(live).isEmpty, "\(Self.lowercaseUses(local).intersection(live))")
    }

    @Test func migrationIdentifiersAreUnique() throws {
        let identifiers = Migrations.migrator().migrations
        #expect(Set(identifiers).count == identifiers.count)
        let registered = try Self.migrationFiles().map { $0.text.components(separatedBy: "registerMigration(\"").count - 1 }
            .reduce(0, +)
        #expect(registered == identifiers.count, "a registerMigration call in Migrations*.swift is never reached by migrator()")
    }

    @Test func lintCatchesLiveCall() {
        #expect(Self.codeTokens(#"m.registerMigration("x") { db in _ = Store.now() }"#) == ["Store"])
        // Comments and literals are not code; an interpolation is.
        #expect(Self.codeTokens("// Store.now()\nlet s = \"Store \\(LandingMode.local) Other\"") == ["LandingMode"])
    }
}
