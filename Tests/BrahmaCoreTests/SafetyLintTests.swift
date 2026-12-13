import Testing
import Foundation
@testable import BrahmaCore

/// Plan S's safety lint (spec §6.8.2): a static scan of `Sources/BrahmaCore`, `Sources/brahma` and the kernel
/// `Sources/BrahmaSafety` (Ruling S3-2: a zero scope there needs it scanned) for the raw APIs the plan retires (spawns, policy literals, descriptors, file APIs, directory walks, loopback HTTP, fail-open shapes, unscoped alerts,
/// turn scopes). The counts are frozen in a checked-in baseline (`Fixtures/safety-lint-baseline.json`, rule → file → count)
/// that may only shrink: a count above its baseline fails, a file not in the baseline with a hit fails, a `zero` scope with a
/// hit fails, and a count below its baseline fails too, printing the baseline to paste, so a drop is recorded the moment it
/// happens. Same scan style as `EngineGitGuardTests` (comments blanked with its `code`).
enum SafetyLint {
    enum Rule: String, CaseIterable {
        case spawn, sandboxPolicy, descriptor, fileAPI, dirWalk, loopbackHTTP, failOpen, alertScope, turnScope, publicBool, idSubject, companyWorkspace

        /// The code-only pattern (spec §6.8.2). `alertScope` is matched by `alertScopeHits` instead, which reads the argument
        /// list up to the matching `)`. `failOpen` also holds spec §6.7's two other bans (S4): a `catch` with an empty body
        /// (a comment-only body is empty once comments are blanked; `{ () }` is empty too) and a `catch` body that ends in
        /// `return true` (also `return (true);`, after nested blocks); the part before a `catch`'s `{` may span lines, and
        /// `?? (true)` counts as `?? true` (a tuple default such as `?? (false, nil)` does not). `publicBool` is spec §6.7's
        /// ban on new `public func … -> Bool` in the policy and principal code (Ruling S4-B), a decision there being a
        /// `Decision`. `idSubject` (S6 fix round 2, M-e) bans a new id-based resolution of an action whose caller holds the
        /// record its command comes from (`resolve(.preview(surfaceId:` / `.mainSmoke(companyId:` / `.release(releaseId:` /
        /// `.verificationRun(` / `.mergeRun(`): those callers use `resolve(holding:)` (S6-c1, S6-c2). Those rows are
        /// `IdSubject`, internal to BrahmaCore (S6 fix round 3, M-2), so the compiler keeps every other module off them; this
        /// rule is the guard inside BrahmaCore itself. Zero in every scanned
        /// root, the resolver's own file included: it switches over those rows (`case .preview(let surfaceId)`) but never
        /// calls `resolve(` on one, so it needs no exemption. `companyWorkspace` (S9 fix round 1, Ruling S9-R4): a
        /// `CompanyWorkspace` is minted only by `Store.companyWorkspace(id:)` from the company row, so `CompanyWorkspace(`
        /// appears in no source but `Helper/HelperEnginePlaces.swift` (its `package init` is open package-wide); S9 fix
        /// round 2 (Ruling S9-R5) closes the spellings that name no `CompanyWorkspace(`, and the declaration itself is exempt.
        var pattern: String {
            switch self {
            case .spawn: return #"\bProcess\(\)|\bposix_spawn\(|"/usr/bin/env"|\[\s*"git""#
            case .sandboxPolicy: return #"\bSandboxPolicy\(|\blegacyExtract\b"#
            case .descriptor: return #"\b(open|openat|fstatat|lstat|readlink|realpath)\(|\bO_NOFOLLOW\b"#
            case .fileAPI: return #"FileManager\.default|Data\(contentsOf:|String\(contentsOf|\.write\(to:|FileHandle\(for"#
            case .dirWalk: return #"enumerator\(at:|contentsOfDirectory\(|\bopendir\(|\bfdopendir\(|\breaddir\("#
            case .loopbackHTTP: return #"URLSessionHTTPProbe|URLSession|HTTPProbing"#
            case .failOpen:
                return #"\?\?\s*(?:true|false)\b|\?\?\s*\(\s*(?:true|false)\s*\)|\btry\?|\bcatch\b[^{}]*\{\s*(?:\(\s*\)\s*)?\}|"#
                    + #"\bcatch\b[^{}]*\{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\breturn\s+\(?\s*true\s*\)?\s*;?\s*\}"#
            case .alertScope: return #"\bEngineAlerts\.raise\("#
            case .turnScope: return #"\bSandboxScope\.forTurn\("#
            case .publicBool:
                return #"\bpublic\s+(?:(?:static|class|final|nonisolated|override|mutating|@\w+)\s+)*func\b[^{]*?->\s*Bool\b"#
            // S9 fix round 2 (Ruling S9-R5): the type's call in any spelling (`CompanyWorkspace(`, `CompanyWorkspace (`,
            // `CompanyWorkspace.init(`) and any typealias of the type. S9b fix round 1: `CompanyWorkspace.init` unapplied
            // too (a reference called later through a value). Its label signature with no type name (`.init(companyId:
            // …, place:`, a typealias' call) is found by `companyWorkspaceLabelHits`, whatever the first label's value nests.
            // S9b fix round 2: the metatype (`CompanyWorkspace.self`, whose `.init` is called later), an extension of the type
            // (an init added inside it), a parenthesized type name (`(CompanyWorkspace)(…)`) and the backticked name.
            case .companyWorkspace:
                return #"\bCompanyWorkspace\s*(?:\.\s*init\b\s*\(?|\()|\btypealias\s+\w+\s*=\s*(?:\w+\s*\.\s*)*CompanyWorkspace\b"#
                    + #"|\bCompanyWorkspace\s*\.\s*self\b|\bextension\s+(?:\w+\s*\.\s*)*CompanyWorkspace\b|\(\s*CompanyWorkspace\s*\)|`CompanyWorkspace`"#
            case .idSubject:
                return #"\bresolve\(\s*\.(?:preview\(\s*surfaceId\s*:|mainSmoke\(\s*companyId\s*:|release\(\s*releaseId\s*:|verificationRun\(|mergeRun\()"#
            }
        }

        /// The only directories a rule scans, when it is scoped (nil: every scanned root). A scoped rule is a zero rule there
        /// and has no baseline entries.
        var only: [String]? {
            switch self {
            case .publicBool: return Self.policyAndPrincipal
            case .spawn, .sandboxPolicy, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .idSubject,
                 .companyWorkspace:
                return nil
            }
        }

        /// Spec §6.7's policy and principal code: the brief's `Policy/` and `BrahmaCore/Principal/`, and the spec's
        /// `BrahmaSafety/Principal/` (not created yet; S6 may put the principal model there).
        static let policyAndPrincipal = ["Sources/BrahmaSafety/Policy/", "Sources/BrahmaSafety/Principal/", "Sources/BrahmaCore/Principal/"]

        /// Repo-relative directory prefixes where the rule must have no hit at all; each lies under a `scanned` root. S3 emptied
        /// `Verify/` and `Sandbox/` of spawns (the process primitives and the Seatbelt runtime moved to `BrahmaSafety`); S5 the
        /// whole engine and CLI (every child through `Spawn` with a `ToolPaths` executable; the kernel's own `posix_spawn` in
        /// `Spawn.launch` stays baseline-bounded); S4
        /// emptied the kernel and `Principal/` of fail-open shapes and every scanned file of unscoped alerts; S7, S9–S12 and S15
        /// fill the rest.
        var zero: [String] {
            switch self {
            case .spawn: return ["Sources/BrahmaCore/", "Sources/brahma/"]
            case .failOpen: return ["Sources/BrahmaSafety/", "Sources/BrahmaCore/Principal/"]
            case .alertScope, .idSubject: return SafetyLint.scanned.map { $0 + "/" }
            case .publicBool: return Self.policyAndPrincipal
            // S7: every Seatbelt policy comes from `SandboxPolicyFactory` (spec §6.3.4): a policy literal appears only in
            // the kernel's `Policy/`, everywhere else none: the app, its model, the Keychain and MapKit modules and the PDF
            // helper included (S7 fix round 1, M8: `alsoScanned`). S12b: the legacy entry (`legacyExtract`) is gone; its
            // name is still matched, so it cannot come back.
            case .sandboxPolicy:
                return ["Sources/BrahmaCore/", "Sources/brahma/", "Sources/BrahmaSafety/Path/", "Sources/BrahmaSafety/Process/",
                        "Sources/BrahmaSafety/Prompt/", "Sources/BrahmaSafety/Sandbox/"] + Self.appAndHelpers.map { $0 + "/" }
            // S9: every loopback request of a preview goes through the helper (`PreviewLoopback`); the engine sends none
            // from `Preview/` (spec §6.8.2). S9b: nor does the deployed-site smoke (`DeploySmoke`, through `httpsProbe` or
            // `loopbackHTTP`) or the dev release scenario; `HTTPProbing` moved to `Hosting/HTTPProbe.swift` (the provider
            // probe's owner-configured endpoints), so `Preview/` needs no exemption.
            case .loopbackHTTP: return ["Sources/BrahmaCore/Preview/", "Sources/BrahmaCore/Release/DeploySmoke.swift",
                                        "Sources/BrahmaCore/Release/DevReleaseScenario.swift"]
            // S9 fix round 1 (Ruling S9-R4): every scanned source, the app and helper modules included.
            case .companyWorkspace: return SafetyLint.scanned.map { $0 + "/" } + Self.appAndHelpers.map { $0 + "/" }
            // S10: live worktree reads are the helper's; `Changes/` holds no descriptor, file API or walk, and the walker
            // (`Refs/WorktreeListing.swift`) is gone. `Refs/` keeps its committed-object and `SafeFS` reads until S11/S12
            // (`dirWalk` there: only `Purge`'s), so its counts are baseline-bounded (lowered here).
            // S11: the artifact copy and the OpenAPI copy are the helper's (`stageCopy`): the publish and the backend adapter
            // open no agent file, use no file API and walk no folder (the engine's own staging folder lives in
            // `Store/ArtifactStaging.swift`). `Preview/`'s other adapters keep their app-bundle and log-file opens (baseline).
            case .descriptor, .fileAPI: return ["Sources/BrahmaCore/Changes/", "Sources/BrahmaCore/Refs/WorktreeDiffs.swift",
                                                "Sources/BrahmaCore/Store/Store+Artifacts.swift", "Sources/BrahmaCore/Preview/BackendAdapter.swift"]
            case .dirWalk: return ["Sources/BrahmaCore/Changes/", "Sources/BrahmaCore/Refs/WorktreeDiffs.swift",
                                   "Sources/BrahmaCore/Store/Store+Artifacts.swift", "Sources/BrahmaCore/Preview/BackendAdapter.swift",
                                   "Sources/BrahmaCore/Refs/SafeGit.swift", "Sources/BrahmaCore/Refs/RefResolver.swift",
                                   "Sources/BrahmaCore/Refs/OpenRef.swift"]
            case .turnScope:
                return []
            }
        }

        /// Roots scanned for this rule alone, beyond `scanned` (S7 fix round 1, M8): the policy rule's zero scope covers every
        /// other module too, while their other hits (file APIs, spawns) stay outside the baseline.
        var alsoScanned: [String] {
            switch self {
            case .sandboxPolicy, .companyWorkspace: return Self.appAndHelpers
            case .spawn, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .publicBool, .idSubject:
                return []
            }
        }

        static let appAndHelpers = ["Sources/BrahmaApp", "Sources/BrahmaAppModel", "Sources/BrahmaKeychain", "Sources/BrahmaMapKit",
                                    "Sources/brahma-pdf", "Sources/brahma-helper"]

        /// Files inside a `zero` directory whose hits are not what the rule hunts, each with its reason (spec §6.8.2: "ClaudeSettings'
        /// script-text line allowlisted with a reason"). Exempt from the zero check only; the baseline still bounds their count.
        var zeroExempt: [String: String] {
            switch self {
            case .spawn:
                return ["Sources/BrahmaCore/Sandbox/ClaudeSettings.swift":
                            "script text, not a spawn: `ShellPrefix.tools` names the absolute tools (`/usr/bin/env -i`) the agent's shell prefix script runs; the engine spawns nothing here"]
            case .companyWorkspace:
                return ["Sources/BrahmaCore/Helper/HelperEnginePlaces.swift":
                            "the one mint (Ruling S8-R4): `Store.companyWorkspace(id:)` makes a company's workspace from its own row (`WHERE id = ?`), resolved and verified",
                        "Sources/BrahmaSafety/Policy/CompanyWorkspace.swift":
                            "the type's own `package init(companyId:place:)` declaration (Ruling S9-R5: the label signature is matched), not a call"]
            case .sandboxPolicy, .descriptor, .fileAPI, .dirWalk, .failOpen, .alertScope, .turnScope, .publicBool, .idSubject, .loopbackHTTP:
                return [:]
            }
        }
    }

    struct Hit: CustomStringConvertible {
        let path: String
        let line: Int
        let text: String
        var description: String { "\(path):\(line): \(text)" }
    }

    static let scanned = ["Sources/BrahmaCore", "Sources/brahma", "Sources/BrahmaSafety"]
    static let baselinePath = "Tests/BrahmaCoreTests/Fixtures/safety-lint-baseline.json"

    /// Every hit of every rule, by rule, over `scanned` under `root` (the package root). Comments are blanked first.
    static func hits(root: URL) throws -> [Rule: [Hit]] {
        var out: [Rule: [Hit]] = [:]
        for rule in Rule.allCases { out[rule] = [] }
        for dir in scanned {
            for (path, text) in try sources(under: dir, root: root) {
                let code = EngineGitGuardTests.code(text)
                for rule in Rule.allCases {
                    if let only = rule.only, !only.contains(where: { path.hasPrefix($0) }) { continue }
                    let found = ruleHits(rule, in: code)
                    out[rule, default: []] += found.map { Hit(path: path, line: $0.line, text: $0.text) }
                }
            }
        }
        // The roots a rule scans alone (`alsoScanned`), for that rule's pattern only.
        for rule in Rule.allCases {
            for dir in rule.alsoScanned {
                for (path, text) in try sources(under: dir, root: root) {
                    let code = EngineGitGuardTests.code(text)
                    let found = ruleHits(rule, in: code)
                    out[rule, default: []] += found.map { Hit(path: path, line: $0.line, text: $0.text) }
                }
            }
        }
        return out
    }

    /// Rule → repo-relative file → number of hits (only files with a hit).
    static func scan(root: URL) throws -> [Rule: [String: Int]] {
        try hits(root: root).mapValues { hits in
            hits.reduce(into: [String: Int]()) { $0[$1.path, default: 0] += 1 }
        }
    }

    /// The baseline JSON for `counts`: `{ "<rule>": { "<path>": <count> } }`, keys sorted, every rule present.
    static func json(_ counts: [Rule: [String: Int]]) throws -> String {
        var byName: [String: [String: Int]] = [:]
        for rule in Rule.allCases { byName[rule.rawValue] = counts[rule] ?? [:] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(byName), as: UTF8.self) + "\n"
    }

    /// The baseline to paste after a shrink: every baseline entry lowered to what was found (`min`), entries that fell to 0
    /// dropped, and no file the baseline does not list. A rise never appears in it, so pasting cannot raise a count
    /// (spec §6.8.2: the printed baseline only shrinks); `noRuleExceedsBaseline` reports rises separately.
    static func shrunk(baseline: [Rule: [String: Int]], counts: [Rule: [String: Int]]) -> [Rule: [String: Int]] {
        var out: [Rule: [String: Int]] = [:]
        for rule in Rule.allCases {
            var files: [String: Int] = [:]
            for (path, allowed) in baseline[rule] ?? [:] {
                let kept = min(allowed, counts[rule]?[path] ?? 0)
                if kept > 0 { files[path] = kept }
            }
            out[rule] = files
        }
        return out
    }

    /// The hits inside a rule's `zero` directories, less those in an exempted file. A prefix names a directory:
    /// `Sources/BrahmaCore/Refs` (with or without the trailing `/`) covers `Sources/BrahmaCore/Refs/…` and not
    /// `Sources/BrahmaCore/RefsX/…`. An entry ending in `.swift` names that one file (S9b: `Release/DeploySmoke.swift`).
    static func zeroOffenders(_ hits: [Hit], zero: [String], exempt: [String: String] = [:]) -> [Hit] {
        let files = Set(zero.filter { $0.hasSuffix(".swift") })
        let dirs = zero.filter { !$0.hasSuffix(".swift") }.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        return hits.filter { hit in (files.contains(hit.path) || dirs.contains { hit.path.hasPrefix($0) }) && exempt[hit.path] == nil }
    }

    /// The prefixes of `zero` that lie under none of `roots` (a zero scope outside the scan would pass vacuously). A prefix
    /// lies under a root when it is the root or starts with the root and `/`.
    static func unscanned(_ zero: [String], roots: [String] = scanned) -> [String] {
        zero.filter { prefix in
            let dir = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
            return !roots.contains { dir == $0 || dir.hasPrefix($0 + "/") }
        }
    }

    /// The checked-in baseline, or nil when there is none yet.
    static func baseline(root: URL) throws -> [Rule: [String: Int]]? {
        let url = root.appending(path: baselinePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let byName = try JSONDecoder().decode([String: [String: Int]].self, from: Data(contentsOf: url))
        var out: [Rule: [String: Int]] = [:]
        for (name, files) in byName {
            guard let rule = Rule(rawValue: name) else { throw LintError.unknownRule(name) }
            out[rule] = files
        }
        return out
    }

    enum LintError: Error { case unknownRule(String) }

    /// The Swift sources under `dir` (repo-relative path, text), sorted by path. Same shape as `EngineGitGuardTests.sources`.
    static func sources(under dir: String, root: URL) throws -> [(path: String, text: String)] {
        let base = root.appending(path: dir)
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        var out: [(String, String)] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            out.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    // MARK: Matching

    /// The hits of `rule` in `code` (comments already blanked).
    static func ruleHits(_ rule: Rule, in code: String) -> [(line: Int, text: String)] {
        switch rule {
        case .alertScope: return alertScopeHits(in: code)
        case .companyWorkspace: return companyWorkspaceHits(in: code)
        default: return regexHits(in: code, pattern: rule.pattern)
        }
    }

    /// S9b fix round 1: the `companyWorkspace` pattern's hits, and each argument list opened by `(companyId:` that carries a
    /// `, place:` label (its matching `)` found by `argumentList`, so a first value nested any depth, or a `(` in a string,
    /// cannot hide it), unless that `(` is a pattern hit's own (`CompanyWorkspace(companyId:…` counts once).
    static func companyWorkspaceHits(in code: String) -> [(line: Int, text: String)] {
        let ns = code as NSString
        let typed = try! NSRegularExpression(pattern: Rule.companyWorkspace.pattern)
            .matches(in: code, range: NSRange(location: 0, length: ns.length)).map(\.range)
        var out = typed.map { (offset: $0.location, line: line(of: $0.location, in: ns), text: lineText(at: $0.location, in: ns)) }
        let chars = Array(code.utf16)
        let opener = try! NSRegularExpression(pattern: #"\(\s*companyId\s*:"#)
        for m in opener.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let open = m.range.location
            if typed.contains(where: { NSLocationInRange(open, $0) }) { continue }
            guard argumentList(from: open, chars: chars).range(of: #",\s*place\s*:"#, options: .regularExpression) != nil else { continue }
            out.append((offset: open, line: line(of: open, in: ns), text: lineText(at: open, in: ns)))
        }
        return out.sorted { $0.offset < $1.offset }.map { ($0.line, $0.text) }
    }

    static func regexHits(in code: String, pattern: String) -> [(line: Int, text: String)] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { m in
            (line(of: m.range.location, in: ns), lineText(at: m.range.location, in: ns))
        }
    }

    /// `EngineAlerts.raise(` calls whose argument list, up to the matching `)`, carries no `scope:` label (in code: a `scope:`
    /// inside a string literal does not count).
    static func alertScopeHits(in code: String) -> [(line: Int, text: String)] {
        let regex = try! NSRegularExpression(pattern: Rule.alertScope.pattern)
        let ns = code as NSString
        let chars = Array(code.utf16)
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let open = m.range.location + m.range.length - 1
            let arguments = argumentList(from: open, chars: chars)
            if arguments.range(of: #"(^|[\s(,])scope\s*:"#, options: .regularExpression) != nil { return nil }
            return (line(of: m.range.location, in: ns), lineText(at: m.range.location, in: ns))
        }
    }

    /// The code of the argument list opened by the `(` at `open`, up to its matching `)` (or the end of the text when it
    /// never closes), with the contents of string literals (`"…"`, `"""…"""`) blanked. Parentheses inside a literal do not
    /// count; the code of its `\(…)` interpolations does, balanced on its own.
    static func argumentList(from open: Int, chars: [UInt16]) -> String {
        enum Mode { case code(depth: Int), string(triple: Bool) }
        let quote: UInt16 = 34, backslash: UInt16 = 92, lparen: UInt16 = 40, rparen: UInt16 = 41, space: UInt16 = 32
        guard chars.indices.contains(open), chars[open] == lparen else { return "" }
        var stack: [Mode] = [.code(depth: 1)]
        var out: [UInt16] = []
        var i = open + 1
        func isTriple(_ at: Int) -> Bool { at + 2 < chars.count && chars[at] == quote && chars[at + 1] == quote && chars[at + 2] == quote }
        scan: while i < chars.count, let top = stack.last {
            let c = chars[i]
            switch top {
            case .code(let depth):
                if c == quote {
                    let triple = isTriple(i)
                    stack.append(.string(triple: triple)); out.append(space); i += triple ? 3 : 1; continue
                }
                if c == lparen { stack[stack.count - 1] = .code(depth: depth + 1) }
                if c == rparen {
                    if depth == 1 {
                        stack.removeLast()
                        if stack.isEmpty { break scan }       // the outermost list closed
                    } else {
                        stack[stack.count - 1] = .code(depth: depth - 1)
                    }
                }
                out.append(c)
            case .string(let triple):
                if c == backslash, i + 1 < chars.count {
                    if chars[i + 1] == lparen { stack.append(.code(depth: 1)); out.append(space); i += 2; continue }
                    out.append(space); i += 2; continue                          // an escape such as \" or \\
                }
                if triple ? isTriple(i) : c == quote { stack.removeLast(); out.append(space); i += triple ? 3 : 1; continue }
                out.append(c == 10 ? c : space)
            }
            i += 1
        }
        return String(utf16CodeUnits: out, count: out.count)
    }

    static func line(of offset: Int, in ns: NSString) -> Int {
        var n = 1
        for i in 0..<offset where ns.character(at: i) == 10 { n += 1 }
        return n
    }

    static func lineText(at offset: Int, in ns: NSString) -> String {
        ns.substring(with: ns.lineRange(for: NSRange(location: offset, length: 0))).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@Suite(.scratch) struct SafetyLintTests {
    static let root = EngineGitGuardTests.packageRoot

    /// A (rule, file) count above its baseline, or a hit in a file the baseline does not list, fails and names the hits.
    @Test func noRuleExceedsBaseline() throws {
        let baseline = try #require(try SafetyLint.baseline(root: Self.root), "no baseline at \(SafetyLint.baselinePath)")
        let hits = try SafetyLint.hits(root: Self.root)
        var offenders: [String] = []
        for rule in SafetyLint.Rule.allCases {
            let byFile = Dictionary(grouping: hits[rule] ?? [], by: \.path)
            for (path, found) in byFile.sorted(by: { $0.key < $1.key }) {
                let allowed = baseline[rule]?[path] ?? 0
                if found.count > allowed {
                    offenders.append("\(rule.rawValue) in \(path): \(found.count) > baseline \(allowed)\n    "
                        + found.map(\.description).joined(separator: "\n    "))
                }
            }
        }
        #expect(offenders.isEmpty, Comment(rawValue: "raw API use above the safety-lint baseline (spec §6.8.2):\n" + offenders.joined(separator: "\n")))
    }

    /// Every baseline entry equals the count found, so a drop must be recorded: on a shrink the baseline to paste is printed.
    @Test func baselineHasNoSlack() throws {
        let baseline = try SafetyLint.baseline(root: Self.root)
        let counts = try SafetyLint.scan(root: Self.root)
        var slack: [String] = []
        for rule in SafetyLint.Rule.allCases {
            for (path, allowed) in (baseline?[rule] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let found = counts[rule]?[path] ?? 0
                if found < allowed { slack.append("\(rule.rawValue) in \(path): baseline \(allowed), found \(found)") }
            }
        }
        if baseline == nil || !slack.isEmpty {
            // With a baseline, only the shrink is printed (never a rise, which noRuleExceedsBaseline reports); without one,
            // the first baseline is the whole scan.
            let paste = baseline.map { SafetyLint.shrunk(baseline: $0, counts: counts) } ?? counts
            print("--- \(SafetyLint.baselinePath) (paste this) ---")
            print(try SafetyLint.json(paste), terminator: "")
            print("--- end of baseline ---")
        }
        #expect(baseline != nil, "no baseline at \(SafetyLint.baselinePath); the one to check in was printed")
        #expect(slack.isEmpty, Comment(rawValue: "the safety-lint baseline has slack; lower it to the printed one:\n" + slack.joined(separator: "\n")))
        // Entries the two tests above do not cover (a file in the baseline that no longer has a hit is slack; a rule key
        // missing from the file is a damaged baseline).
        if let baseline {
            #expect(Set(baseline.keys) == Set(SafetyLint.Rule.allCases), "the baseline must list every rule")
            for rule in SafetyLint.Rule.allCases {
                #expect(baseline[rule] ?? [:] == counts[rule] ?? [:], "\(rule.rawValue): baseline and scan differ")
            }
            // The paste map never exceeds the baseline, on the live data...
            let paste = SafetyLint.shrunk(baseline: baseline, counts: counts)
            for rule in SafetyLint.Rule.allCases {
                for (path, kept) in paste[rule] ?? [:] { #expect(kept <= baseline[rule]?[path] ?? 0, "\(rule.rawValue) \(path)") }
            }
        }
        // ...and on a synthetic rise + fall: the fall is lowered, the rise stays at the baseline, a file that dropped to 0 is
        // gone, and a file the baseline does not list never enters it.
        let synthetic = SafetyLint.shrunk(
            baseline: [.spawn: ["a.swift": 3, "b.swift": 2, "c.swift": 1], .turnScope: ["t.swift": 1]],
            counts: [.spawn: ["a.swift": 1, "b.swift": 5, "d.swift": 4], .turnScope: ["t.swift": 1]])
        #expect(synthetic[.spawn] == ["a.swift": 1, "b.swift": 2])
        #expect(synthetic[.turnScope] == ["t.swift": 1])
        #expect(synthetic[.descriptor] == [:], "every rule is present, empty when it has no entry")
    }

    /// A rule's `zero` directories have no hit. S3 set the first (`spawn` in `Verify/` and `Sandbox/`, S5: all of `BrahmaCore` and
    /// the CLI); later tasks fill the rest.
    @Test func zeroScopesAreZero() throws {
        let hits = try SafetyLint.hits(root: Self.root)
        var offenders: [String] = []
        for rule in SafetyLint.Rule.allCases {
            offenders += SafetyLint.zeroOffenders(hits[rule] ?? [], zero: rule.zero, exempt: rule.zeroExempt).map { "\(rule.rawValue): \($0)" }
            // An exemption names a file inside one of the rule's zero directories, with a reason, and the baseline still bounds it.
            for (path, reason) in rule.zeroExempt {
                #expect(!reason.isEmpty, "\(rule.rawValue): \(path) needs a reason")
                #expect(SafetyLint.zeroOffenders([SafetyLint.Hit(path: path, line: 1, text: "")], zero: rule.zero).count == 1,
                        "\(rule.rawValue): \(path) is not inside a zero directory; drop the exemption")
                #expect((try SafetyLint.baseline(root: Self.root))?[rule]?[path] != nil, "\(rule.rawValue): \(path) must stay in the baseline")
            }
        }
        #expect(offenders.isEmpty, Comment(rawValue: "hits in a zero scope:\n" + offenders.joined(separator: "\n")))

        // The prefix logic: a hit inside a zero directory is an offender, one outside is not, and
        // a directory prefix matches whole path components only (Refs/ is not RefsX/), with or without its trailing slash.
        let synthetic = ["Sources/BrahmaCore/Refs/A.swift", "Sources/BrahmaCore/RefsX/B.swift", "Sources/BrahmaCore/Git/C.swift",
                         "Sources/BrahmaCore/Refs.swift"].map { SafetyLint.Hit(path: $0, line: 1, text: "") }
        for zero in [["Sources/BrahmaCore/Refs/"], ["Sources/BrahmaCore/Refs"]] {
            #expect(SafetyLint.zeroOffenders(synthetic, zero: zero).map(\.path) == ["Sources/BrahmaCore/Refs/A.swift"], "\(zero)")
        }
        #expect(SafetyLint.zeroOffenders(synthetic, zero: []).isEmpty)
        #expect(SafetyLint.zeroOffenders(synthetic, zero: ["Sources/BrahmaCore/Refs/"], exempt: ["Sources/BrahmaCore/Refs/A.swift": "why"]).isEmpty)
        #expect(SafetyLint.zeroOffenders(synthetic, zero: ["Sources/BrahmaCore/Git", "Sources/brahma"]).map(\.path) == ["Sources/BrahmaCore/Git/C.swift"])
        // A `.swift` entry is that file alone (S9b).
        #expect(SafetyLint.zeroOffenders(synthetic, zero: ["Sources/BrahmaCore/Refs.swift"]).map(\.path) == ["Sources/BrahmaCore/Refs.swift"])
        #expect(SafetyLint.zeroOffenders(synthetic, zero: ["Sources/BrahmaCore/Refs/A.swift"]).map(\.path) == ["Sources/BrahmaCore/Refs/A.swift"])

        // S9b: the deployed-site smoke and the dev release scenario send no HTTP of their own, and `Preview/` has no
        // exemption (the probe moved to `Hosting/`).
        let loopback = SafetyLint.Rule.loopbackHTTP
        #expect(loopback.zeroExempt.isEmpty)
        let smokeHits = ["Sources/BrahmaCore/Release/DeploySmoke.swift", "Sources/BrahmaCore/Release/DevReleaseScenario.swift",
                         "Sources/BrahmaCore/Preview/Supervision.swift", "Sources/BrahmaCore/Release/ReleaseExecutor.swift",
                         "Sources/BrahmaCore/Hosting/HTTPProbe.swift"].map { SafetyLint.Hit(path: $0, line: 1, text: "") }
        #expect(SafetyLint.zeroOffenders(smokeHits, zero: loopback.zero, exempt: loopback.zeroExempt).map(\.path)
                == ["Sources/BrahmaCore/Release/DeploySmoke.swift", "Sources/BrahmaCore/Release/DevReleaseScenario.swift",
                    "Sources/BrahmaCore/Preview/Supervision.swift"])
        #expect((try SafetyLint.baseline(root: Self.root))?[loopback]?["Sources/BrahmaCore/Hosting/HTTPProbe.swift"] == 8,
                "the moved probe's count is pinned at 8")
    }

    /// S9 fix round 1 (Ruling S9-R4): `CompanyWorkspace(` is the store's mint alone. The rule finds a mint anywhere in the
    /// scanned sources (a synthetic one in another file is an offender), and the only exemptions are `HelperEnginePlaces.swift`
    /// and the type's own declaration. S9 fix round 2 (Ruling S9-R5): each evasion of the first pattern is a hit.
    @Test func companyWorkspaceIsMintedOnlyByTheStore() throws {
        let rule = SafetyLint.Rule.companyWorkspace
        func hits(_ code: String) -> Int { SafetyLint.ruleHits(.companyWorkspace, in: code).count }
        #expect(hits("let w = CompanyWorkspace(companyId: id, place: p)") == 1)
        #expect(hits("public struct CompanyWorkspace: Hashable {}\nlet x: CompanyWorkspace? = nil") == 0)
        // The evasions (Ruling S9-R5), one each.
        #expect(hits("let w: CompanyWorkspace = .init(companyId: id, place: p)") == 1, "`.init` with no type name")
        #expect(hits("let w = CompanyWorkspace.init(companyId: id, place: p)") == 1, "`CompanyWorkspace.init(`")
        #expect(hits("let w = CompanyWorkspace . init (companyId: id, place: p)") == 1, "spaced `.init`")
        #expect(hits("let w = CompanyWorkspace (companyId: id, place: p)") == 1, "`CompanyWorkspace (`")
        #expect(hits("let w = CompanyWorkspace\n    (companyId: id, place: p)") == 1, "a call opened on the next line")
        #expect(hits("typealias W = CompanyWorkspace") == 1, "a typealias")
        #expect(hits("public typealias W = BrahmaSafety.CompanyWorkspace") == 1, "a qualified typealias")
        #expect(hits("typealias W = CompanyWorkspace\nlet w = W(companyId: id, place: p)") == 2, "the alias and its call")
        #expect(hits("let w: CompanyWorkspace = .init(companyId: String(id.prefix(9)), place: p)") == 1, "calls inside the first label's value")
        #expect(hits("let w = W(companyId: id,\n    place: try Place.verify(u))") == 1, "labels across lines")
        // S9b fix round 1: an unapplied `init` reference (called later through a value) and a first label's value nested
        // any depth.
        #expect(hits("let mk = CompanyWorkspace.init\nlet w = mk(id, p)") == 1, "an unapplied `CompanyWorkspace.init`")
        #expect(hits("let mk = CompanyWorkspace . init") == 1, "a spaced unapplied `.init`")
        #expect(hits("let mk: (String, Place) -> CompanyWorkspace = CompanyWorkspace.init(companyId:place:)") == 1, "a named init reference")
        #expect(hits("let w: CompanyWorkspace = .init(companyId: String(String(String(id.prefix(9)))), place: p)") == 1, "three deep")
        #expect(hits("let w: CompanyWorkspace = .init(companyId: f(g(h(i(j(id))))), place: p)") == 1, "five deep")
        #expect(hits("let w: CompanyWorkspace = .init(companyId: \"a(\", place: p)") == 1, "a parenthesis in a string")
        #expect(hits("let x = CompanyWorkspaceKind.init(1)\nlet y = w.companyId; f(companyId: a)\ng(x, place: b)") == 0, "no mint")
        #expect(hits("let r = HelperReach.of(s, workspace: w) { _ in nil }\nlet id = w.companyId; let p = w.place") == 0)
        // S9b fix round 2: the metatype (`CompanyWorkspace.self`, called later), an extension of the type (a new init
        // inside it), a parenthesized type name (`(CompanyWorkspace)(…)`), and the backticked name.
        #expect(hits("let t = CompanyWorkspace.self\nlet w = t.init(id, p)") == 1, "the metatype")
        #expect(hits("let t = BrahmaSafety.CompanyWorkspace . self") == 1, "a qualified, spaced metatype")
        #expect(hits("extension CompanyWorkspace { static func make() {} }") == 1, "an extension")
        #expect(hits("extension BrahmaSafety.CompanyWorkspace: CustomStringConvertible {}") == 1, "a qualified extension")
        #expect(hits("let w = (CompanyWorkspace)(id, p)") == 1, "a parenthesized type name")
        #expect(hits("let w = ( CompanyWorkspace ) .init") == 1, "a parenthesized, spaced type name")
        #expect(hits("let w = `CompanyWorkspace`(id, p)") == 1, "the backticked name")
        #expect(hits("let w: `CompanyWorkspace`? = nil") == 1, "the backticked name anywhere")
        #expect(hits("func f(_ w: CompanyWorkspace) -> CompanyWorkspace? { w }\nlet ws: [CompanyWorkspace] = []\nextension CompanyWorkspaceKind {}") == 0,
                "a parameter, an array, another type's extension")
        // brahma-helper is scanned (Ruling S9-R5).
        #expect(rule.zero.contains("Sources/brahma-helper/") && rule.alsoScanned.contains("Sources/brahma-helper"))
        let stray = [SafetyLint.Hit(path: "Sources/BrahmaCore/Preview/PreviewRunner.swift", line: 1, text: ""),
                     SafetyLint.Hit(path: "Sources/BrahmaSafety/Policy/HelperReach.swift", line: 1, text: ""),
                     SafetyLint.Hit(path: "Sources/BrahmaApp/X.swift", line: 1, text: ""),
                     SafetyLint.Hit(path: "Sources/brahma-helper/main.swift", line: 1, text: ""),
                     SafetyLint.Hit(path: "Sources/BrahmaCore/Helper/HelperEnginePlaces.swift", line: 1, text: "")]
        #expect(SafetyLint.zeroOffenders(stray, zero: rule.zero, exempt: rule.zeroExempt).map(\.path)
                == ["Sources/BrahmaCore/Preview/PreviewRunner.swift", "Sources/BrahmaSafety/Policy/HelperReach.swift", "Sources/BrahmaApp/X.swift",
                    "Sources/brahma-helper/main.swift"])
        #expect(Set(rule.zeroExempt.keys) == ["Sources/BrahmaCore/Helper/HelperEnginePlaces.swift", "Sources/BrahmaSafety/Policy/CompanyWorkspace.swift"])
        let found = try SafetyLint.hits(root: Self.root)[rule] ?? []
        #expect(found.map(\.path).sorted() == ["Sources/BrahmaCore/Helper/HelperEnginePlaces.swift", "Sources/BrahmaSafety/Policy/CompanyWorkspace.swift"],
                "\(found)")
    }

    /// Ruling S3-2: a zero scope (or an exemption) outside the scanned roots would pass whatever its directory holds.
    @Test func zeroScopesLieUnderScannedRoots() {
        for rule in SafetyLint.Rule.allCases {
            let roots = SafetyLint.scanned + rule.alsoScanned
            #expect(SafetyLint.unscanned(rule.zero, roots: roots).isEmpty, "\(rule.rawValue): \(SafetyLint.unscanned(rule.zero, roots: roots)) is not scanned")
            for dir in rule.alsoScanned {
                #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: dir).path), "\(rule.rawValue): \(dir) does not exist")
            }
            #expect(SafetyLint.unscanned(Array(rule.zeroExempt.keys)).isEmpty, "\(rule.rawValue): an exemption outside the scan")
            #expect(SafetyLint.unscanned(rule.only ?? []).isEmpty, "\(rule.rawValue): a scope outside the scan")
            // A scoped rule is a zero rule wherever it looks.
            if let only = rule.only { #expect(Set(only) == Set(rule.zero), "\(rule.rawValue): its scope is its zero scope") }
        }
        #expect(SafetyLint.Rule.failOpen.zero.contains("Sources/BrahmaSafety/"), "the kernel is a failOpen zero scope")
        // Whole path components only, with or without the trailing `/`.
        let roots = ["Sources/BrahmaCore", "Sources/BrahmaSafety"]
        #expect(SafetyLint.unscanned(["Sources/BrahmaCore/Refs/", "Sources/BrahmaSafety", "Sources/BrahmaSafety/", "Sources/BrahmaCore/A.swift"],
                                     roots: roots).isEmpty)
        #expect(SafetyLint.unscanned(["Sources/BrahmaSafetyX/", "Sources/brahma/", "Sources/", "Tests/BrahmaCoreTests/"], roots: roots)
                == ["Sources/BrahmaSafetyX/", "Sources/brahma/", "Sources/", "Tests/BrahmaCoreTests/"])
    }

    /// The scan is live: known sites are found (the kernel included), and the `alertScope` argument-list matcher reads to the
    /// matching `)`.
    @Test func scanFindsKnownSites() throws {
        let counts = try SafetyLint.scan(root: Self.root)
        // S5: the engine and the CLI start nothing themselves; the one `posix_spawn` is the kernel's `Spawn.launch`.
        #expect(counts[.spawn]?["Sources/BrahmaSafety/Process/Spawn.swift"] == 1, "spawn: the kernel's Spawn is the one posix_spawn")
        func spawn(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.spawn.pattern).count }
        #expect(spawn("let p = Process()\np.executableURL = URL(fileURLWithPath: \"/usr/bin/env\")") == 2)
        #expect(spawn("posix_spawn(&pid, exe, &a, &b, &argv, &envp)\nlet argv = [ \"git\", \"status\"]") == 2)
        #expect(spawn("try Spawn.run(tools.git, [\"status\"], cwd: dir, env: env, timeout: .seconds(1), outputCap: 1)") == 0)
        // S7: the factory is the only place a policy is built; the check runner names its purpose.
        #expect((counts[.sandboxPolicy]?["Sources/BrahmaSafety/Policy/SandboxPolicyFactory.swift"] ?? 0) > 0,
                "sandboxPolicy: the factory builds the policies")
        #expect(counts[.sandboxPolicy]?["Sources/BrahmaCore/Sandbox/SandboxedCheckRunner.swift"] == nil, "sandboxPolicy: the check runner builds none")
        // S12b: `legacyExtract` is gone: no source names it (the archive members are read in the helper), and no exemption is left.
        #expect(counts[.sandboxPolicy]?["Sources/BrahmaCore/Refs/TextExtract.swift"] == nil, "sandboxPolicy: legacyExtract is gone")
        #expect(SafetyLint.Rule.sandboxPolicy.zeroExempt.isEmpty, "sandboxPolicy: no exemption is left")
        func policyLiteral(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.sandboxPolicy.pattern).count }
        #expect(policyLiteral("let p = SandboxPolicy(writable: [w], readable: [], network: .none, toolchain: false)") == 1)
        #expect(policyLiteral("SandboxPolicyFactory.legacyExtract(unzipped: o, held: h, program: u, memoryLimit: 1, baseline: b)") == 1)
        #expect(policyLiteral("SandboxPolicyFactory.decide(.check(.submit), principals: p, places: x, network: n, baseline: b)") == 0)
        #expect((counts[.descriptor]?["Sources/BrahmaSafety/Path/EngineFiles.swift"] ?? 0) > 0, "descriptor: the kernel is scanned")
        // S4: every `EngineAlerts.raise` names its scope (the compiler requires it too).
        #expect(counts[.alertScope]?.isEmpty ?? true, "alertScope: \(counts[.alertScope] ?? [:])")

        // `failOpen`: the three shapes of spec §6.8.2 plus spec §6.7's empty `catch` and `catch` ending in `return true`.
        func failOpen(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.failOpen.pattern).count }
        #expect(failOpen("let x = try? f()") == 1)
        #expect(failOpen("let ok = flag ?? true\nlet no = flag ??  false") == 2)
        #expect(failOpen("do { try f() } catch {}") == 1)
        #expect(failOpen("do { try f() } catch let e as Boom {\n    \n}") == 1)
        #expect(failOpen("do { try f() } catch {\n    log(error)\n    return true\n}") == 1)
        #expect(failOpen("do { try f() } catch { return false }") == 0)
        #expect(failOpen("do { try f() } catch { log(error) }") == 0)
        #expect(failOpen("do { try f() } catch { return trueish }") == 0)
        #expect(failOpen("let entry? = x; let y = a ?? trueValue") == 0)
        // S4 fix round 1 (M3): the shapes the first matcher missed, one each, and their near misses.
        #expect(failOpen("do { try f() } catch { return true; }") == 1, "a trailing semicolon")
        #expect(failOpen("do { try f() }\ncatch\n{\n    log(error)\n    return true\n}") == 1, "the `{` on the next line")
        #expect(failOpen("do { try f() } catch let e as Boom\n{\n}") == 1, "an empty body opened on the next line")
        #expect(failOpen("do { try f() } catch {\n    if bad { log(error) }\n    for x in y { if x { z() } }\n    return true\n}") == 1,
                "nested blocks before the `return true`")
        #expect(failOpen("do { try f() } catch { return (true) }") == 1, "a parenthesized `true`")
        #expect(failOpen("do { try f() } catch { () }") == 1, "an empty tuple is an empty body")
        #expect(failOpen("let ok = flag ?? (true)\nlet no = flag ?? ( false )") == 2, "a parenthesized default")
        #expect(failOpen("return row.map { (true, $0) } ?? (false, nil)") == 0, "a tuple default is not a `Bool` default")
        #expect(failOpen("do { try f() } catch {\n    if bad { return true }\n    log(error)\n}") == 0, "`return true` not last")
        #expect(failOpen("do { try f() } catch { return (trueish) }") == 0)
        #expect(failOpen("do { try f() } catch { (log(error)) }") == 0)

        // `publicBool` (Ruling S4-B): a public function returning `Bool`, on one line or several; never an internal one or one
        // returning a `Decision`.
        func publicBool(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.publicBool.pattern).count }
        #expect(publicBool("public static func isAllowed(_ x: Int) -> Bool { true }") == 1)
        #expect(publicBool("public func check(\n    _ x: Int\n) throws -> Bool {\n    true\n}") == 1)
        #expect(publicBool("public nonisolated func ok() -> Bool? { nil }") == 1)
        #expect(publicBool("func internalCheck() -> Bool { true }") == 0)
        #expect(publicBool("public func decide() -> Decision<Int> { .deny(\"no\") }\nfunc other() -> Bool { true }") == 0)
        #expect(publicBool("public var isOK: Bool { true }") == 0)

        // `idSubject` (S6 fix round 2, M-e): an id-based resolution of a held-record action; never `resolve(holding:)` nor
        // the rows that have no held form.
        func idSubject(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.idSubject.pattern).count }
        #expect(idSubject("let set = resolver.resolve(.preview(surfaceId: surface.id))") == 1)
        #expect(idSubject("r.resolve( .mainSmoke(companyId: cid)); r.resolve(.release(releaseId: id))") == 2)
        #expect(idSubject("resolve(.verificationRun(runId: id))\nresolve(.mergeRun(runId: id))") == 2)
        #expect(idSubject("resolver.resolve(holding: .preview(surface))") == 0)
        #expect(idSubject("resolver.resolve(.worktree(companyId: c, key: k)); resolver.resolve(.engine)") == 0)

        // The matcher: no `scope:` → a hit; `scope:` anywhere in the argument list, across lines and nested calls → none;
        // parentheses in string literals and interpolations do not end the list early.
        func unscoped(_ code: String) -> Int { SafetyLint.alertScopeHits(in: code).count }
        #expect(unscoped(#"try EngineAlerts.raise(store: store, text: "x", now: now)"#) == 1)
        #expect(unscoped(#"try EngineAlerts.raise(store: store, text: "x", now: now, scope: .company(id))"#) == 0)
        #expect(unscoped("try EngineAlerts.raise(store: store, text: text(for: a),\n    now: now,\n    scope: .allCompanies(.doctor))") == 0)
        #expect(unscoped(#"try EngineAlerts.raise(store: s, text: "(scope: none) \(flat(x))", now: n)"#) == 1)
        #expect(unscoped(#"try EngineAlerts.raise(store: s, text: "a ) b", now: n, scope: .company(c))"#) == 0)
        #expect(unscoped(#"let scope = 1; try EngineAlerts.raise(store: s, text: "x", now: n); use(scope: scope)"#) == 1)
        #expect(unscoped(#"EngineAlerts.raise(store: s, text: "x", now: n)\nEngineAlerts.raise(store: s, text: "y", now: n, scope: .company(c))"#) == 1)
    }
}
