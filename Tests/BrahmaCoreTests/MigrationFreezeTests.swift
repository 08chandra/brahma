import Testing
import Foundation
@testable import BrahmaCore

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
