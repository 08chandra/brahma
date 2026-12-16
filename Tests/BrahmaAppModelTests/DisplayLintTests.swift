import Testing
import Foundation
import BrahmaTestSupport

/// Plan G (spec §6.9): the source scan that freezes every raw draw path in the app. Each rule counts its hits per file; the
/// counts may only fall (`Fixtures/display-lint-baseline.json`, shrink-only and sticky), and G12 brings every rule but
/// `modelStrings` to zero. Comments are blanked first (string literals kept, so a `//` inside a literal is not a comment);
/// an `// engine-text: <reason>` line is counted by `escape` before blanking.
enum DisplayLint {
    enum Rule: String, CaseIterable, Sendable {
        case verbatim, textInit, modifier, titleInit, pasteboard, notification, rawSearch, privateGate, modelStrings, escape
        /// G fix round 1 (S1): a `DisplayGate` made in the app (its initializers are internal to `BrahmaAppModel`).
        case gateInit
        /// G fix round 1 (S2): a `ThemeText.raw`/`.engine` made from a `String` that is not a lone literal (either draws any
        /// string ungated).
        case themeString
        /// G fix round 1 (S4): a deprecated `String` overload of a theme component (the G3–G11 work list), declared.
        case deprecatedOverload
        /// G7b (Ruling G-R7b): a string drawn by the SpriteKit chart or its AppKit host without a `Shown`: an `SKLabelNode`, a
        /// `.text`/`.attributedText`/`.toolTip` assignment, or an `NSAttributedString` or menu title made from anything but a
        /// `shown.text`/`title.text` (`LabelTextures.text(_: Shown, …)` is the one texture path). Zero, and stays zero.
        case spriteText
        /// Plan G final fix wave (MUST 1): a raw `String` property of a BrahmaCore type (`HumanTaskField.label`, agent-written)
        /// passed straight in as a view's title or text (`TextField(field.label, …)`, `Text(verbatim: x.title)`), labelled or
        /// not. `modelStrings` sees only BrahmaAppModel's properties; this sees Core's at the draw site. Zero, and stays zero.
        case coreStrings

        /// The source folders the rule scans.
        var scopes: [String] {
            switch self {
            case .verbatim, .textInit, .modifier, .titleInit, .pasteboard, .notification, .gateInit, .themeString, .deprecatedOverload,
                 .coreStrings:
                ["Sources/BrahmaApp"]
            case .rawSearch, .privateGate, .modelStrings: ["Sources/BrahmaAppModel"]
            case .escape: ["Sources/BrahmaApp", "Sources/BrahmaAppModel"]
            case .spriteText: ["Sources/BrahmaMapKit"]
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
            // G12a: a `shown:` argument (the gated overloads in `Gated.swift`) or a `Text(shown:` one is gated.
            return #"\.\s*(?:help|accessibilityLabel|accessibilityValue|navigationTitle|alert|confirmationDialog)\s*\(\s*+(?!\))(?!shown\s*:)(?!Text\s*\(\s*shown\s*:)(?!"#
                + literalArg + ")"
        case .titleInit:
            // Fix wave (MUST 1): the text inputs and the other titled controls too (a field's title is its accessibility label).
            return #"(?<![\w.])(?:Button|Label|Toggle|Picker|Menu|Section|LabeledContent|Link|TextField|SecureField|Stepper|DatePicker)\s*\(\s*+(?![A-Za-z_]\w*\s*:)(?!\))(?!"#
                + literalArg + ")"
        case .pasteboard:
            return #"\bsetString\s*\("#
        case .notification:
            return #"\bcontent\s*\.\s*(?:title|body|subtitle)\s*="#
        case .rawSearch:
            return #"MemoryIndex\s*\([^()]*\)\s*\.\s*search\s*\("#
        case .privateGate:
            // Ruling G-R (a): a gate made from raw values in a model file is a private gate too.
            return #"GlobalSearch\s*\.\s*TextGate\s*\(|\bknownSecretValues\s*\(|(?<![\w.])DisplayGate\s*(?:\.\s*init\s*)?\(\s*knownValues"#
        case .modelStrings:
            return #"(?m)^[ \t]*public(?:\s+(?:internal|private)\(set\))?(?:\s+(?:static|nonisolated))*\s+(?:var|let)\s+\w+\s*:\s*(?:String\??|\[String\])\s*(?:[={]|$)"#
        case .escape:
            // G fix round 1: a `// not drawn` exemption of `modelStrings` is an escape too, under the same cap.
            return #"//\s*(?:engine-text:|not drawn)"#
        case .gateInit:
            return #"(?<![\w.])DisplayGate\s*(?:\.\s*init\s*)?\("#
        case .themeString:
            // G10–G12a fix round 1 (MUST 3): `ThemeText` has no `String` case; a `.raw(` of anything (a literal too) is a hit.
            // `.engine(EngineWords(…))` is typed: `EngineWords` is made only from a literal or an `EngineText`.
            return #"(?:(?<![\w.])|(?<=ThemeText))\.\s*(?:raw\s*\(\s*+(?!let\b|var\b)|engine\s*\(\s*+(?!let\b|var\b)(?!EngineWords\s*\()(?!"# + literalArg + "))"
        case .spriteText:
            // Re-review minor: no exemption by variable name; the few sites that draw a `Shown`'s text are listed one by one
            // (`spriteTextSites`).
            return #"SKLabelNode\s*\(|\.\s*(?:text|attributedText|toolTip|attributedTitle)\s*=(?!=)|(?:NSAttributedString\s*\(\s*string|super\s*\.\s*init\s*\(\s*title|NSMenuItem\s*\(\s*title)\s*:|(?<![\w.])AttributedString\s*\("#
        case .coreStrings:
            // A view init whose first argument (unlabelled, or labelled but not `shown:`) is a member access ending in a name
            // BrahmaCore declares as a public `String` property (not a call).
            let names = coreStringNames.sorted().joined(separator: "|")
            return #"(?<![\w.])(?:Text|Button|Label|TextField|SecureField|Toggle|Picker|Stepper|DatePicker|Menu|Section|LabeledContent|Link|GroupBox|DisclosureGroup)\s*\(\s*+(?:(?!shown\s*:)[A-Za-z_]\w*\s*:\s*)?[A-Za-z_]\w*(?:\s*\??\s*\.\s*\w+)*?\s*\??\s*\.\s*(?:"#
                + names + #")\b(?!\s*\()"#
        case .deprecatedOverload:
            return #"@available\s*\(\s*\*\s*,\s*deprecated\s*,\s*message\s*:\s*"draw company text as Shown"#
        }
    }

    /// Fix wave (MUST 1): the names of BrahmaCore's public `String`, `String?` and `[String]` properties (`modelStrings`'
    /// declaration shape, over `Sources/BrahmaCore`).
    static let coreStringNames: Set<String> = {
        let decl = try! NSRegularExpression(pattern: #"(?m)^[ \t]*public(?:\s+(?:internal|private)\(set\))?(?:\s+(?:static|nonisolated))*\s+(?:var|let)\s+(\w+)\s*:\s*(?:String\??|\[String\])\s*(?:[={]|$)"#)
        var names: Set<String> = []
        // Plan R: BrahmaCore and every target split out of it (`MovedPaths.targetRoots`): a model type moved to BrahmaModel
        // keeps its public names in the set. Plan R Task 14: and the engine client's (the app draws its status report).
        let roots = MovedPaths.targetRoots(of: "Sources/BrahmaCore") + ["Sources/BrahmaEngineClient", "Sources/BrahmaService"]
        for (_, text) in roots.flatMap({ (try? sources(under: $0, root: packageRoot)) ?? [] }) {
            let code = code(text)
            for m in decl.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                names.insert((code as NSString).substring(with: m.range(at: 1)))
            }
        }
        return names
    }()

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
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory) else { throw MissingSourcePath(path: dir) }
        // A scope may name one file (a file `MovedPaths.expanded` moved out of a scanned directory).
        if !isDirectory.boolValue {
            return base.pathExtension == "swift" ? [(dir.hasSuffix("/") ? String(dir.dropLast()) : dir, try String(contentsOf: base, encoding: .utf8))] : []
        }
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
                    if path == gatedFile, [.verbatim, .pasteboard, .coreStrings].contains(rule) { continue }
                    // The gate's own types (`Shown`, `EngineText`, `ShownRows`): their `String` is the gated output (G1).
                    if rule == .modelStrings, path.hasPrefix("Sources/BrahmaAppModel/Display/") { continue }
                    if rule == .privateGate, path.hasPrefix("Sources/BrahmaAppModel/Display/") || writePathAllowlist.contains(path) {
                        continue
                    }
                    var lines = hits(rule, in: text)
                    if rule == .spriteText, let sites = spriteTextSites[path] {
                        let raw = text.split(separator: "\n", omittingEmptySubsequences: false)
                        lines.removeAll { n in
                            n - 1 < raw.count && sites.contains { $0.line == raw[n - 1].trimmingCharacters(in: .whitespaces) }
                        }
                    }
                    if !lines.isEmpty { files[path] = lines }
                }
            }
            out[rule] = files
        }
        return out
    }

    /// Re-review minor (G7b): the `spriteText` sites allowed by name, each a draw of a parameter typed `Shown` in a function
    /// that takes nothing else to draw: file → the exact line (trimmed) and why. Anything else that draws in BrahmaMapKit is a
    /// hit; a listed line that is gone or changed fails `spriteTextSitesAreCurrent`.
    static let spriteTextSites: [String: [(line: String, why: String)]] = [
        "Sources/BrahmaMapKit/LabelTextures.swift": [
            ("let line = CTLineCreateWithAttributedString(NSAttributedString(string: shown.text, attributes: attributes))",
             "LabelTextures.draw(_ shown: Shown, …), private: the only texture maker, reached through text(_: Shown, …)"),
        ],
        "Sources/BrahmaMapKit/Org/OrgCards.swift": [
            ("func measure(_ shown: Shown) -> CGFloat { NSAttributedString(string: shown.text, attributes: [.font: font]).size().width }",
             "OrgCardNode.fit's measure(_ shown: Shown): measures a Shown, draws nothing"),
        ],
        "Sources/BrahmaMapKit/Views/MapSKView.swift": [
            ("super.init(title: title.text, action: #selector(fire), keyEquivalent: \"\")",
             "ActionMenuItem.init(title: Shown, …): a MapMenu.Entry's Shown title"),
        ],
    ]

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

    /// Plan G9 (D7, D8): every pasteboard write goes through `Pasteboard.copy`, every notification text through a
    /// `GatedNotice` (both in `Theme/Gated.swift`).
    /// G7b: the SpriteKit chart draws only `Shown` (zero baseline, never raised).
    @Test func mapKitDrawsOnlyShown() throws {
        let counts = try DisplayLint.scanLines()
        #expect(counts[.spriteText]?.isEmpty ?? true, "\(counts[.spriteText] ?? [:])")
        func hit(_ s: String) -> Bool { !DisplayLint.hits(.spriteText, in: s).isEmpty }
        #expect(hit("let l = SKLabelNode(text: agent.handle)"))
        #expect(hit("node.text = agent.handle"))
        #expect(hit("NSAttributedString(string: agent.role, attributes: [:])"))
        #expect(hit("super.init(title: entry, action: nil, keyEquivalent: \"\")"))
        // No exemption by name: `shown.text` or `title.text` outside the listed sites is a hit too.
        #expect(hit("NSAttributedString(string: shown.text, attributes: [:])"))
        #expect(hit("super.init(title: title.text, action: #selector(fire), keyEquivalent: \"\")"))
        #expect(hit("AttributedString(title.text)"))
        #expect(!hit("if a.text == b.text {}"))
    }

    /// Each listed `spriteText` site is still there, once, as written (a stale entry would exempt nothing, or a moved draw
    /// would go unlisted).
    @Test func spriteTextSitesAreCurrent() throws {
        for (path, sites) in DisplayLint.spriteTextSites {
            let text = try String(contentsOf: DisplayLint.packageRoot.appending(path: path), encoding: .utf8)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            for site in sites {
                #expect(lines.filter { $0 == site.line }.count == 1, "\(path): \(site.line)")
                #expect(!DisplayLint.hits(.spriteText, in: site.line).isEmpty, "a listed line the rule doesn't flag needs no listing")
            }
        }
    }

    @Test func pasteboardAndNotificationRulesAreZero() throws {
        let counts = try DisplayLint.scan()
        #expect(counts[.pasteboard, default: [:]].isEmpty, "\(counts[.pasteboard, default: [:]])")
        #expect(counts[.notification, default: [:]].isEmpty, "\(counts[.notification, default: [:]])")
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
        // Plan G12b: a `shown:` title (the gated overloads in `Gated.swift`) is gated; an unlabelled one is not, whatever it holds.
        #expect(!hit(.titleInit, "Button(shown: row.shownApproveLabel) { }"))
        #expect(!hit(.titleInit, #"Label(shown: EngineLabels.stopButton, systemImage: "stop.fill")"#))
        #expect(hit(.titleInit, "Button(row.shownApproveLabel) { }"))
        #expect(hit(.titleInit, #"Button(busy ? "A" : "B") { }"#))
        #expect(hit(.titleInit, #"Button("Request a file from @\(handle)") { }"#))
        #expect(hit(.rawSearch, "MemoryIndex(store: s)\n .search(companyId: c, scope: .owner, query: q, now: n)"))
        #expect(hit(.rawSearch, "MemoryIndex(store: s) . search (companyId: c)"))
        #expect(!hit(.rawSearch, "MemoryIndex(store: s).search(companyId: c, query: q, now: n, text: .visible(gate))"))
        #expect(!hit(.rawSearch, "MemoryIndex(store: s).gatedSearch(companyId: c, gate: g)"))
        #expect(hit(.pasteboard, "NSPasteboard.general\n.setString(s, forType: .string)"))
        #expect(hit(.notification, "content.body = notice.body"))
        #expect(hit(.privateGate, "GlobalSearch .TextGate(knownValues: k)"))
        #expect(hit(.privateGate, "try store.knownSecretValues(companyId: c, vault: v)"))
        #expect(hit(.privateGate, "let g = DisplayGate(knownValues: known)"))
        #expect(hit(.modelStrings, "    public var title: String"))
        #expect(hit(.modelStrings, "    public internal(set) var error: String?"))
        #expect(hit(.modelStrings, "    public let flags: [String] = []"))
        #expect(!hit(.modelStrings, "    public var id: String // not drawn"))
        #expect(!hit(.modelStrings, "    var title: String"))
        #expect(hit(.escape, "Text(verbatim: x) // engine-text: a count"))
        #expect(hit(.escape, "    public var id: String // not drawn"))
        #expect(hit(.gateInit, "let g = DisplayGate(knownValues: v)"))
        #expect(hit(.gateInit, "DisplayGate .init(textGate: t)"))
        #expect(!hit(.gateInit, "let g: DisplayGate = .unread"))
        #expect(hit(.themeString, "self.init(themeTitle: .raw(title))"))
        #expect(hit(.themeString, "title.map { .raw($0) }"))
        #expect(hit(.themeString, "CapsLabel(themeText: .engine(state.rawValue))"))
        #expect(hit(.themeString, "ThemeText.raw(name)"))
        #expect(!hit(.themeString, "case .engine(let s), .raw(let s): s"))
        #expect(!hit(.themeString, #"MonoEmptyState(themeTitle: .engine("NO OUTPUT"))"#))
        #expect(!hit(.themeString, #"Shown.engine("LABEL")"#))
        #expect(hit(.themeString, #"ThemeText.raw("literal")"#), "fix round 1: no `.raw(` at all")
        #expect(hit(.themeString, "self.text = .raw(text)"))
        #expect(hit(.deprecatedOverload, #"@_disfavoredOverload @available(*, deprecated, message: "draw company text as Shown (Plan G)")"#))
    }

    /// The live scan still sees the sites the spec names (spec §7).
    @Test func scanFindsKnownSites() throws {
        let counts = try DisplayLint.scan()
        // Plan G12a: no company text is drawn with `Text(verbatim:)` (a literal is engine text) or a rendered-Markdown
        // `Text(_:)` anywhere.
        #expect(counts[.verbatim] == nil || counts[.verbatim]?.isEmpty == true)
        #expect(counts[.textInit] == nil || counts[.textInit]?.isEmpty == true)
        // G12a: the modifier rule sees `shown:` arguments and is zero everywhere.
        #expect(counts[.modifier] == nil || counts[.modifier]?.isEmpty == true)
        // Plan G9: the Copy link button goes through `Pasteboard.copy`.
        #expect(counts[.pasteboard]?["Sources/BrahmaApp/Views/HumanTaskCardView.swift"] == nil)
        // Ruling G-R (a): search, renders, cards, titles, the file request card and the sharing rows gate through the
        // company's display gate; none reads the values itself.
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Search/SearchModel.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Refs/RefBodies.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Refs/AppModel+RefViews.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Presentation/SharingRows.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Chat/AttachmentModel.swift"] == nil)
        // G2: the Handbook and the digest draw through the app's gate; neither builds one of its own.
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Handbook/HandbookModel.swift"] == nil)
        #expect(counts[.privateGate]?["Sources/BrahmaAppModel/Owner/DigestModel.swift"] == nil)
        #expect(DisplayLint.escapeCap == 25)
        // G fix round 1: the theme's `String` cases and the deprecated overloads are counted; no app file makes a gate.
        // Fix round 1 (MUST 3): no theme `String` form is left, and no deprecated `String` overload.
        #expect(counts[.themeString]?.isEmpty ?? true, "\(counts[.themeString] ?? [:])")
        #expect(counts[.deprecatedOverload]?.isEmpty ?? true, "\(counts[.deprecatedOverload] ?? [:])")
        #expect(counts[.gateInit]?.isEmpty ?? true)
    }

    /// Plan G12b: every `shown:` parameter the app declares (the gated `Button`, `Label`, modifier and theme overloads) takes a
    /// `Shown`, a `ShownMarkdown`, a `Shown…` projection or a `ThemeText`, none of which a raw `String` converts to: the titleInit and modifier rules
    /// skip a `shown:` argument only because no `String` can be one.
    @Test func shownParametersTakeOnlyGatedTypes() throws {
        let decl = try NSRegularExpression(pattern: #"(?:init|func\s+\w+)\s*\([^)]*?\bshown(?:\s+\w+)?\s*:\s*([A-Za-z_][\w.]*)"#)
        var seen = 0
        for (path, text) in try DisplayLint.sources(under: "Sources/BrahmaApp", root: DisplayLint.packageRoot) {
            let code = DisplayLint.code(text)
            for m in decl.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                let type = (code as NSString).substring(with: m.range(at: 1))
                seen += 1
                // A gated value (`Shown`, `ShownMarkdown`, a `Shown…` projection) or a theme text: never a `String`.
                #expect(type.hasPrefix("Shown") || type == "ThemeText", "\(path): shown: \(type)")
            }
        }
        #expect(seen >= 8, "the scan found the gated overloads")
        let gated = try String(contentsOf: DisplayLint.packageRoot.appending(path: DisplayLint.gatedFile), encoding: .utf8)
        #expect(gated.contains("init(shown: Shown, action: @escaping () -> Void)"))
        #expect(gated.contains("init(shown: Shown, systemImage: String)"))
    }

    /// Plan G12b: the model's stored-value reads that must stay raw (writes, sub-models' own gates) come through `StoredValues`.
    @Test func storedValueReadsGoThroughTheHelper() throws {
        let counts = try DisplayLint.scan()
        for file in ["Sources/BrahmaAppModel/Refs/AppModel+Refs.swift", "Sources/BrahmaAppModel/Resources/ResourceDropModel.swift",
                     "Sources/BrahmaAppModel/Changes/ChangesTabModel.swift"] {
            #expect(counts[.privateGate]?[file] == nil, Comment(rawValue: file))
        }
    }

    /// Owner decision 8, G fix round 1: every escape (`// engine-text:` and `// not drawn`) counts toward the cap of 25, now.
    @Test func escapesStayUnderTheCap() throws {
        let total = try DisplayLint.scan()[.escape]?.values.reduce(0, +) ?? 0
        #expect(total <= DisplayLint.escapeCap)
    }
}

/// A source scan named a path that does not exist: it would pass without checking anything (Plan R SVC-1 fix-ups).
struct MissingSourcePath: Error, CustomStringConvertible {
    let path: String
    var description: String { "\(path) does not exist: the scan would check nothing (route the path through MovedPaths)" }
}
