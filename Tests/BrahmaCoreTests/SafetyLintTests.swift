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
        case spawn, sandboxPolicy, descriptor, fileAPI, dirWalk, loopbackHTTP, failOpen, alertScope, turnScope, publicBool, idSubject, prompt,
             trustedToken, promptEscape, pathSplit, slashLiteral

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
        /// calls `resolve(` on one, so it needs no exemption.
        var pattern: String {
            switch self {
            case .spawn: return #"\bProcess\(\)|\bposix_spawn\(|"/usr/bin/env"|\[\s*"git""#
            case .sandboxPolicy: return #"\bSandboxPolicy\(|\blegacyExtract\("#
            // S15: a method call (`fs.open(`, `dir.openEntry(`: the kernel's own APIs) is not a raw descriptor call; a
            // module-qualified one (`Darwin.realpath(`) is.
            case .descriptor: return #"(?:(?<![\w.])|\b(?:Darwin|Glibc|Foundation)\.)(?:open|openat|fstatat|lstat|readlink|realpath)\(|\bO_NOFOLLOW\b"#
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
            // S14b (spec §6.6.5): every tool output is built by the renderer; the temporary shim is gone for good.
            case .prompt: return #"\bToolOutputLegacy\b|\.legacy\(|\bfunc\s+legacy\("#
            // S14 fix round 1 (S14-R13 item 2): a `TrustedToken` conformance makes a type's text engine text; only the kernel's
            // `Trusted.swift` and the engine's `PromptTokens.swift` declare one (`zeroExempt`).
            case .trustedToken:
                return #"\b(?:extension|struct|enum|class|actor|protocol)\s+[\w.]+(?:<[^>{]*>)?\s*:[^{]*?\bTrustedToken\b"#
            // The prompt escape hatches: engine-assembled strings shown as clean values (`\(engine:)`, both overloads,
            // `Untrusted.engine`, `PromptJSON.engine`, `engineLines`, `ToolError(engineText:)`), gated strings (`\(shown:)`) and
            // agent text by author (`Untrusted.agent`). Per file, baseline-bounded: the count only shrinks.
            // S14 fix round 2: also every literal clean taint argument (`taint: .clean`, a trailing positional `.clean`,
            // `TaintState.clean`: covers `.agent(…, .clean)` (a trailing `.clean` after the comma the `.agent(` alternative
            // took is still counted: lookbehind), `Untrusted(…, taint: .clean)` and
            // `.optional(…, taint: .clean)`), owner text (`Untrusted.owner(`, always spelled out) and `EnumSpelling(`.
            case .promptEscape:
                return #"\\\(\s*(?:engine|shown)\s*:|\bUntrusted\.(?:engine|agent|owner)\(|\bPromptJSON\.engine\(|(?<![\w.])\.engine\(|"#
                    + #"(?<![\w.])\.agent\([^()\n:]*,|\bengineLines\(|\bToolError\(\s*engineText\s*:|"#
                    + #"\btaint:\s*\.clean\b|(?<=,)\s*\.clean\s*\)|\bTaintState\.clean\b|\bEnumSpelling\("#
            // A path split on Swift Character (`split(separator: "/")` on a String, Substring or its scalars,
            // `Character("/")`, a `whereSeparator` closure naming `"/"`, `components(separatedBy: "/")`): `/`
            // followed by a combining mark is one Character, so `../\u{301}y` stays one name. Every split is on the byte
            // (`PathBytes`); a byte split (`split(separator: UInt8(ascii: "/"))`, `0x2f`) is not matched.
            case .pathSplit:
                return #"\.split\(\s*separator\s*:\s*(?:"/"|Character\(\s*"/"\s*\))|\.split\(\s*whereSeparator\s*:\s*\{[^}\n]*"/"|"#
                    + #"\bcomponents\(\s*separatedBy\s*:\s*(?:"/"|Character\(\s*"/"\s*\))"#
            // Any String comparison against a literal holding `/` (`contains`, `hasPrefix`, `hasSuffix`, `starts(with:)`,
            // `range(of:)`, `firstRange(of:)`, `firstIndex`/`lastIndex(of:)`, `replacingOccurrences(of:)`,
            // `components(separatedBy:)`, `split(separator:)`, `==`/`!=`, also with a prefix built as `root + "/"`): each
            // compares Characters, and `/` followed by a combining mark is one Character, so `a/\u{301}b`, `/\u{301}etc`,
            // `//\u{301}x` or `root/\u{301}x` slip past it. Every such comparison is on the bytes (`PathBytes`). A literal
            // followed by `.utf8` is a byte comparison and is not matched. Matched on code with comments blanked but string
            // literals kept (`slashLiteralCode`), so `"https://…"` and `"//"` are seen. Group 1 is the literal; exemptions:
            // `slashLiteralExempt` (by literal) and `slashLiteralRegexExempt` (a regular-expression line).
            case .slashLiteral:
                let lit = #""((?:[^"\\\n]|\\.)*/(?:[^"\\\n]|\\.)*)"(?!\s*\.utf8)"#
                return #"\.(?:contains|hasPrefix|hasSuffix|starts\(\s*with\s*:|range\(\s*of\s*:|firstRange\(\s*of\s*:|"#
                    + #"firstIndex\(\s*of\s*:|lastIndex\(\s*of\s*:|replacingOccurrences\(\s*of\s*:|components\(\s*separatedBy\s*:|"#
                    + #"split\(\s*separator\s*:)\(?\s*(?:[^"()\n]*\+\s*)?(?:Character\(\s*)?"# + lit
                    + #"|[!=]=\s*(?:Character\(\s*)?"# + lit + #"|"# + lit + #"\s*[!=]="#
            case .idSubject:
                return #"\bresolve\(\s*\.(?:preview\(\s*surfaceId\s*:|mainSmoke\(\s*companyId\s*:|release\(\s*releaseId\s*:|verificationRun\(|mergeRun\()"#
            }
        }

        /// The only directories a rule scans, when it is scoped (nil: every scanned root). A scoped rule is a zero rule there
        /// and has no baseline entries.
        var only: [String]? {
            switch self {
            case .publicBool: return Self.policyAndPrincipal
            case .pathSplit, .slashLiteral: return Self.pathCode
            case .spawn, .sandboxPolicy, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .idSubject,
                 .prompt, .trustedToken, .promptEscape:
                return nil
            }
        }

        /// Spec §6.7's policy and principal code: the brief's `Policy/` and `BrahmaCore/Principal/`, and the spec's
        /// `BrahmaSafety/Principal/` (not created yet; S6 may put the principal model there).
        /// The kernel and the engine: every path the engine opens, checks or compares is split here (`pathSplit`).
        static let pathCode = ["Sources/BrahmaSafety/", "Sources/BrahmaCore/"]

        /// `slashLiteral` literals that are not paths, each with its reason (the hit's group 1 must equal one).
        static let slashLiteralExempt: [String: String] = [
            "https://": "a URL scheme: an owner-configured endpoint is checked to be HTTPS (HumanTask, Hosting, ProviderProbe); not a path",
            "file://": "a URL scheme: a backup target given as a file URL (BackupTargets); the path after it goes through PathBytes",
            "://": "a URL scheme separator: a backup or WAL target, or a repository given as a URL (WALShipping, BackupTargets, RepoImport); not a path",
        ]

        /// `slashLiteral` hits on a line that matches with `.regularExpression`: not a Character comparison
        /// (`NSRegularExpression` matches UTF-16 code units, where `/` is always its own unit).
        static let slashLiteralRegexExempt = "options: .regularExpression"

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
            case .alertScope, .idSubject, .prompt: return SafetyLint.scanned.map { $0 + "/" }
            case .trustedToken: return (SafetyLint.scanned + Self.appAndHelpers).map { $0 + "/" }
            case .publicBool: return Self.policyAndPrincipal
            case .pathSplit, .slashLiteral: return Self.pathCode
            // S7: every Seatbelt policy comes from `SandboxPolicyFactory` (spec §6.3.4): a policy literal (or the one legacy
            // entry) appears only in the kernel's `Policy/`, everywhere else none: the app, its model, the Keychain and
            // MapKit modules and the PDF helper included (S7 fix round 1, M8: `alsoScanned`).
            case .sandboxPolicy:
                return ["Sources/BrahmaCore/", "Sources/brahma/", "Sources/BrahmaSafety/Path/", "Sources/BrahmaSafety/Process/",
                        "Sources/BrahmaSafety/Prompt/", "Sources/BrahmaSafety/Sandbox/"] + Self.appAndHelpers.map { $0 + "/" }
            // S9: every loopback request of a preview goes through the helper (`PreviewLoopback`); the engine sends none
            // from `Preview/` (spec §6.8.2).
            case .loopbackHTTP: return ["Sources/BrahmaCore/Preview/"]
            // S15 (spec §6.8.2): raw file APIs are zero in the agent-facing directories. S15 split (ruling S15-R1): `Refs/`,
            // `Preview/` and `MCP/` now; `Merge/`, `Changes/` and `Store/Store+Artifacts.swift` join when S10–S12 land.
            case .descriptor, .fileAPI, .dirWalk: return Self.agentFacing
            case .turnScope, .promptEscape:
                return []
            }
        }

        /// Roots scanned for this rule alone, beyond `scanned` (S7 fix round 1, M8): the policy rule's zero scope covers every
        /// other module too, while their other hits (file APIs, spawns) stay outside the baseline.
        var alsoScanned: [String] {
            switch self {
            case .sandboxPolicy, .trustedToken: return Self.appAndHelpers
            case .spawn, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .publicBool, .idSubject,
                 .prompt, .promptEscape, .pathSplit, .slashLiteral:
                return []
            }
        }

        /// The agent-facing directories of spec §6.8.2 that are zero for the raw file APIs so far (S15 split).
        static let agentFacing = ["Sources/BrahmaCore/Refs/", "Sources/BrahmaCore/Preview/", "Sources/BrahmaCore/MCP/"]

        /// S15 split (ruling S15-R1): files in `agentFacing` whose raw file APIs stay until their task, each bounded by the
        /// baseline meanwhile.
        static let rawFileExempt: [String: String] = [
            "Sources/BrahmaCore/Refs/SafeGit.swift":
                "S10: the live diff (`worktreeDiff`, `worktreeStatus`) moves into the helper; its call dirs and copies go with it",
            "Sources/BrahmaCore/Refs/TextExtract.swift":
                "S12: text extraction moves into the helper (`extractText`); the archive's 0700 call dir goes with it",
            "Sources/BrahmaCore/Refs/SandboxedPDFReader.swift":
                "S12: PDF text moves into the helper (`extractText`); the 0700 call dir and the reader lookup go with it",
            "Sources/BrahmaCore/Refs/RefTaint.swift":
                "S11: the artifact copy listing (`ArtifactCopyListing`, a no-follow descriptor walk of `.brahma/artifacts`) moves into the helper with `stageCopy`",
            "Sources/BrahmaCore/Preview/BackendAdapter.swift":
                "S11: the OpenAPI copy moves into the helper (`stageCopy`)",
            "Sources/BrahmaCore/Preview/AppleAdapters.swift":
                "remaining S15 work after S10–S12: the agent-built app bundle (`realpath` containment, Info.plist, executable) and the engine-written simulator log go to `Place`/`SafeFS`",
            "Sources/BrahmaCore/Preview/CLIAdapter.swift":
                "remaining S15 work after S10–S12: the engine-written preview log is sealed by path (`O_NOFOLLOW` at the end only); it goes to `EngineFiles.openFileNoFollow`",
            "Sources/BrahmaCore/Refs/Purge.swift":
                "engine-owned: the purge fence's lock and holder files under the data home's `run` (never an agent place)",
            "Sources/BrahmaCore/Refs/Vault.swift":
                "engine-owned: a fresh 0700 directory under the data home's `tmp`",
            "Sources/BrahmaCore/Refs/OpenRef.swift":
                "engine-owned: removes its own 0700 temp directory under the data home's `tmp`",
            "Sources/BrahmaCore/Refs/RefResolver.swift":
                "engine-owned: its own 0700 temp directories under the data home's `tmp` (or the process temp dir)",
            "Sources/BrahmaCore/MCP/ExtensionTools.swift":
                "engine-owned: removes the extension staging directory it made under the data home",
        ]

        static func stem(_ path: String) -> String { String(path.split(separator: "/").last ?? "").replacingOccurrences(of: ".swift", with: "") }

        static let appAndHelpers = ["Sources/BrahmaApp", "Sources/BrahmaAppModel", "Sources/BrahmaKeychain", "Sources/BrahmaMapKit",
                                    "Sources/brahma-pdf"]

        /// Files inside a `zero` directory whose hits are not what the rule hunts, each with its reason (spec §6.8.2: "ClaudeSettings'
        /// script-text line allowlisted with a reason"). Exempt from the zero check only; the baseline still bounds their count.
        var zeroExempt: [String: String] {
            switch self {
            case .spawn:
                return ["Sources/BrahmaCore/Sandbox/ClaudeSettings.swift":
                            "script text, not a spawn: `ShellPrefix.tools` names the absolute tools (`/usr/bin/env -i`) the agent's shell prefix script runs; the engine spawns nothing here"]
            case .sandboxPolicy:
                return ["Sources/BrahmaCore/Refs/TextExtract.swift":
                            "removed in S12: `SandboxedUnzipReader`'s policy is `SandboxPolicyFactory.legacyExtract`, the one policy not yet decided by purpose, until text extraction moves into the helper (`.helper(.extractText)`)"]
            case .loopbackHTTP:
                return ["Sources/BrahmaCore/Preview/Supervision.swift":
                            "defines `HTTPProbing` and `URLSessionHTTPProbe` for the engine's non-loopback users (the deployed-site smoke until S9b, the release executor's and provider probe's owner-configured endpoints); no preview sends through them since S9"]
            case .trustedToken:
                return ["Sources/BrahmaSafety/Prompt/Trusted.swift":
                            "the kernel's tokens: grammar-checked values, engine enum spellings, clocks and amounts",
                        "Sources/BrahmaCore/Turns/PromptTokens.swift":
                            "the engine enums whose every raw value is a case the engine declares"]
            // Each rule exempts only the files it has a hit in (an exemption names a file the baseline bounds).
            case .descriptor:
                return Self.rawFileExempt.filter { ["Purge", "RefTaint", "SafeGit", "AppleAdapters", "BackendAdapter", "CLIAdapter"].contains(Self.stem($0.key)) }
            case .fileAPI:
                return Self.rawFileExempt.filter { ["OpenRef", "Purge", "RefResolver", "SafeGit", "SandboxedPDFReader", "TextExtract", "Vault", "ExtensionTools"].contains(Self.stem($0.key)) }
            case .dirWalk:
                return Self.rawFileExempt.filter { Self.stem($0.key) == "Purge" }
            case .failOpen, .alertScope, .turnScope, .publicBool, .idSubject, .prompt, .promptEscape:
                return [:]
            // None: every split in the kernel and the engine is on the byte (`PathBytes`), the non-filesystem ones too (a
            // ref id, a URL path, a handbook page, a glob): a byte split is never wrong for `/`, and one rule with no
            // exemption cannot be satisfied by a filesystem split that was judged "not a path". `PathBytes.swift` itself
            // splits `[UInt8]` on `slash`, which the pattern does not match.
            case .pathSplit, .slashLiteral:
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
                    let found = rule == .alertScope ? alertScopeHits(in: code)
                        : rule == .slashLiteral ? slashLiteralHits(in: slashLiteralCode(text))
                        : regexHits(in: code, pattern: rule.pattern)
                    out[rule, default: []] += found.map { Hit(path: path, line: $0.line, text: $0.text) }
                }
            }
        }
        // The roots a rule scans alone (`alsoScanned`), for that rule's pattern only.
        for rule in Rule.allCases {
            for dir in rule.alsoScanned {
                for (path, text) in try sources(under: dir, root: root) {
                    let code = EngineGitGuardTests.code(text)
                    let found = rule == .alertScope ? alertScopeHits(in: code) : regexHits(in: code, pattern: rule.pattern)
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
    /// `Sources/BrahmaCore/RefsX/…`.
    static func zeroOffenders(_ hits: [Hit], zero: [String], exempt: [String: String] = [:]) -> [Hit] {
        let dirs = zero.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        return hits.filter { hit in dirs.contains { hit.path.hasPrefix($0) } && exempt[hit.path] == nil }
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
    /// Controller ruling S15-R3: the baseline is shrink-only except for `BrahmaSafety/Path/EngineFiles.swift`, the kernel file
    /// where raw descriptor calls belong; its `descriptor` count rose 55 → 68 with the S15-R2 round-3 anchored-root helpers
    /// (accepted; 67 after ruling S15-R5). The JSON has no comment field (any key must be a rule), so rulings are recorded here and in the plan.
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

    static func regexHits(in code: String, pattern: String) -> [(line: Int, text: String)] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { m in
            (line(of: m.range.location, in: ns), lineText(at: m.range.location, in: ns))
        }
    }

    /// `slashLiteral` hits less the exempt ones (a URL-scheme literal, a regular-expression line).
    static func slashLiteralHits(in code: String) -> [(line: Int, text: String)] {
        let regex = try! NSRegularExpression(pattern: Rule.slashLiteral.pattern)
        let ns = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let literal = (0..<m.numberOfRanges).dropFirst().compactMap { i -> String? in
                m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
            }.first ?? ""
            let text = lineText(at: m.range.location, in: ns)
            if Rule.slashLiteralExempt[literal] != nil || text.contains(Rule.slashLiteralRegexExempt) { return nil }
            return (line(of: m.range.location, in: ns), text)
        }
    }

    /// `text` with `//` comments blanked outside string literals (`EngineGitGuardTests.code` blanks from the first `//`,
    /// a URL's included). Block comments are not blanked.
    static func slashLiteralCode(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let chars = Array(line)
            var inString = false, i = 0
            while i < chars.count {
                if chars[i] == "\\" && inString { i += 2; continue }
                if chars[i] == "\"" { inString.toggle() }
                if !inString, chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                    return String(chars[..<i]) + String(repeating: " ", count: chars.count - i)
                }
                i += 1
            }
            return String(line)
        }.joined(separator: "\n")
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
        #expect(counts[.sandboxPolicy]?["Sources/BrahmaCore/Refs/TextExtract.swift"] == 1, "sandboxPolicy: the one legacyExtract caller")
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
        // `prompt` (S14b): the tool-output shim, by any spelling.
        func prompt(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.prompt.pattern).count }
        #expect(prompt("return .legacy(text, tool: name)") == 1)
        #expect(prompt("ToolOutputLegacy.allowed.contains(n)") == 1)
        #expect(prompt("public static func legacy(_ s: String) -> RenderedPrompt") == 1)
        #expect(prompt("SandboxPolicyFactory.legacyExtract(x); b.literal(t)") == 0)
        // `trustedToken` (S14 fix round 1, item 2): a conformance in any spelling; never a use of the protocol.
        func token(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.trustedToken.pattern).count }
        #expect(token("extension AgentState: TrustedToken {}") == 1)
        #expect(token("public struct Name: Sendable, TrustedToken {\n    let trustedText: String\n}") == 1)
        #expect(token("enum Kind: String,\n    Codable, TrustedToken { case a }") == 1)
        #expect(token("struct Box<T>: TrustedToken where T: Sendable { }") == 1)
        #expect(token("extension Swift.String: BrahmaSafety.TrustedToken {}") == 1)
        #expect(token("protocol Sneaky: TrustedToken {}") == 1)
        #expect(token("func f(_ t: some TrustedToken) {}\nlet x: any TrustedToken = y\nextension TrustedToken where Self: RawRepresentable {}") == 0)
        #expect(token("struct Plain: Sendable { var t: TrustedToken? }") == 0)
        #expect(counts[.trustedToken]?.keys.sorted() == ["Sources/BrahmaCore/Turns/PromptTokens.swift", "Sources/BrahmaSafety/Prompt/Trusted.swift"],
                "trustedToken: \(counts[.trustedToken] ?? [:])")
        // S15 `descriptor`: a raw call (bare or module-qualified) counts; a method of the kernel's types does not.
        func descriptor(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.descriptor.pattern).count }
        #expect(descriptor("let fd = open(p, O_RDONLY | O_NOFOLLOW); lstat(p, &st); Darwin.realpath(p, nil); Glibc.openat(d, n, 0)") == 5)
        #expect(descriptor("let file = try fs.open(rel, inWorktree: k, maxBytes: 1); try dir.openEntry(n); x.realpath(p)") == 0)
        // `promptEscape`: every escape hatch, by any spelling the engine uses; never a label or another type's member.
        func escape(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.promptEscape.pattern).count }
        #expect(escape(#"b.fields("x \(engine: s) y \( engine : n) z")"#) == 2)
        #expect(escape(#"let l: FieldLine = "\(shown: t, from: f, taint: .clean)""#) == 2, "the hatch and its clean taint")
        #expect(escape("let u = Untrusted.engine(s); b.quote(nil, .engine(t), maxChars: 1, maxLines: 1, whenTainted: .frame)") == 2)
        #expect(escape(#"o["a"] = PromptJSON.engine(x); o["b"] = .engine("@" + y)"#) == 2)
        #expect(escape("return engineLines(text)\nthrow ToolError(engineText: e.message)\nthrow ToolError( engineText : m)") == 3)
        #expect(escape("let t = Untrusted.agent(a.title, a.id, .clean)\nb.field(\"T: \", .agent(item.title, author, spec), max: 1, whenTainted: .frame)") == 3, "two hatches and a clean taint")
        #expect(escape("let p = ToolPaths.engine(); store.agent(id: x); store.agent(companyId: c, name: n); from: .agent(id)") == 0)
        #expect(escape("Provenance.agent(id); .agent(workspace: w, denied: d); func engine(_ s: String) -> Untrusted") == 0)
        #expect(escape("throw ToolError(message: \"no\")") == 0)
        // S14 fix round 2: literal clean taints, owner text and engine-enum spellings.
        #expect(escape("Untrusted(s, from: f, taint: .clean); .optional(x, from: f, taint: .clean, whenTainted: .frame)") == 2)
        #expect(escape("b.quote(nil, .agent(tail(x), id, .clean), maxChars: 1); let t = TaintState.clean") == 2)
        // S14 round 2 minors: the bare form is the hatch and its clean taint, two.
        #expect(escape("b.quote(nil, .agent(a, b, .clean), maxChars: 1)") == 2)
        #expect(escape("b.quote(nil, Untrusted.owner(card), maxChars: 1); EnumSpelling(t) { $0.label }") == 2)
        #expect(escape("let t: TaintState = .marked(a, r); guard x else { return .clean }; .from(c.taint)") == 0)
        func idSubject(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.idSubject.pattern).count }
        #expect(idSubject("let set = resolver.resolve(.preview(surfaceId: surface.id))") == 1)
        #expect(idSubject("r.resolve( .mainSmoke(companyId: cid)); r.resolve(.release(releaseId: id))") == 2)
        #expect(idSubject("resolve(.verificationRun(runId: id))\nresolve(.mergeRun(runId: id))") == 2)
        #expect(idSubject("resolver.resolve(holding: .preview(surface))") == 0)
        #expect(idSubject("resolver.resolve(.worktree(companyId: c, key: k)); resolver.resolve(.engine)") == 0)
        // `pathSplit`: every Character split on `/`, by any spelling; never a byte split or another separator.
        func pathSplit(_ code: String) -> Int { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.pathSplit.pattern).count }
        #expect(pathSplit(#"let a = p.split(separator: "/"); let b = p.dropFirst(3).split( separator : "/", maxSplits: 1)"#) == 2)
        #expect(pathSplit(#"p.unicodeScalars.split(separator: "/"); p.split(separator: Character("/"))"#) == 2)
        #expect(pathSplit(#"p.split(whereSeparator: { $0 == "/" }); p.components(separatedBy: "/")"#) == 2)
        #expect(pathSplit(#"t.split(whereSeparator: { $0.isWhitespace }).filter { !$0.contains("/") }"#) == 0)
        #expect(pathSplit(#"Array(p.utf8).split(separator: UInt8(ascii: "/")); b.split(separator: 0x2f); PathBytes.components(p)"#) == 0)
        #expect(pathSplit(#"t.split(separator: "\n"); t.components(separatedBy: ","); t.split(separator: ":")"#) == 0)
        #expect(try SafetyLint.hits(root: Self.root)[.pathSplit]?.isEmpty == true, "a path split on Character in the kernel or the engine")
        // `slashLiteral`: every Character comparison against a literal holding `/`; never a byte one or another literal.
        func slash(_ code: String) -> Int { SafetyLint.slashLiteralHits(in: SafetyLint.slashLiteralCode(code)).count }
        #expect(slash(#"!name.contains("/"); s.contains(Character("/")); p.firstIndex(of: "/"); p.lastIndex( of : "/")"#) == 4)
        #expect(slash(#"t.range(of: "/x/", options: .backwards); x[a...].contains("/../"); t.firstRange(of: "a/")"#) == 3)
        #expect(slash(#"!p.hasPrefix("/"); p.hasSuffix( "/" ); p.hasPrefix("//"); p.starts(with: "b/"); p.first == "/"; s.last != Character("/")"#) == 6)
        #expect(slash(#"p.hasPrefix(root + "/"); p.hasPrefix(a.path + "/x/"); s.replacingOccurrences(of: "/", with: "_"); s == "\(a)/b""#) == 4)
        #expect(slash(#"s.components(separatedBy: "a/"); s.split(separator: "/"); ".brahma/\(n)" == rel"#) == 3)
        #expect(slash(#"p.hasPrefix("./x") // p.hasPrefix("/")"#) == 1, "a comment is blanked, a literal holding // is not")
        #expect(slash(#"p.hasPrefix("./"); n.starts(with: "b/".utf8); PathBytes.hasPrefix(p, "/"); s.contains("-"); s.hasSuffix(".lock")"#) == 1)
        #expect(slash(#"u.hasPrefix("https://"); t.contains("://"); u.hasPrefix("file://")"#) == 0, "URL schemes are exempt")
        #expect(slash(#"s.range(of: "^[^/]+$", options: .regularExpression)"#) == 0, "a regular expression is not a Character comparison")
        #expect(SafetyLint.Rule.slashLiteralExempt.values.allSatisfy { !$0.isEmpty })
        #expect(try SafetyLint.hits(root: Self.root)[.slashLiteral]?.isEmpty == true, "a Character comparison with a / literal in the kernel or the engine")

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
