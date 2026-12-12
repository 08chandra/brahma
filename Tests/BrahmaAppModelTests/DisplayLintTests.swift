import Testing
import Foundation

/// Plan G (spec §6.9): the source scan that freezes every raw draw path in the app. Each rule counts its hits per file; the
/// counts may only fall (`Fixtures/display-lint-baseline.json`, shrink-only and sticky), and G12 brings every rule but
/// `modelStrings` to zero. Comments are blanked first (string literals kept, so a `//` inside a literal is not a comment);
/// an `// engine-text: <reason>` line is counted by `escape` before blanking.
enum DisplayLint {
    enum Rule: String, CaseIterable, Sendable {
        case verbatim, textInit, modifier, titleInit, pasteboard, notification, rawSearch, privateGate, modelStrings, escape

        /// The source folders the rule scans.
        var scopes: [String] {
            switch self {
            case .verbatim, .textInit, .modifier, .titleInit, .pasteboard, .notification: ["Sources/BrahmaApp"]
            case .rawSearch, .privateGate, .modelStrings: ["Sources/BrahmaAppModel"]
            case .escape: ["Sources/BrahmaApp", "Sources/BrahmaAppModel"]
            }
        }
    }

    /// Owner decision 8: at most this many `// engine-text:` escapes when G12 lands.
    static let escapeCap = 25

    /// The only file allowed a non-literal `Text(verbatim:)` and `setString(` (spec §6.3).
    static let gatedFile = "Sources/BrahmaApp/Theme/Gated.swift"

    /// Files whose private value read serves a **write** or a share, never a draw (spec §6.4): a write must use the values read
    /// in its own transaction. Each entry is justified where it is added (G0 seeds the one the spec names; G2 reviews the rest).
    static let writePathAllowlist: Set<String> = [
        "Sources/BrahmaAppModel/Changes/ReviewDraft.swift",   // the review draft's scan before it is written (spec §6.4)
        // G2: a Handbook page's save checks the owner's text against the values read for that write (FW-B6-3b), and never draws.
        "Sources/BrahmaAppModel/Handbook/HandbookModel+Save.swift",
    ]

    /// A string literal standing alone as an argument: no interpolation, followed by `)` or `,`.
    static let literalArg = #""(?:[^"\\\n]|\\[^(])*"\s*[),]"#

    static func pattern(_ rule: Rule) -> String {
        switch rule {
        case .verbatim:
            return #"(?<![\w.])Text\s*\(\s*verbatim\s*:\s*+(?!"# + literalArg + ")"
        case .textInit:
            // `Text(` with a first argument that is neither a lone literal nor a labelled one (`verbatim:` is its own rule;
            // `shown:` is the gated overload).
            return #"(?<![\w.])Text\s*\(\s*+(?![A-Za-z_]\w*\s*:)(?!\))(?!"# + literalArg + ")"
        case .modifier:
            return #"\.\s*(?:help|accessibilityLabel|accessibilityValue|navigationTitle|alert|confirmationDialog)\s*\(\s*+(?!\))(?!"#
                + literalArg + ")"
        case .titleInit:
            return #"(?<![\w.])(?:Button|Label|Toggle|Picker|Menu|Section|LabeledContent|Link)\s*\(\s*+(?![A-Za-z_]\w*\s*:)(?!\))(?!"#
                + literalArg + ")"
        case .pasteboard:
            return #"\bsetString\s*\("#
        case .notification:
            return #"\bcontent\s*\.\s*(?:title|body|subtitle)\s*="#
        case .rawSearch:
            return #"MemoryIndex\s*\([^()]*\)\s*\.\s*search\s*\("#
        case .privateGate:
            return #"GlobalSearch\s*\.\s*TextGate\s*\(|\bknownSecretValues\s*\("#
        case .modelStrings:
            return #"(?m)^[ \t]*public(?:\s+(?:internal|private)\(set\))?(?:\s+(?:static|nonisolated))*\s+(?:var|let)\s+\w+\s*:\s*(?:String\??|\[String\])\s*(?:[={]|$)"#
        case .escape:
            return #"//\s*engine-text:"#
        }
    }

    /// The code of `text` with every comment blanked (lengths and line breaks kept); string literals are skipped, so a `//` in
    /// a URL literal is not taken for a comment.
    static func code(_ text: String) -> String {
        var out = Array(text.unicodeScalars)
        var i = 0
        let n = out.count
        func at(_ k: Int) -> Unicode.Scalar? { k < n ? out[k] : nil }
        while i < n {
            let c = out[i]
            if c == "/", at(i + 1) == "/" {
                while i < n, out[i] != "\n" { out[i] = " "; i += 1 }
            } else if c == "/", at(i + 1) == "*" {
                while i < n, !(out[i] == "*" && at(i + 1) == "/") { if out[i] != "\n" { out[i] = " " }; i += 1 }
                if i < n { out[i] = " "; if i + 1 < n { out[i + 1] = " " }; i += 2 }
            } else if c == "#", at(i + 1) == "#" || at(i + 1) == "\"" {
                // A raw string `#"…"#` (any number of `#`): no escapes; it ends at `"` plus as many `#`.
                var hashes = 0
                while at(i + hashes) == "#" { hashes += 1 }
                guard at(i + hashes) == "\"" else { i += hashes; continue }
                i += hashes + 1
                while i < n {
                    if out[i] == "\"", (0..<hashes).allSatisfy({ at(i + 1 + $0) == "#" }) { i += 1 + hashes; break }
                    i += 1
                }
            } else if c == "\"" {
                let triple = at(i + 1) == "\"" && at(i + 2) == "\""
                i += triple ? 3 : 1
                while i < n {
                    if out[i] == "\\" { i += 2; continue }
                    if triple, out[i] == "\"", at(i + 1) == "\"", at(i + 2) == "\"" { i += 3; break }
                    if !triple, out[i] == "\"" || out[i] == "\n" { i += 1; break }
                    i += 1
                }
            } else {
                i += 1
            }
        }
        return String(String.UnicodeScalarView(out))
    }

    /// The 1-based lines of `rule`'s hits in `text` (one file's source).
    static func hits(_ rule: Rule, in text: String) -> [Int] {
        if rule == .escape {
            return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .filter { $0.element.range(of: pattern(.escape), options: .regularExpression) != nil }.map { $0.offset + 1 }
        }
        let code = code(text)
        let regex = try! NSRegularExpression(pattern: pattern(rule))
        let ns = code as NSString
        var lines: [Int] = []
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for m in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            if rule == .rawSearch, callHasVisibleText(ns, from: m.range.location + m.range.length) { continue }
            let line = ns.substring(to: m.range.location).filter { $0 == "\n" }.count + 1
            if rule == .modelStrings, line - 1 < rawLines.count, rawLines[line - 1].contains("// not drawn") { continue }
            lines.append(line)
        }
        return lines
    }

    /// Whether the call whose argument list opens just before `start` passes `text: .visible(`.
    static func callHasVisibleText(_ code: NSString, from start: Int) -> Bool {
        var depth = 1
        var k = start
        while k < code.length, depth > 0 {
            let ch = code.character(at: k)
            if ch == 0x28 { depth += 1 } else if ch == 0x29 { depth -= 1 }
            k += 1
        }
        let args = code.substring(with: NSRange(location: start, length: k - start))
        return args.range(of: #"\btext\s*:\s*\.\s*visible\s*\("#, options: .regularExpression) != nil
    }

    static let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let baselineURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/display-lint-baseline.json")

    static func sources(under dir: String, root: URL) throws -> [(path: String, text: String)] {
        let base = root.appending(path: dir)
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        var out: [(String, String)] = []
        let rootPath = root.standardizedFileURL.path
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            out.append((String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1)), try String(contentsOf: url, encoding: .utf8)))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Rule → file → hit lines, for every rule over its scope (exemptions applied).
    static func scanLines(root: URL = packageRoot) throws -> [Rule: [String: [Int]]] {
        var out: [Rule: [String: [Int]]] = [:]
        for rule in Rule.allCases {
            var files: [String: [Int]] = [:]
            for scope in rule.scopes {
                for (path, text) in try sources(under: scope, root: root) {
                    if path == gatedFile, [.verbatim, .pasteboard].contains(rule) { continue }
                    // The gate's own types (`Shown`, `EngineText`, `ShownRows`): their `String` is the gated output (G1).
                    if rule == .modelStrings, path.hasPrefix("Sources/BrahmaAppModel/Display/") { continue }
                    if rule == .privateGate, path.hasPrefix("Sources/BrahmaAppModel/Display/") || writePathAllowlist.contains(path) {
                        continue
                    }
                    let lines = hits(rule, in: text)
                    if !lines.isEmpty { files[path] = lines }
                }
            }
            out[rule] = files
        }
        return out
    }

    /// Rule → file → count.
    static func scan(root: URL = packageRoot) throws -> [Rule: [String: Int]] {
        try scanLines(root: root).mapValues { $0.mapValues(\.count) }
    }

    static func json(_ counts: [Rule: [String: Int]]) -> String {
        var dict: [String: [String: Int]] = [:]
        for rule in Rule.allCases { dict[rule.rawValue] = counts[rule] ?? [:] }
        let data = try! JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    static func baseline() throws -> [Rule: [String: Int]] {
        let data = try Data(contentsOf: baselineURL)
        let raw = try JSONDecoder().decode([String: [String: Int]].self, from: data)
        var out: [Rule: [String: Int]] = [:]
        for (k, v) in raw { if let r = Rule(rawValue: k) { out[r] = v } }
        return out
    }

    /// The non-literal draw sites (spec header's measure: `verbatim` + `modifier` + `textInit` + `titleInit`).
    static func drawSiteCount(_ counts: [Rule: [String: Int]]) -> Int {
        [Rule.verbatim, .modifier, .textInit, .titleInit].reduce(0) { $0 + (counts[$1]?.values.reduce(0, +) ?? 0) }
    }
}

@Suite(.scratch) struct DisplayLintTests {
    @Test func noRuleExceedsBaseline() throws {
        let baseline = try DisplayLint.baseline()
        let lines = try DisplayLint.scanLines()
        var over: [String] = []
        for rule in DisplayLint.Rule.allCases {
            for (file, hits) in lines[rule] ?? [:] where hits.count > (baseline[rule]?[file] ?? 0) {
                over.append("\(rule.rawValue): \(file) has \(hits.count) > \(baseline[rule]?[file] ?? 0), at lines \(hits)")
            }
        }
        #expect(over.isEmpty, Comment(rawValue: over.joined(separator: "\n")))
    }

    @Test func baselineHasNoSlack() throws {
        let baseline = try DisplayLint.baseline()
        let counts = try DisplayLint.scan()
        var slack: [String] = []
        for rule in DisplayLint.Rule.allCases {
            let base = baseline[rule] ?? [:]
            for (file, allowed) in base where (counts[rule]?[file] ?? 0) < allowed {
                slack.append("\(rule.rawValue): \(file) has \(counts[rule]?[file] ?? 0) < \(allowed)")
            }
        }
        if !slack.isEmpty {
            if let path = ProcessInfo.processInfo.environment["DISPLAY_LINT_WRITE"] {
                try DisplayLint.json(counts).write(toFile: path, atomically: true, encoding: .utf8)
            }
            Issue.record(Comment(rawValue: "The lint shrank: lower the baseline (sticky).\n" + slack.joined(separator: "\n")
                + "\nNew baseline:\n" + DisplayLint.json(counts)))
        }
    }

    /// FW-B6-9 (2) style: each rule sees through spacing and line breaks, and leaves literals alone.
    @Test func rulesCatchSpacedAndWrappedForms() {
        func hit(_ rule: DisplayLint.Rule, _ s: String) -> Bool { !DisplayLint.hits(rule, in: s).isEmpty }
        #expect(hit(.verbatim, "Text( verbatim: x)"))
        #expect(hit(.verbatim, "Text(verbatim:\n x)"))
        #expect(hit(.verbatim, #"Text(verbatim: "a \(x)")"#))
        #expect(hit(.verbatim, #"Text(verbatim: "a" + x)"#))
        #expect(!hit(.verbatim, #"Text(verbatim: "LITERAL")"#))
        #expect(!hit(.verbatim, #"Text(verbatim: "https://example.com")"#), "a // in a literal is no comment")
        #expect(!hit(.verbatim, "// Text(verbatim: x)"))
        #expect(!hit(.verbatim, "GatedText(verbatim: x)"))
        #expect(hit(.modifier, ".help (x)"))
        #expect(hit(.modifier, ".help(\n  row.reviewFlags.joined())"))
        #expect(hit(.modifier, ".accessibilityLabel(name)"))
        #expect(!hit(.modifier, #".help("Literal")"#))
        #expect(hit(.textInit, "Text(name)"))
        #expect(hit(.textInit, #"Text("hello \(name)")"#))
        #expect(!hit(.textInit, #"Text("Hello")"#))
        #expect(!hit(.textInit, "Text(verbatim: x)"))
        #expect(!hit(.textInit, "Text(shown: x)"))
        #expect(hit(.titleInit, "Button(title) { }"))
        #expect(hit(.titleInit, "Label(\n name, systemImage: \"x\")"))
        #expect(!hit(.titleInit, #"Button("Save") { }"#))
        #expect(!hit(.titleInit, "Button(action: go) { }"))
        #expect(hit(.rawSearch, "MemoryIndex(store: s)\n .search(companyId: c, scope: .owner, query: q, now: n)"))
        #expect(hit(.rawSearch, "MemoryIndex(store: s) . search (companyId: c)"))
        #expect(!hit(.rawSearch, "MemoryIndex(store: s).search(companyId: c, query: q, now: n, text: .visible(gate))"))
        #expect(!hit(.rawSearch, "MemoryIndex(store: s).gatedSearch(companyId: c, gate: g)"))
        #expect(hit(.pasteboard, "NSPasteboard.general\n.setString(s, forType: .string)"))
        #expect(hit(.notification, "content.body = notice.body"))
        #expect(hit(.privateGate, "GlobalSearch .TextGate(knownValues: k)"))
        #expect(hit(.privateGate, "try store.knownSecretValues(companyId: c, vault: v)"))
        #expect(hit(.modelStrings, "    public var title: String"))
        #expect(hit(.modelStrings, "    public internal(set) var error: String?"))
        #expect(hit(.modelStrings, "    public let flags: [String] = []"))
        #expect(!hit(.modelStrings, "    public var id: String // not drawn"))
        #expect(!hit(.modelStrings, "    var title: String"))
        #expect(hit(.escape, "Text(verbatim: x) // engine-text: a count"))
    }

    /// The live scan still sees the sites the spec names (spec §7).
    @Test func scanFindsKnownSites() throws {
        let counts = try DisplayLint.scan()
        #expect(counts[.verbatim]?["Sources/BrahmaApp/Views/Preview/PreviewPane.swift"] ?? 0 > 0)
        #expect(counts[.verbatim]?["Sources/BrahmaApp/Views/BacklogView.swift"] ?? 0 > 0)
        #expect(counts[.modifier]?["Sources/BrahmaApp/Views/BacklogView.swift"] ?? 0 > 0)
        #expect(counts[.pasteboard]?["Sources/BrahmaApp/Views/HumanTaskCardView.swift"] ?? 0 > 0)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Search/SearchModel.swift"] ?? 0 > 0)
        // G2: the Handbook and the digest draw through the app's gate; neither builds one of its own.
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Handbook/HandbookModel.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Owner/DigestModel.swift"] == nil)
        #expect(DisplayLint.escapeCap == 25)
    }
}
