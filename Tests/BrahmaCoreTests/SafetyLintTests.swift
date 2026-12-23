import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaTestSupport

/// Plan S's safety lint (spec §6.8.2): a static scan of `Sources/BrahmaCore`, `Sources/brahma` and the kernel
/// `Sources/BrahmaSafety` (Ruling S3-2: a zero scope there needs it scanned) for the raw APIs the plan retires (spawns, policy literals, descriptors, file APIs, directory walks, loopback HTTP, fail-open shapes, unscoped alerts,
/// turn scopes). The path rules (`pathSplit`, `slashLiteral`, `pathPrefix`) also scan `Sources/BrahmaAppModel` and
/// `Sources/BrahmaKeychain` (slash sweep fix round 1). The counts are frozen in a checked-in baseline (`Fixtures/safety-lint-baseline.json`, rule → file → count)
/// that may only shrink: a count above its baseline fails, a file not in the baseline with a hit fails, a `zero` scope with a
/// hit fails, and a count below its baseline fails too, printing the baseline to paste, so a drop is recorded the moment it
/// happens. Same scan style as `EngineGitGuardTests` (comments blanked with its `code`).
enum SafetyLint {
    enum Rule: String, CaseIterable {
        case spawn, sandboxPolicy, descriptor, fileAPI, dirWalk, loopbackHTTP, failOpen, alertScope, turnScope, publicBool, idSubject, companyWorkspace,
             prompt, trustedToken, promptEscape, pathSplit, slashLiteral, pathPrefix, pathRemove, unixSocket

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
            // S9 fix round 2 (Ruling S9-R5): the type's call in any spelling (`CompanyWorkspace(`, `CompanyWorkspace (`,
            // `CompanyWorkspace.init(`) and any typealias of the type. S9b fix round 1: `CompanyWorkspace.init` unapplied
            // too (a reference called later through a value). Its label signature with no type name (`.init(companyId:
            // …, place:`, a typealias' call) is found by `companyWorkspaceLabelHits`, whatever the first label's value nests.
            // S9b fix round 2: the metatype (`CompanyWorkspace.self`, whose `.init` is called later), an extension of the type
            // (an init added inside it), a parenthesized type name (`(CompanyWorkspace)(…)`) and the backticked name.
            case .companyWorkspace:
                return #"\bCompanyWorkspace\s*(?:\.\s*init\b\s*\(?|\()|\btypealias\s+\w+\s*=\s*(?:\w+\s*\.\s*)*CompanyWorkspace\b"#
                    + #"|\bCompanyWorkspace\s*\.\s*self\b|\bextension\s+(?:\w+\s*\.\s*)*CompanyWorkspace\b|\(\s*CompanyWorkspace\s*\)|`CompanyWorkspace`"#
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
                return Self.promptEscapeAlternatives.joined(separator: "|")
            // A path split on Swift Character (`split(separator: "/")` on a String, Substring or its scalars,
            // `Character("/")`, a `whereSeparator` closure naming `"/"`, `components(separatedBy: "/")`): `/`
            // followed by a combining mark is one Character, so `../\u{301}y` stays one name. Every split is on the byte
            // (`PathBytes`); a byte split (`split(separator: UInt8(ascii: "/"))`, `0x2f`) is not matched.
            // Plan S combine (final review, should-fix 5): a removal goes through `BoundedRemoval` (a recursive one, strictly
            // under a named root, never a source tree), `ContainedRemoval` or `EngineFiles.removeEntry` (by descriptor). A raw
            // `removeItem(` is zero everywhere but the files `pathRemoveAllowed` lists, each with its reason, its count
            // baseline-bounded (only shrinks). Plan S final minors (8): so are the other path-string removals and moves —
            // `unlink(` and `rename(` (the C calls: a bare or module-qualified call, not a method `x.rename(` and not a
            // declaration `func rename(`; the descriptor-relative `unlinkat(`/`renameat(` are not matched) and `moveItem(`.
            case .pathRemove:
                return #"\.removeItem\(|\.moveItem\(|(?:(?<![\w.])(?<!func )|\b(?:Darwin|Glibc|Foundation)\.)(?:unlink|rename)\("#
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
            // `slashLiteralExempt` (by literal), a call whose own argument list holds `.regularExpression`
            // (`slashLiteralRegexExempt`, per match), and `siteExempt` (per match).
            case .slashLiteral:
                let lit = #""((?:[^"\\\n]|\\.)*/(?:[^"\\\n]|\\.)*)"(?!\s*\.utf8)"#
                return #"\.(?:contains|hasPrefix|hasSuffix|starts\(\s*with\s*:|range\(\s*of\s*:|firstRange\(\s*of\s*:|"#
                    + #"firstIndex\(\s*of\s*:|lastIndex\(\s*of\s*:|replacingOccurrences\(\s*of\s*:|components\(\s*separatedBy\s*:|"#
                    + #"split\(\s*separator\s*:)\(?\s*(?:[^"()\n]*\+\s*)?(?:Character\(\s*)?"# + lit
                    + #"|[!=]=\s*(?:Character\(\s*)?"# + lit + #"|"# + lit + #"\s*[!=]="#
            // Slash sweep fix round 1: a Character prefix, suffix or substring check against a variable (`hasPrefix(root)`,
            // `contains(prefix)`, `starts(with: base)`), where the receiver or the argument is named like a path (`pathPrefixName`),
            // and a Character `dropFirst`/`dropLast` by a `.count` (`dropFirst(root.count + 1)`): `slashLiteral` sees only a
            // literal, and a prefix held in a variable that ends in `/` (`"item/"`, `"refs/brahma/shares/"`, `<home>/`) misses
            // `item/\u{301}K`; a Character count after a byte check is one short on a fused `/`. Matched by
            // `pathPrefixHits`, which reads the argument to its matching `)`: a literal argument (`slashLiteral`'s), a byte
            // comparison (a `utf8`, `utf16` or `unicodeScalars` receiver, a `.utf8` argument, `PathBytes.`), a closure or
            // `where:` argument and a `utf8.count` are not hits. Exemptions: `siteExempt` only, per match, each with its reason.
            case .pathPrefix:
                let part = #"[\w$]+(?:\([^()\n]*\)|\[[^\[\]\n]*\])?\??"#
                return #"((?:"# + part + #"\.)*"# + part + #")?\.(hasPrefix|hasSuffix|contains|starts\(\s*with\s*:|dropFirst|dropLast)"#
            // Plan R Task 14 (SVC-4 security review): sockets go through the kernel's `LocalSocket` (a Unix-domain socket)
            // or one of the reviewed AF_INET sites (`unixSocketAllowed`). Read on `unixSocketCode` (comments and string
            // contents blanked, interpolations kept), per file less `unixSocketExempt`. Matched (the SVC-4 lint review's
            // fix-check: every evasion it compiled):
            // - any bare use of socket, socketpair, bind, connect, accept/accept4, listen, getpeereid or dlsym, with or
            //   without backticks: a call (white space before the `(` or not), a value (`= connect`, `[connect]`,
            //   `{ connect }`, `return connect`, `connect as …`, a typed `@convention(c)` reference). Not a member (`.connect`),
            //   a `func`, `case`, `let` or `var` declaration of that name, or a label (`connect:`);
            // - the module-qualified name (`Darwin.connect`, `Glibc . bind`, `Musl.socket`, `Foundation.listen`);
            // - Network.framework (`NWConnection`, `NWListener`, `NWEndpoint`, `.unix(path:)`), `CFSocket…`, `AF_`/`PF_`
            //   `UNIX`/`LOCAL`, `sockaddr_un`, `LOCAL_PEER…`, and the other symbol lookups (`NSAddressOfSymbol`,
            //   `CFBundleGetFunctionPointerForName`);
            // - the SVC-5 security re-check (d): `@_silgen_name`, `@_extern` and `@_cdecl` (each binds a Swift name to any C
            //   symbol, a socket call included), banned outright in every root this rule scans. A C target added later must be
            //   scanned too.
            case .unixSocket:
                let names = #"(?:socketpair|socket|bind|connect|accept4|accept|listen|getpeereid|dlsym)"#
                return #"(?<![\w.])(?<!func )(?<!case )(?<!let )(?<!var )`?"# + names + #"`?(?![\w:`])"#
                    + #"|\b(?:Darwin|Glibc|Musl|Foundation)\s*\.\s*`?"# + names + #"`?(?!\w)"#
                    + #"|\bNW(?:Connection|Listener|Endpoint)\b|\.unix\(\s*path\s*:|\bCFSocket\w*|\b(?:AF|PF)_(?:UNIX|LOCAL)\b"#
                    + #"|\bsockaddr_un\b|\bLOCAL_PEER\w*|\bNSAddressOfSymbol\b|\bCFBundleGetFunctionPointerForName\b"#
                    + #"|@_silgen_name\b|@_extern\b|@_cdecl\b"#
            case .idSubject:
                return #"\bresolve\(\s*\.(?:preview\(\s*surfaceId\s*:|mainSmoke\(\s*companyId\s*:|release\(\s*releaseId\s*:|verificationRun\(|mergeRun\()"#
            }
        }

        /// `promptEscape`'s alternatives, in order (`pattern` joins them). `promptEscapeHits` scans a file with no
        /// `commaClean` site without that alternative: it starts after a comma at any run of white space, and over a file whose
        /// comments are blanked into long runs of spaces ICU retried it at every space of the run (quadratic: minutes a scan).
        static let promptEscapeAlternatives = [
            #"\\\(\s*(?:engine|shown)\s*:"#, #"\bUntrusted\.(?:engine|agent|owner)\("#, #"\bPromptJSON\.engine\("#, #"(?<![\w.])\.engine\("#,
            #"(?<![\w.])\.agent\([^()\n:]*,"#, #"\bengineLines\("#, #"\bToolError\(\s*engineText\s*:"#,
            #"\btaint:\s*\.clean\b"#, commaClean, #"\bTaintState\.clean\b"#, #"\bEnumSpelling\("#,
        ]

        /// A trailing positional `.clean` (`promptEscape`), matched from just after its comma.
        static let commaClean = #"(?<=,)\s*\.clean\s*\)"#
        /// Where `commaClean` can match: its comma and its match (`commaClean` matches at an offset exactly when this
        /// matches one before it).
        static let commaCleanSite = #",\s*\.clean\s*\)"#

        /// The only directories a rule scans, when it is scoped (nil: every scanned root). A scoped rule is a zero rule there
        /// and has no baseline entries. Plan R (SVC-1): each scope is followed through `MovedPaths.expanded`, so code moved out
        /// of a scoped directory stays in the scope; the scopes as written are `declaredOnly`.
        var only: [String]? { declaredOnly.map { MovedPaths.expanded($0) } }

        var declaredOnly: [String]? {
            switch self {
            case .publicBool: return Self.policyAndPrincipal
            case .pathSplit, .slashLiteral, .pathPrefix: return Self.pathCode
            case .spawn, .sandboxPolicy, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .idSubject,
                 .companyWorkspace, .prompt, .trustedToken, .promptEscape, .pathRemove, .unixSocket:
                return nil
            }
        }

        /// Spec §6.7's policy and principal code: the brief's `Policy/` and `BrahmaCore/Principal/`, and the spec's
        /// `BrahmaSafety/Principal/` (not created yet; S6 may put the principal model there).
        /// The kernel and the engine: every path the engine opens, checks or compares is split here (`pathSplit`); and the
        /// app's model and the Keychain module (slash sweep fix round 1), which check paths of their own (a worktree to watch,
        /// a document under a workspace, an artifact's navigation root, the trusted executables).
        /// Plan R (SVC-1): plus every core target split out of BrahmaCore (`MovedPaths.targetRoots`) and the engine's service
        /// targets once they exist (`serviceRoots`): the socket and lock paths they build are engine paths too.
        static var pathCode: [String] {
            ["Sources/BrahmaSafety/"] + MovedPaths.targetRoots(of: "Sources/BrahmaCore").map { $0 + "/" }
                + SafetyLint.scanned.filter(SafetyLint.serviceRoots.contains).map { $0 + "/" }
                + ["Sources/BrahmaAppModel/", "Sources/BrahmaKeychain/"]
        }

        /// The roots `pathCode` adds to `scanned`.
        static let pathCodeAlso = ["Sources/BrahmaAppModel", "Sources/BrahmaKeychain"]

        /// `pathPrefix`: a receiver or argument named like a path, a root, a ref or a prefix.
        static let pathPrefixName = #"path|root|dir|base|prefix|ref|branch|link|folder|home"#

        /// `slashLiteral` literals that are not paths, each with its reason (the hit's group 1 must equal one).
        /// Slash sweep fix round 1: `://` and `file://` are no longer exempt; a scheme is split by bytes (`PathBytes.splitScheme`).
        static let slashLiteralExempt: [String: String] = [
            "https://": "a URL scheme: an owner-configured endpoint is checked to be HTTPS (HumanTask, Hosting, ProviderProbe); a fused `/` there fails the check closed; not a path",
        ]

        /// A `slashLiteral` hit whose own call's argument list (to its matching `)`) holds this: not a Character comparison
        /// (`NSRegularExpression` matches UTF-16 code units, where `/` is always its own unit). Per match: another comparison on
        /// the same line is still a hit.
        static let slashLiteralRegexExempt = ".regularExpression"

        /// Per-match exemptions of the `slashLiteral` and `pathPrefix` rules: file → the hit's call as matched (`siteSnippet`:
        /// the receiver, the method and its argument list, whitespace runs collapsed) → why it is not a Character comparison
        /// of a path. Each must still match (`exemptionsAreLive`). Plan R (SVC-1): keyed by each file's current path (`MovedPaths`).
        var siteExempt: [String: [String: String]] { MovedPaths.rekeyed(declaredSiteExempt) }

        var declaredSiteExempt: [String: [String: String]] {
            switch self {
            case .slashLiteral: return SiteExempt.slashLiteral
            case .pathPrefix: return SiteExempt.pathPrefix
            case .spawn, .sandboxPolicy, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .publicBool,
                 .idSubject, .companyWorkspace, .prompt, .trustedToken, .promptEscape, .pathSplit, .pathRemove, .unixSocket:
                return [:]
            }
        }

        static let policyAndPrincipal = ["Sources/BrahmaSafety/Policy/", "Sources/BrahmaSafety/Principal/", "Sources/BrahmaCore/Principal/"]

        /// Repo-relative directory prefixes where the rule must have no hit at all; each lies under a `scanned` root. S3 emptied
        /// `Verify/` and `Sandbox/` of spawns (the process primitives and the Seatbelt runtime moved to `BrahmaSafety`); S5 the
        /// whole engine and CLI (every child through `Spawn` with a `ToolPaths` executable; the kernel's own `posix_spawn` in
        /// `Spawn.launch` stays baseline-bounded); S4
        /// emptied the kernel and `Principal/` of fail-open shapes and every scanned file of unscoped alerts; S7, S9–S12 and S15
        /// fill the rest. Plan R (SVC-1): each scope is followed through `MovedPaths.expanded` (a directory keeps covering what
        /// moved out of it); the scopes as written are `declaredZero`.
        var zero: [String] { MovedPaths.expanded(declaredZero) }

        var declaredZero: [String] {
            switch self {
            case .spawn: return ["Sources/BrahmaCore/", "Sources/brahma/"]
            case .failOpen: return ["Sources/BrahmaSafety/", "Sources/BrahmaCore/Principal/"]
            case .alertScope, .idSubject, .prompt: return SafetyLint.scanned.map { $0 + "/" }
            case .pathRemove: return (SafetyLint.scanned + Self.pathCodeAlso).map { $0 + "/" }
            case .unixSocket: return (SafetyLint.scanned + Self.appAndHelpers).map { $0 + "/" }
            case .trustedToken: return (SafetyLint.scanned + Self.appAndHelpers).map { $0 + "/" }
            case .publicBool: return Self.policyAndPrincipal
            case .pathSplit, .slashLiteral, .pathPrefix: return Self.pathCode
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
            // S15 (spec §6.8.2): raw file APIs are zero in the agent-facing directories (`Refs/`, `Preview/`, `MCP/`), and,
            // with S10–S12 landed (Plan S combine), in `Changes/` and `Store/Store+Artifacts.swift` too.
            case .descriptor, .fileAPI, .dirWalk:
                return Self.agentFacing + ["Sources/BrahmaCore/Changes/", "Sources/BrahmaCore/Store/Store+Artifacts.swift"]
            case .turnScope, .promptEscape:
                return []
            }
        }

        /// Roots scanned for this rule alone, beyond `scanned` (S7 fix round 1, M8): the policy rule's zero scope covers every
        /// other module too, while their other hits (file APIs, spawns) stay outside the baseline.
        var alsoScanned: [String] {
            switch self {
            case .sandboxPolicy, .companyWorkspace, .trustedToken: return Self.appAndHelpers
            case .pathSplit, .slashLiteral, .pathPrefix, .pathRemove: return Self.pathCodeAlso
            case .unixSocket: return Self.appAndHelpers
            case .spawn, .descriptor, .fileAPI, .dirWalk, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .publicBool, .idSubject,
                 .prompt, .promptEscape:
                return []
            }
        }

        /// The agent-facing directories of spec §6.8.2 that are zero for the raw file APIs so far (S15 split).
        static let agentFacing = ["Sources/BrahmaCore/Refs/", "Sources/BrahmaCore/Preview/", "Sources/BrahmaCore/MCP/"]

        /// S15 split (ruling S15-R1): files in `agentFacing` whose raw file APIs stay until their task, each bounded by the
        /// baseline meanwhile.
        static let rawFileExempt: [String: String] = [
            "Sources/BrahmaCore/Refs/TextExtract.swift":
                "S12: text extraction moves into the helper (`extractText`); the archive's 0700 call dir goes with it",
            "Sources/BrahmaCore/Refs/SandboxedPDFReader.swift":
                "S12: PDF text moves into the helper (`extractText`); the 0700 call dir and the reader lookup go with it",
            "Sources/BrahmaCore/Refs/RefTaint.swift":
                "S11: the artifact copy listing (`ArtifactCopyListing`, a no-follow descriptor walk of `.brahma/artifacts`) moves into the helper with `stageCopy`",
            "Sources/BrahmaCore/Preview/AppleAdapters.swift":
                "remaining S15 work after S10–S12: the agent-built app bundle (`realpath` containment, Info.plist, executable) and the engine-written simulator log go to `Place`/`SafeFS`",
            "Sources/BrahmaCore/Preview/CLIAdapter.swift":
                "remaining S15 work after S10–S12: the engine-written preview log is sealed by path (`O_NOFOLLOW` at the end only); it goes to `EngineFiles.openFileNoFollow`",
            "Sources/BrahmaCore/Refs/Purge.swift":
                "engine-owned: the purge fence's lock and holder files under the data home's `run` (never an agent place)",
            "Sources/BrahmaCore/Refs/Vault.swift":
                "engine-owned: a fresh 0700 directory under the data home's `tmp`",
            "Sources/BrahmaCore/Refs/RefResolver.swift":
                "engine-owned: its own 0700 temp directories under the data home's `tmp` (or the process temp dir)",
            "Sources/BrahmaCore/MCP/ExtensionTools.swift":
                "engine-owned: removes the extension staging directory it made under the data home",
        ]

        /// `pathRemove`'s allowlist: each file's raw removals and why they are not a recursive removal of a folder the engine
        /// did not make. A file the baseline drops to 0 comes off this list (`exemptionsAreLive`).
        static let pathRemoveAllowed: [String: String] = [
            "Sources/brahma/BackupCommands.swift": "the snapshot file this command itself wrote a moment before",
            "Sources/brahma/DevCommands.swift": "a fresh temporary directory this command made",
            "Sources/brahma/ExtCommands.swift": "the command's own scratch and staging directories, made by this command",
            "Sources/BrahmaAppModel/Engine/ToolLocator.swift": "the app's own copy of an engine tool it is about to replace",
            "Sources/BrahmaAppModel/Preview/FrameSource.swift": "a single frame file the app wrote",
            "Sources/BrahmaAppModel/Resources/ResourceDropModel.swift": "a resource copy the app made in its own staging",
            "Sources/BrahmaCore/Backup/BackupService.swift": "its own uniquely named staging file under `<home>/tmp` made in this call, `rename`d into place (the entry itself; pruning is bounded)",
            "Sources/BrahmaCore/Backup/Compressor.swift": "`unlink` of its own two uniquely named temp files (`.compress-<uuid>.in/.out`) in its private work dir",
            "Sources/BrahmaCore/Backup/HomeSnapshot.swift": "its own uniquely named staging folders and temp files under `<home>/tmp` made in this call, `rename`d into place or `unlink`ed (a single entry, never a folder; pruning is bounded)",
            "Sources/BrahmaCore/Backup/CompanyExporter.swift": "the exporter's own staging folder and its own partial archive (`rename`d into place; a failed copy's file `unlink`ed)",
            "Sources/BrahmaCore/Backup/Restore.swift": "the restore's own staging folder (a copy of the current database read for its workspaces) and fixed-name siblings of the database in the data home's own folder — `<db>.restoring`, the database's `-wal`/`-shm`, older `<db>.pre-restore-*` copies and their logs — removed and `rename`d by path: not unique names, so whatever entry sits at one of them goes (a link itself, never what it points at); the data home is the engine's and the owner's alone",
            "Sources/BrahmaCore/Backup/TranscriptCapture.swift": "its own staging file beside the transcript, `rename`d into place or `unlink`ed on failure",
            "Sources/BrahmaCore/Backup/WALShipping.swift": "the shipper's own staging folder, and `unlink` of its own pid record under `<home>/run`",
            "Sources/BrahmaCore/Collab/Export.swift": "the export's own staging folder",
            "Sources/BrahmaCore/Engine/Doctor.swift": "a fresh temporary probe directory the doctor made",
            "Sources/BrahmaCore/Engine/Doctor+Extensions.swift": "a fresh scratch directory the doctor made",
            "Sources/BrahmaCore/Engine/ModeCanary.swift": "a fresh temporary directory the canary made",
            "Sources/BrahmaCore/Extensions/ExtensionImporter.swift": "the importer's own staging folder, its archives and harness files inside it (`moveItem` only within that folder)",
            "Sources/BrahmaCore/Extensions/ExtensionTry.swift": "the try run's own scratch directory",
            "Sources/BrahmaCore/Extensions/ExtensionValidator.swift": "the validator's own copy, made a moment before",
            "Sources/BrahmaCore/Git/GitWorkspace.swift": "a fresh temporary HOME the engine made for one git run, and `moveItem` of the engine's own merge repository aside (`previousRepositoryPath`, a link refused first)",
            "Sources/BrahmaCore/MCP/ExtensionTools.swift": "the extension staging directory this tool made under the data home",
            "Sources/BrahmaCore/Measure/Soak.swift": "`unlink` of its own uniquely named temp file (`O_EXCL`) beside the result",
            "Sources/BrahmaCore/Orchestrator+Restore.swift": "`unlink` of the restore marker file the engine reads under the data home (a single entry, never followed)",
            "Sources/BrahmaCore/Outcomes/OwnerClient.swift": "one client file the engine wrote under the data home",
            "Sources/BrahmaCore/Preview/CLIAdapter.swift": "`unlink` of the engine-written preview log it could not seal (`lstat`: never a folder; the entry itself)",
            "Sources/BrahmaCore/Refs/Purge.swift": "`unlink` of the purge fence's own holder file under the data home's `run`",
            "Sources/BrahmaCore/Refs/SandboxedPDFReader.swift": "the reader's own 0700 call directory",
            "Sources/BrahmaCore/Refs/TextExtract.swift": "the extractor's own 0700 call directory",
            "Sources/BrahmaCore/Runtime/Claude/GatewayConfigDir.swift": "`rename` of the engine's own per-agent gateway config folder into its quarantine (the entry itself, after `requireOwnDirectory`)",
            "Sources/BrahmaCore/Safety/CanaryProbeSet.swift": "a call of the injected `unlink(url, root)` hook (bounded by its root), and a fake's record of it; not the C call",
            "Sources/BrahmaCore/Safety/HookCalls.swift": "the post-tool hook's own empty files under `<home>/run/taint-calls` (`isSafeId` names): `unlink` of one",
            "Sources/BrahmaCore/Safety/SandboxCanary.swift": "the canary's own scratch directory",
            "Sources/BrahmaCore/Safety/Secrets.swift": "its own temp file for an atomic write, `rename`d into place or `unlink`ed",
            "Sources/BrahmaCore/Safety/Taint.swift": "the taint flag and pending-taint files the engine writes under `<home>/run` (`isSafeId` names): `rename` of its own temp file, `unlink` of a flag or a stale temp (`lstat`: regular files only)",
            "Sources/BrahmaCore/Show/Concierge.swift": "the concierge turn's own work directory and MCP config file",
            "Sources/BrahmaCore/Store/Store.swift": "`moveItem` of a staged import (the engine's own staging folder) to the new company's workspace, refused when anything is already there",
            "Sources/BrahmaCore/Store/Store+Secrets.swift": "`unlink` of a check log that could not be scrubbed (the entry itself, never followed; never a folder)",
            "Sources/BrahmaCore/Turns/ClaudeCommand.swift": "a temporary file the engine wrote for one claude run, and its own temp files `rename`d into place",
            "Sources/BrahmaCore/Turns/TurnProcess.swift": "the engine's own turn-record file under `<runDir>/turns`: `rename`d aside into its quarantine when damaged, `unlink`ed when empty",
            "Sources/BrahmaCore/Util/OwnerKey.swift": "the owner key's hash file and its own temp file under the data home (files, never a folder; the temp `rename`d into place)",
            "Sources/BrahmaSafety/Helper/Ops/HTTPSProbeOp.swift": "`unlink` of the headers file curl wrote in the call's own `out` folder",
            "Sources/BrahmaSafety/Helper/Ops/SelftestOp.swift": "`unlink` of the probe file the selftest itself created (`O_EXCL`, never through a link)",
            "Sources/BrahmaSafety/Path/SettingsFile.swift": "its own temp file for an atomic private write, `rename`d into place or `unlink`ed",
            "Sources/BrahmaSafety/Process/ChildGroups.swift": "`unlink` of the engine's own child-group record files (`.group`, never followed)",
        ]

        /// `unixSocket`'s allowlist (SVC-4 security review): the kernel's `LocalSocket` and the reviewed AF_INET sites, each
        /// with its reason, its count baseline-bounded; and two local closures that are merely named `accept`.
        static let unixSocketAllowed: [String: String] = [
            "Sources/BrahmaSafety/Net/LocalSocket.swift": "the one Unix-domain socket implementation (Plan R Task 14, security-reviewed)",
            "Sources/BrahmaSafety/Sandbox/EgressProxy.swift": "the egress proxy's loopback AF_INET listener and its upstream AF_INET connects",
            "Sources/BrahmaSafety/Helper/LoopbackHTTP.swift": "the helper's loopback AF_INET HTTP request (127.0.0.1 only)",
            "Sources/BrahmaSafety/Helper/Ops/SelftestOp.swift": "the helper selftest's AF_INET connect probes (the sandbox must refuse them)",
            "Sources/BrahmaCore/Net/LoopbackListener.swift": "the engine's loopback AF_INET listener (the model gateway and friends)",
            "Sources/BrahmaCore/Release/DevHost.swift": "the dev release scenario's loopback AF_INET host",
            "Sources/BrahmaCore/Safety/CanaryGateway.swift": "the canary's AF_INET connect probes of the gateway port (loopback)",
            "Sources/BrahmaCore/Preview/Supervision.swift": "the preview port allocator's AF_INET/AF_INET6 bind probe (127.0.0.1 / ::1)",
            "Sources/BrahmaCore/Show/GlobalSearch.swift": "a local closure named `accept` (a search filter), not the C call",
            "Sources/BrahmaCore/Outcomes/ReplayScrub.swift": "a local closure named `accept` (a scrub predicate), not the C call",
        ]

        /// `unixSocket`'s per-site exemptions (SVC-4 lint fix-check): file → a pattern of the exact text → why it is no socket.
        /// Matched on the file's code with comments blanked (strings kept: a lookup names its symbol in one), and a hit is
        /// exempt only when it lies inside one of the pattern's matches; each match exempts one hit (the SVC-5 security
        /// re-check (e): a comment holding the exempt text exempts nothing). Each must still exempt one
        /// (`unixSocketExemptionsAreLive`).
        static var unixSocketExempt: [String: [String: String]] { MovedPaths.rekeyed(declaredUnixSocketExempt) }

        static let declaredUnixSocketExempt: [String: [String: String]] = [
            "Sources/BrahmaCore/Preview/PreviewAdapter.swift": [
                #"\bself\.(listen) = \1\b"#: "the memberwise init of its `listen` dependency (`PortOwnership`), not the C call",
            ],
            "Sources/BrahmaCore/Preview/PreviewLoopback.swift": [
                #"\{ listen\.ownership\(port: port,"#: "its `listen` dependency (`deps.listen`, a `PortOwnership`), asked who owns the port",
            ],
            "Sources/BrahmaSafety/Process/Spawn.swift": [
                #"\bdlsym\(\s*\w+\s*,\s*"posix_spawn_file_actions_addclosefrom_np"\s*\)"#:
                    "the lookup of posix_spawn's addclosefrom_np (absent on older macOS), no socket call",
            ],
            // No SDK header declares pid_shutdown_sockets, so it can only be looked up. It opens no socket, and it is there only
            // for the canary's process probe, which shows that the sandbox refuses it.
            "Sources/brahma-helper/ProcessProbe.swift": [
                #"\bguard let found = dlsym\(UnsafeMutableRawPointer\(bitPattern: -2\), "pid_shutdown_sockets"\) else \{ return \.unknown \}"#:
                    "the canary process probe's lookup of pid_shutdown_sockets, no socket call",
            ],
        ]

        static func stem(_ path: String) -> String { String(path.split(separator: "/").last ?? "").replacingOccurrences(of: ".swift", with: "") }

        static let appAndHelpers = ["Sources/BrahmaApp", "Sources/BrahmaAppModel", "Sources/BrahmaKeychain", "Sources/BrahmaMapKit",
                                    "Sources/brahma-pdf", "Sources/brahma-helper"]

        /// Files inside a `zero` directory whose hits are not what the rule hunts, each with its reason (spec §6.8.2: "ClaudeSettings'
        /// script-text line allowlisted with a reason"). Exempt from the zero check only; the baseline still bounds their count.
        /// Plan R (SVC-1): keyed by each file's current path (`MovedPaths`); as written, `declaredZeroExempt`.
        var zeroExempt: [String: String] { MovedPaths.rekeyed(declaredZeroExempt) }

        var declaredZeroExempt: [String: String] {
            switch self {
            case .spawn:
                return ["Sources/BrahmaCore/Sandbox/SettingsFile.swift":
                            "script text, not a spawn: `ShellPrefix.tools` names the absolute tools (`/usr/bin/env -i`) the agent's shell prefix script runs; the engine spawns nothing here"]
            case .companyWorkspace:
                return ["Sources/BrahmaCore/Helper/HelperEnginePlaces.swift":
                            "the one mint (Ruling S8-R4): `Store.companyWorkspace(id:)` makes a company's workspace from its own row (`WHERE id = ?`), resolved and verified",
                        "Sources/BrahmaSafety/Policy/CompanyWorkspace.swift":
                            "the type's own `package init(companyId:place:)` declaration (Ruling S9-R5: the label signature is matched), not a call"]
            case .trustedToken:
                return ["Sources/BrahmaSafety/Prompt/Trusted.swift":
                            "the kernel's tokens: grammar-checked values, engine enum spellings, clocks and amounts",
                        "Sources/BrahmaCore/Turns/PromptTokens.swift":
                            "the engine enums whose every raw value is a case the engine declares"]
            // Each rule exempts only the files it has a hit in (an exemption names a file the baseline bounds).
            case .descriptor:
                return Self.rawFileExempt.filter { ["Purge", "RefTaint", "AppleAdapters", "CLIAdapter"].contains(Self.stem($0.key)) }
            case .fileAPI:
                return Self.rawFileExempt.filter { ["Purge", "RefResolver", "SandboxedPDFReader", "TextExtract", "Vault", "ExtensionTools"].contains(Self.stem($0.key)) }
            case .dirWalk:
                return Self.rawFileExempt.filter { Self.stem($0.key) == "Purge" }
            case .pathRemove: return Self.pathRemoveAllowed
            case .unixSocket: return Self.unixSocketAllowed
            case .sandboxPolicy, .loopbackHTTP, .failOpen, .alertScope, .turnScope, .publicBool, .idSubject, .prompt, .promptEscape:
                return [:]
            // None: every split in the kernel and the engine is on the byte (`PathBytes`), the non-filesystem ones too (a
            // ref id, a URL path, a handbook page, a glob): a byte split is never wrong for `/`, and one rule with no
            // exemption cannot be satisfied by a filesystem split that was judged "not a path". `PathBytes.swift` itself
            // splits `[UInt8]` on `slash`, which the pattern does not match.
            case .pathSplit, .slashLiteral, .pathPrefix:
                return [:]
            }
        }
    }

    /// Slash sweep fix round 1: the per-match exemptions of `slashLiteral` and `pathPrefix` (`Rule.siteExempt`), each with its
    /// reason. `pathPrefix` cannot tell a String from a collection, so a membership test whose names look like a path is
    /// matched too; every such site is listed here rather than left to a per-line or per-file pass.
    enum SiteExempt {
        static let member = "membership, not a String comparison (a Set, an Array, a Dictionary's keys, a time window): whole-value "
            + "equality, never a prefix, suffix or substring, so a fused `/` inside a value is compared with the rest of it"
        static let bytes = "a `[UInt8]` comparison (`PathBytes` and the kernel's anchored walk): already by byte"
        static let elements = "drops whole elements of an array (or of a scalar view, where `/` is its own scalar), not Characters"
        static let typed = "the chat composer's typed text, matched as the owner sees it (canonical equivalence: an NFD-typed `é` "
            + "finds an NFC handle) and cut by the Characters it matched; not a path"
        static let caseFolded = "after a Character `hasPrefix` of a literal (`ask:`, `kb:`…) on the case-folded ref: the Character "
            + "counts agree where byte counts may not (`\u{212A}`, Kelvin, folds to the one-byte `k`); a ref spelling, never a path"

        /// `SandboxPath.isInside`'s Character half, by request of the slash sweep review: the union with the byte check keeps an
        /// NFC and an NFD spelling of one APFS path overlapping.
        static let slashLiteral: [String: [String: String]] = [
            "Sources/BrahmaSafety/Path/SandboxPath.swift": [
                ".hasPrefix(b + \"/\")": "the Character half of `isInside`'s union (canonical equivalence: an NFC and an NFD "
                    + "spelling of one APFS path); the byte half (`PathBytes.isInside`) sees a fused `/`, so neither alone decides",
            ],
        ]

        static let pathPrefix: [String: [String: String]] = [
            "Sources/BrahmaSafety/Path/EngineFiles.swift": [
                "target.starts(with: base + [0x2f])": bytes,
            ],
            "Sources/BrahmaSafety/Path/PathBytes.swift": [
                "p.starts(with: base)": bytes,
                "p[base.count...].contains(slash)": bytes,
            ],
            "Sources/BrahmaSafety/Helper/Ops/WorktreeDiffOp.swift": [
                "key.starts(with: prefix)": bytes,
                "key.dropFirst(prefix.count)": bytes,
                ".contains(refresh.status)": member,
                "changed.contains(path)": member,
                "skipped.contains(entry.path)": member,
            ],
            "Sources/BrahmaSafety/Helper/Ops/WorktreeStatusOp.swift": [
                ".contains(refresh.status)": member,
            ],
            "Sources/BrahmaSafety/Path/SourceTree.swift": [
                "homes.contains(dir)": member,
            ],
            "Sources/BrahmaSafety/Path/SandboxPath.swift": [
                "inside.contains(root.id)": member,
                "root.lineage.contains(id)": member,
            ],
            "Sources/BrahmaSafety/Sandbox/EgressProxy.swift": [
                "publicSuffixes.contains(base)": member,
            ],
            "Sources/BrahmaCore/Access/Grants.swift": [
                "installedExtensions.contains(ref.key)": member,
                "SandboxPath.lineage(\"/private/tmp\").contains(id)": member,
            ],
            "Sources/BrahmaCore/Backup/BackupTargets.swift": [
                "folders.contains(url)": member,
            ],
            "Sources/BrahmaCore/Backup/HomeSnapshot.swift": [
                "excludedDirectories.contains(first)": member,
                "recordedFolded.contains(foldPath(relative))": member,
            ],
            "Sources/BrahmaCore/Backup/RestoreCarry.swift": [
                "files[i].vaultPaths.contains(p)": member,
            ],
            "Sources/BrahmaCore/Changes/ChangesSnapshot.swift": [
                "skipped.contains(s.path)": member,
                "skipped.contains(f.path)": member,
                "binaryByParse.contains(f.path)": member,
            ],
            "Sources/BrahmaCore/Changes/DiffComments.swift": [
                "scalars.dropFirst(1 + body.count)": elements,
            ],
            "Sources/BrahmaCore/Engine/Doctor.swift": [
                "refused.contains($0)": member,
            ],
            "Sources/BrahmaCore/Engine/Store+EngineRequests.swift": [
                "RefAccess.liveDiffSubject(db, companyId, item).readerSet?.contains(agentId)": member,
            ],
            "Sources/BrahmaCore/Collab/RefNumbers.swift": [
                "refHooks.failLeaseKinds.contains(kind)": member,
            ],
            "Sources/BrahmaCore/Collab/Share.swift": [
                "refs.contains($0)": member,
            ],
            "Sources/BrahmaCore/Gateway/Adapters/OpenAICompatibleStream.swift": [
                "bytes.starts(with: prefix)": bytes,
                "bytes.dropFirst(prefix.count)": bytes,
            ],
            "Sources/BrahmaCore/Extensions/ExtensionTry.swift": [
                "existing.contains(base)": member,
            ],
            "Sources/BrahmaCore/Extensions/ExtensionValidator.swift": [
                "otherDirs.contains(name)": member,
                "agentRefusedKeys.contains(key)": member,
            ],
            "Sources/BrahmaCore/Git/GitWorkspace.swift": [
                "wanted.contains(path)": member,
                "index.links.contains(prefix)": member,
                "index.ancestors.contains(foldedPath(way.joined(separator: \"/\")))": member,
            ],
            "Sources/BrahmaCore/Handbook/HandbookExporter.swift": [
                "dirKeys.contains(key)": member,
            ],
            "Sources/BrahmaCore/Hosting/Hosting.swift": [
                "rawRefs.contains(String(arg.dropFirst()))": member,
            ],
            "Sources/BrahmaCore/Memory/MemoryModel.swift": [
                "raw.dropFirst(prefix.count)": caseFolded,
                ".contains(prefix)": member,
            ],
            "Sources/BrahmaCore/Org/IndustryPack.swift": [
                "reservedKeyPrefixes.contains(prefix.uppercased())": member,
            ],
            "Sources/BrahmaCore/Owner/NoticeDelivery.swift": [
                "prefs.quietHours?.contains(now, tz: tz)": member,
            ],
            "Sources/BrahmaCore/PR/IssueImportStep.swift": [
                "linked.contains($0.key)": member,
            ],
            "Sources/BrahmaCore/PR/Linear/LinearImport.swift": [
                "linked.contains($0.key)": member,
            ],
            "Sources/BrahmaCore/Refs/RefGrammar.swift": [
                "context.keyPrefixes.contains(String(prefix))": member,
            ],
            "Sources/BrahmaCore/Refs/RefTaint.swift": [
                "branch.contains($0.sha)": member,
            ],
            "Sources/BrahmaCore/Refs/SecretGate.swift": [
                "transientRefusals.contains(message)": member,
            ],
            "Sources/BrahmaCore/Resources/ResourceIntake.swift": [
                "ResourcePolicy.refusedExt.contains(ArtifactKind.ext(of: name))": member,
                "ResourcePolicy.refusedExt.contains(ArtifactKind.ext(of: n))": member,
                "ResourcePolicy.refusedExt.contains(ext)": member,
            ],
            "Sources/BrahmaCore/Runtime/Claude/ClaudeGatewayCompile.swift": [
                "refusedTools.contains($0)": member,
            ],
            "Sources/BrahmaCore/Runtime/Claude/GatewayConfigDir.swift": [
                "cliDirectories.contains(name)": member,
                "cliEmptyDirectories.contains(name)": member,
            ],
            "Sources/BrahmaCore/Safety/SandboxCanary.swift": [
                "turn.removals.dropFirst(p.removals.count)": elements,
                "denied.contains(SandboxPath.key($0.1.path))": member,
                "denied.contains(SandboxPath.key($0.1.resolvedForSandbox.path))": member,
                "b.engineHomes.contains(home)": member,
            ],
            "Sources/BrahmaCore/Safety/Taint.swift": [
                "wrappers.contains(base(cmd.text))": member,
                "shells.contains(base(cmd.text))": member,
            ],
            "Sources/BrahmaCore/Sandbox/SandboxScope.swift": [
                "gone.contains(SandboxPath.key($0.path))": member,
            ],
            "Sources/BrahmaCore/Sandbox/SandboxedCheckRunner.swift": [
                "b.engineHomes.contains(home)": member,
            ],
            "Sources/BrahmaCore/Show/GlobalSearch.swift": [
                "evented.contains(c.ref.canonical)": member,
                "titled.contains(c.ref.canonical)": member,
            ],
            "Sources/BrahmaCore/Show/ShowRequests.swift": [
                "typed.contains(ref.canonical)": member,
            ],
            "Sources/BrahmaCore/Show/ShowResolver.swift": [
                ".contains(String(prefix))": member,
                "seen.contains(ref.canonical)": member,
                "opened.contains(hit.ref.canonical)": member,
                "seen.contains(hit.ref.canonical)": member,
                "seen.contains($0.ref.canonical)": member,
            ],
            "Sources/BrahmaCore/Store/Migrations.swift": [
                "refKinds.contains(kind)": member,
            ],
            "Sources/BrahmaCore/Store/Store+Asks.swift": [
                "parts.dropFirst(under.count)": elements,
            ],
            "Sources/BrahmaCore/Store/Store+Attrition.swift": [
                "above.contains(root.id)": member,
            ],
            "Sources/BrahmaCore/Store/Store+Resources.swift": [
                "rows.dropFirst(shown.count)": elements,
            ],
            "Sources/BrahmaCore/Store/Store+Sandbox.swift": [
                "RefAccess.liveDiffSubject(db, companyId, item).readerSet?.contains(agentId)": member,
            ],
            "Sources/BrahmaCore/Store/Store+Taint.swift": [
                "knownGitDirs.contains(child)": member,
            ],
            "Sources/BrahmaCore/Store/Store+WorkItems.swift": [
                "IndustryPack.reservedKeyPrefixes.contains(derived)": member,
            ],
            "Sources/BrahmaCore/Store/Store+WorkspacePaths.swift": [
                "home.contains(root)": member,
            ],
            "Sources/BrahmaCore/Verify/CheckScripts.swift": [
                "words.dropFirst(program.count)": elements,
                "directoryOptions.contains(previous)": member,
                "directoryOptions.contains(key)": member,
            ],
            "Sources/BrahmaCore/Work/Liveness.swift": [
                "onPath.contains(n)": member,
            ],
            "Sources/BrahmaAppModel/Chat/AttachmentModel.swift": [
                "lines.dropFirst(min(start, lines.count))": elements,
            ],
            "Sources/BrahmaAppModel/Chat/MentionCompleter.swift": [
                "$0.lowercased().hasPrefix(prefix)": typed,
                "text.dropLast(prefix.count + 1)": typed,
                "text.dropLast(p.count + 1)": typed,
                "text.dropLast(p.count)": typed,
            ],
            "Sources/BrahmaAppModel/Preview/OpenInHandoff.swift": [
                "refusedExtensions.contains(ext)": member,
            ],
            // The file name is spelled in two parts: `NoKeychainTests` bans its type name anywhere in the tests.
            "Sources/BrahmaKeychain/Keychain" + "Vault.swift": [
                "neverTrusted.contains(path)": member,
            ],
        ]
    }

    struct Hit: CustomStringConvertible {
        let path: String
        let line: Int
        let text: String
        var description: String { "\(path):\(line): \(text)" }
    }

    /// The roots every rule scans. Plan R Task 1 (SVC-1): computed from the manifest, so a target split out of BrahmaCore, or a
    /// new core target (the engine client, the service), is scanned the moment it exists: every non-test target except the
    /// app-side modules and the PDF helper (`notCore`, the Global Constraints' "core" list) and the two in `notScannedWhole`.
    /// `SafetyLintRootsTests` pins the rule. (Before Plan R: `Sources/BrahmaCore`, `Sources/brahma`, `Sources/BrahmaSafety`.)
    static let scanned: [String] = {
        do { return coreRoots(try PackageManifest.targets()) } catch { fatalError("SafetyLint: Package.swift unreadable: \(error)") }
    }()

    /// Plan R's new engine targets (SVC-4, SVC-5): in the path rules' scope (`Rule.pathCode`) from the commit that creates them.
    static let serviceRoots: Set<String> = ["Sources/BrahmaEngineClient", "Sources/BrahmaService"]

    /// Non-test targets that are not core (Plan R Global Constraints): scanned per rule only (`Rule.alsoScanned`).
    static let notCore: Set<String> = ["BrahmaApp", "BrahmaAppModel", "BrahmaMapKit", "BrahmaKeychain", "brahma-pdf"]

    /// Core targets that are not whole roots of the scan, each with its reason.
    static let notScannedWhole: [String: String] = [
        "brahma-helper": "scanned per rule with the app-side modules (`appAndHelpers`, Ruling S9-R5); its whole-scan counts were never in the baseline",
        "CSandboxCheck": "C sources only: the lint reads Swift",
    ]

    /// `Sources/<Target>` of every core target in `targets`, in manifest order: regular and executable targets whose sources
    /// are under `Sources/` (not a test-support library under `Tests/`), less `notCore` and `notScannedWhole`.
    static func coreRoots(_ targets: [PackageManifest.Target]) -> [String] {
        targets.filter { $0.kind != .test && $0.sourceDirectory.hasPrefix("Sources/") && !notCore.contains($0.name) && notScannedWhole[$0.name] == nil }
            .map(\.sourceDirectory)
    }

    static let baselinePath = "Tests/BrahmaCoreTests/Fixtures/safety-lint-baseline.json"

    /// Every hit of every rule, by rule, over `scanned` under `root` (the package root). Comments are blanked first.
    static func hits(root: URL) throws -> [Rule: [Hit]] {
        try rawHits(root: root).mapValues { hits in
            hits.filter { raw in raw.snippet.flatMap { raw.rule.siteExempt[raw.path]?[$0] } == nil }.map(\.hit)
        }
    }

    typealias RawHit = (rule: Rule, path: String, hit: Hit, snippet: String?)

    /// Every hit of every rule before the per-match `siteExempt` exemptions, with the matched call (`siteSnippet`) where the
    /// rule reads one. Scanned once per process and root (the sources do not change while the tests run; every test of the
    /// suite reads the same result), over the shared `SourceCorpus`.
    static func rawHits(root: URL) throws -> [Rule: [RawHit]] {
        try rawHitsMemo.value(root.standardizedFileURL.path) { try scanRawHits(root: root) }
    }

    private static let rawHitsMemo = LintMemo<String, [Rule: [RawHit]]>()

    /// `rawHits`, scanned now: each file's comment-blanked code is made once and shared by every rule.
    static func scanRawHits(root: URL) throws -> [Rule: [RawHit]] {
        var out: [Rule: [RawHit]] = [:]
        for rule in Rule.allCases { out[rule] = [] }
        func scan(_ rule: Rule, _ file: SourceCorpus.File) {
            let path = file.path
            if let only = rule.only, !only.contains(where: { path.hasPrefix($0) }) { return }
            let found: [(line: Int, text: String, snippet: String?)]
            switch rule {
            case .alertScope: found = alertScopeHits(in: file.code).map { ($0.line, $0.text, nil) }
            case .companyWorkspace: found = companyWorkspaceHits(in: file.code).map { ($0.line, $0.text, nil) }
            case .slashLiteral: found = slashLiteralHits(in: file.slashCode).map { ($0.line, $0.text, Optional($0.snippet)) }
            case .pathPrefix: found = pathPrefixHits(in: file.slashCode).map { ($0.line, $0.text, Optional($0.snippet)) }
            case .promptEscape: found = promptEscapeHits(in: file.code).map { ($0.line, $0.text, nil) }
            case .unixSocket: found = unixSocketHits(in: file.text, path: path).map { ($0.line, $0.text, nil) }
            default: found = regexHits(in: file.code, pattern: rule.pattern).map { ($0.line, $0.text, nil) }
            }
            out[rule, default: []] += found.map { (rule, path, Hit(path: path, line: $0.line, text: $0.text), $0.snippet) }
        }
        for dir in scanned {
            for file in try SourceCorpus.files(under: dir, root: root) {
                for rule in Rule.allCases { scan(rule, file) }
            }
        }
        // The roots a rule scans alone (`alsoScanned`), for that rule's pattern only.
        for rule in Rule.allCases {
            for dir in rule.alsoScanned {
                for file in try SourceCorpus.files(under: dir, root: root) { scan(rule, file) }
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

    /// The checked-in baseline, or nil when there is none yet, keyed by each file's current path.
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
            // Plan R (SVC-1): a file a move renamed keeps its count under its current path (`MovedPaths`), whichever path the
            // JSON spells.
            out[rule] = MovedPaths.rekeyed(files)
        }
        return out
    }

    enum LintError: Error { case unknownRule(String) }

    /// The Swift sources under `dir` (repo-relative path, text), sorted by path, read once per process (`SourceCorpus`).
    /// Same shape as `EngineGitGuardTests.sources`.
    static func sources(under dir: String, root: URL) throws -> [(path: String, text: String)] {
        try SourceCorpus.files(under: dir, root: root).map { ($0.path, $0.text) }
    }

    // MARK: Matching

    /// The hits of `rule` in `code` (comments already blanked). Each matcher below takes the code as a `String` (tests, one
    /// snippet) or as a prepared `ScanText` (the scan: one per file, shared by every rule).
    static func ruleHits(_ rule: Rule, in code: String) -> [(line: Int, text: String)] {
        switch rule {
        case .alertScope: return alertScopeHits(in: code)
        case .companyWorkspace: return companyWorkspaceHits(in: code)
        case .promptEscape: return promptEscapeHits(in: ScanText(code))
        default: return regexHits(in: code, pattern: rule.pattern)
        }
    }

    /// `promptEscape`'s hits: exactly `regexHits(in: code, pattern: Rule.promptEscape.pattern)`. An alternation with an
    /// alternative that matches nowhere in the text finds what the alternation without it finds, so a file where
    /// `,\s*\.clean\s*\)` (the comma `commaClean` follows, and its match) occurs nowhere is scanned without `commaClean`; the
    /// few files with such a site are scanned with the whole pattern.
    static func promptEscapeHits(in code: ScanText) -> [(line: Int, text: String)] {
        if code.matches(Rule.commaCleanSite).isEmpty {
            return regexHits(in: code, pattern: Rule.promptEscapeAlternatives.filter { $0 != Rule.commaClean }.joined(separator: "|"))
        }
        return regexHits(in: code, pattern: Rule.promptEscape.pattern)
    }

    /// S9b fix round 1: the `companyWorkspace` pattern's hits, and each argument list opened by `(companyId:` that carries a
    /// `, place:` label (its matching `)` found by `argumentList`, so a first value nested any depth, or a `(` in a string,
    /// cannot hide it), unless that `(` is a pattern hit's own (`CompanyWorkspace(companyId:…` counts once).
    static func companyWorkspaceHits(in code: String) -> [(line: Int, text: String)] { companyWorkspaceHits(in: ScanText(code)) }

    static func companyWorkspaceHits(in code: ScanText) -> [(line: Int, text: String)] {
        let typed = code.matches(Rule.companyWorkspace.pattern).map(\.range)
        var out = typed.map { (offset: $0.location, line: code.line(of: $0.location), text: code.lineText(at: $0.location)) }
        for m in code.matches(#"\(\s*companyId\s*:"#) {
            let open = m.range.location
            if typed.contains(where: { NSLocationInRange(open, $0) }) { continue }
            guard LintRegex.found(#",\s*place\s*:"#, in: argumentList(from: open, chars: code.units)) else { continue }
            out.append((offset: open, line: code.line(of: open), text: code.lineText(at: open)))
        }
        return out.sorted { $0.offset < $1.offset }.map { ($0.line, $0.text) }
    }

    /// `unixSocket`'s hits in a file's `text` (read on `unixSocketCode`), less the file's `unixSocketExempt` sites (nil
    /// `path`: none). Positions are compared in unicode scalars, which blanking keeps.
    static func unixSocketHits(in text: String, path: String?) -> [(line: Int, text: String)] {
        let hits = scalarHits(in: unixSocketCode(text), pattern: Rule.unixSocket.pattern)
        guard let path, let exempt = Rule.unixSocketExempt[path] else { return hits.map { ($0.line, $0.text) } }
        let commentless = unixSocketCode(text, blankStrings: false)
        var sites = exempt.keys.sorted().flatMap { scalarHits(in: commentless, pattern: $0).map(\.range) }
        return hits.filter { hit in
            guard let i = sites.firstIndex(where: { $0.contains(hit.range.lowerBound) }) else { return true }
            sites.remove(at: i)
            return false
        }.map { ($0.line, $0.text) }
    }

    /// `pattern`'s matches in `code`, each with its range in unicode scalars, its line and its line's text.
    static func scalarHits(in code: String, pattern: String) -> [(range: Range<Int>, line: Int, text: String)] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let r = Range(m.range, in: code) else { return nil }
            let start = code.unicodeScalars.distance(from: code.unicodeScalars.startIndex, to: r.lowerBound)
            let end = start + code.unicodeScalars.distance(from: r.lowerBound, to: r.upperBound)
            return (start..<end, line(of: m.range.location, in: ns), lineText(at: m.range.location, in: ns))
        }
    }

    /// `text` with every comment and the inside of every string literal blanked (newlines kept), but each interpolation's
    /// code kept (`"\(connect(fd, a, l))"` is a call): the prose of a message never reads as a socket call.
    /// `blankStrings: false`: comments only (what the exemptions are matched on).
    static func unixSocketCode(_ text: String, blankStrings: Bool = true) -> String {
        let c = Array(text.unicodeScalars)
        var out = c
        func blank(_ j: Int) { if out[j] != "\n" { out[j] = " " } }
        var i = 0
        while i < c.count {
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count, c[i] != "\n" { blank(i); i += 1 }
                continue
            }
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                var depth = 0
                while i < c.count {
                    if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" { depth += 1; blank(i); blank(i + 1); i += 2; continue }
                    if c[i] == "*", i + 1 < c.count, c[i + 1] == "/" {
                        depth -= 1; blank(i); blank(i + 1); i += 2
                        if depth == 0 { break }
                        continue
                    }
                    blank(i); i += 1
                }
                continue
            }
            guard blankStrings, c[i] == "#" || c[i] == "\"" else { i += 1; continue }
            var hashes = 0, j = i
            while j < c.count, c[j] == "#" { hashes += 1; j += 1 }
            guard j < c.count, c[j] == "\"" else { i = j; continue }
            let quotes = j + 2 < c.count && c[j + 1] == "\"" && c[j + 2] == "\"" ? 3 : 1
            var k = j + quotes
            func closes(_ at: Int) -> Bool {
                guard at + quotes + hashes <= c.count else { return false }
                return (0..<quotes).allSatisfy { c[at + $0] == "\"" } && (0..<hashes).allSatisfy { c[at + quotes + $0] == "#" }
            }
            while k < c.count {
                if closes(k) { k += quotes + hashes; break }
                if c[k] == "\\", k + hashes + 1 < c.count, (0..<hashes).allSatisfy({ c[k + 1 + $0] == "#" }) {
                    let after = k + 1 + hashes
                    if c[after] == "(" {
                        // An interpolation: its code stays, up to the matching `)`.
                        var depth = 0, m = after
                        while m < c.count {
                            if c[m] == "(" { depth += 1 } else if c[m] == ")" { depth -= 1; if depth == 0 { break } }
                            m += 1
                        }
                        k = m + 1
                        continue
                    }
                    blank(k); for h in 0..<hashes { blank(k + 1 + h) }
                    if after < c.count { blank(after) }
                    k = after + 1
                    continue
                }
                blank(k); k += 1
            }
            i = k
        }
        var s = String.UnicodeScalarView()
        s.append(contentsOf: out)
        return String(s)
    }

    static func regexHits(in code: String, pattern: String) -> [(line: Int, text: String)] { regexHits(in: ScanText(code), pattern: pattern) }

    static func regexHits(in code: ScanText, pattern: String) -> [(line: Int, text: String)] {
        code.matches(pattern).map { m in (code.line(of: m.range.location), code.lineText(at: m.range.location)) }
    }

    /// `slashLiteral` hits less the exempt ones (a URL-scheme literal; a call whose own argument list asks for a regular
    /// expression), each with its call (`siteSnippet`) for `siteExempt`.
    static func slashLiteralHits(in code: String) -> [(line: Int, text: String, snippet: String)] { slashLiteralHits(in: ScanText(code)) }

    static func slashLiteralHits(in code: ScanText) -> [(line: Int, text: String, snippet: String)] {
        let ns = code.ns
        return code.matches(Rule.slashLiteral.pattern).compactMap { m in
            let literal = (0..<m.numberOfRanges).dropFirst().compactMap { i -> String? in
                m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
            }.first ?? ""
            if Rule.slashLiteralExempt[literal] != nil { return nil }
            // The call's own argument list: from the match's first `(` to its matching `)` (none for an `==` comparison).
            let open = ns.range(of: "(", options: [], range: m.range)
            var end = m.range.location + m.range.length
            if open.location != NSNotFound, let close = closingParen(after: open.location, in: ns) {
                if ns.substring(with: NSRange(location: open.location, length: close - open.location)).contains(Rule.slashLiteralRegexExempt) {
                    return nil
                }
                end = close + 1
            }
            let snippet = siteSnippet(ns.substring(with: NSRange(location: m.range.location, length: end - m.range.location)))
            return (code.line(of: m.range.location), code.lineText(at: m.range.location), snippet)
        }
    }

    /// `pathPrefix` hits (`Rule.pathPrefix`), each with its call (`siteSnippet`): a Character `hasPrefix`, `hasSuffix`,
    /// `contains` or `starts(with:)` with a non-literal argument, where the receiver or the argument is named like a path
    /// (`pathPrefixName`), and a `dropFirst`/`dropLast` by a Character `.count`.
    static func pathPrefixHits(in code: String) -> [(line: Int, text: String, snippet: String)] { pathPrefixHits(in: ScanText(code)) }

    static func pathPrefixHits(in code: ScanText) -> [(line: Int, text: String, snippet: String)] {
        let named = LintRegex.get(Rule.pathPrefixName, .caseInsensitive)
        func isNamed(_ s: String) -> Bool { named.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
        let ns = code.ns
        let literal = LintRegex.get(#"^(?:"(?:[^"\\\n]|\\.)*"|-?[0-9][0-9a-fA-FxXob_.]*|nil|true|false)$"#)
        return pathPrefixMatches(in: code).compactMap { m in
            let receiver = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
            let method = ns.substring(with: m.range(at: 2))
            // The call's `(`: inside the match for `starts(with:`, right after it otherwise (`contains {` is a closure: no hit).
            let paren: Int
            if method.hasPrefix("starts") {
                paren = ns.range(of: "(", options: [], range: m.range(at: 2)).location
            } else {
                paren = m.range.location + m.range.length
                guard paren < ns.length, ns.character(at: paren) == 0x28 else { return nil }
            }
            let open = method.hasPrefix("starts") ? m.range.location + m.range.length : paren + 1
            guard let close = closingParen(after: paren, in: ns) else { return nil }
            let argument = ns.substring(with: NSRange(location: open, length: close - open)).trimmingCharacters(in: .whitespacesAndNewlines)
            if argument.isEmpty || argument.hasPrefix("where:") || argument.hasPrefix("{") { return nil }
            // A byte or scalar view (`p.utf8.starts(with:)`), or the byte helpers themselves.
            let last = receiver.split(separator: ".").last.map { String($0.prefix { $0 != "(" && $0 != "[" && $0 != "?" }) } ?? ""
            if ["utf8", "utf16", "unicodeScalars"].contains(last) || receiver.split(separator: ".").first == "PathBytes" { return nil }
            if method.hasPrefix("drop") {
                // A Character count: `.count` not of a `utf8`, `utf16` or `unicodeScalars` view.
                guard LintRegex.found(#"(?<!utf8|utf16|unicodeScalars)\.count\b"#, in: argument) else { return nil }
            } else {
                let whole = NSRange(location: 0, length: (argument as NSString).length)
                // A literal, a byte argument, or a count (an Int: `(1...10).contains(refs.count)` is a range test).
                if literal.firstMatch(in: argument, range: whole) != nil || argument.contains(".utf8")
                    || LintRegex.found(#"\.count$"#, in: argument) { return nil }
                guard isNamed(receiver) || isNamed(argument) else { return nil }
            }
            let snippet = siteSnippet(ns.substring(with: NSRange(location: m.range.location, length: close + 1 - m.range.location)))
            return (code.line(of: m.range.location), code.lineText(at: m.range.location), snippet)
        }
    }

    /// The matches of `Rule.pathPrefix.pattern` in `code`: exactly what `code.matches(Rule.pathPrefix.pattern)` finds, but
    /// the pattern runs only over the lines that name one of its methods. The pattern starts with an optional receiver chain
    /// that may begin at any identifier character, so run over a whole file ICU tried it at nearly every offset. A match
    /// holds no line feed before its `.method` (the receiver's classes exclude `\n`), so it starts on a line that names the
    /// method, and past that line it holds at most the white space, `with` and `:` of a `starts(` call; the search of each
    /// such line ends past that tail and resumes where the last match ended, as a whole-file search does.
    static func pathPrefixMatches(in code: ScanText) -> [NSTextCheckingResult] {
        let pattern = LintRegex.get(Rule.pathPrefix.pattern)
        let tail = LintRegex.get(#"\s*(?:with\s*:|:)?"#)
        var out: [NSTextCheckingResult] = []
        var cursor = 0, lastLine = -1
        for key in code.matches(#"\.(?:hasPrefix|hasSuffix|contains|starts\(|dropFirst|dropLast)"#) {
            let line = code.lineBounds(of: key.range.location)
            if line.lowerBound <= lastLine { continue }
            lastLine = line.lowerBound
            let after = tail.firstMatch(in: code.string, options: .anchored,
                                        range: NSRange(location: line.upperBound, length: code.length - line.upperBound))
            let stop = line.upperBound + (after?.range.length ?? 0)
            let from = max(cursor, line.lowerBound)
            guard from < stop else { continue }
            for m in pattern.matches(in: code.string, range: NSRange(location: from, length: stop - from)) {
                out.append(m)
                cursor = max(cursor, m.range.location + m.range.length)
            }
        }
        return out
    }

    /// The offset of the `)` that closes the `(` at `open` (string literals skipped, `\(` interpolations counted), or nil.
    static func closingParen(after open: Int, in ns: NSString) -> Int? {
        var depth = 0, i = open, inString = false
        while i < ns.length {
            let c = ns.character(at: i)
            if inString {
                if c == 0x5C { i += 2; continue }                   // an escape (`\"`, `\(` opens no paren we count)
                if c == 0x22 { inString = false }
            } else if c == 0x22 {
                inString = true
            } else if c == 0x28 {
                depth += 1
            } else if c == 0x29 {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    /// A matched call as `siteExempt` names it: whitespace runs (newlines included) collapsed to one space.
    static func siteSnippet(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `text` with `//` comments blanked outside string literals (`EngineGitGuardTests.code` blanks from the first `//`,
    /// a URL's included). Block comments are not blanked. A plain ASCII line is cut by bytes (`SourceCorpus.blankLines`), any
    /// other by Characters (`slashLiteralLine`); the two walks are the same.
    static func slashLiteralCode(_ text: String) -> String {
        SourceCorpus.blankLines(text, cut: { chars, first in
            // No quote before the first `//`: the walk is outside a string literal when it gets there.
            if memchr(chars.baseAddress!, 0x22, first) == nil { return first }
            var inString = false, i = 0
            while i < chars.count {
                if chars[i] == 0x5C && inString { i += 2; continue }                       // a backslash
                if chars[i] == 0x22 { inString.toggle() }                                   // a quote
                if !inString, chars[i] == 0x2F, i + 1 < chars.count, chars[i + 1] == 0x2F { return i }
                i += 1
            }
            return nil
        }, slow: slashLiteralLine)
    }

    /// One line of `slashLiteralCode`, by Characters.
    static func slashLiteralLine(_ line: Substring) -> String {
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
    }

    /// `EngineAlerts.raise(` calls whose argument list, up to the matching `)`, carries no `scope:` label (in code: a `scope:`
    /// inside a string literal does not count).
    static func alertScopeHits(in code: String) -> [(line: Int, text: String)] { alertScopeHits(in: ScanText(code)) }

    static func alertScopeHits(in code: ScanText) -> [(line: Int, text: String)] {
        code.matches(Rule.alertScope.pattern).compactMap { m in
            let open = m.range.location + m.range.length - 1
            let arguments = argumentList(from: open, chars: code.units)
            if LintRegex.found(#"(^|[\s(,])scope\s*:"#, in: arguments) { return nil }
            return (code.line(of: m.range.location), code.lineText(at: m.range.location))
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

    /// The 1-based line of a UTF-16 offset. The scan uses `ScanText.line(of:)` (a table of line breaks, made once per file);
    /// this one copies the prefix out in one call rather than asking for it one unit at a time.
    static func line(of offset: Int, in ns: NSString) -> Int {
        guard offset > 0 else { return 1 }
        var units = [UInt16](repeating: 0, count: offset)
        units.withUnsafeMutableBufferPointer { ns.getCharacters($0.baseAddress!, range: NSRange(location: 0, length: offset)) }
        return units.withUnsafeBufferPointer { buffer in
            var n = 1, i = 0
            while i < buffer.count {
                if buffer[i] == 10 { n += 1 }
                i += 1
            }
            return n
        }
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
    /// SVC-4 security review: `LocalSocket`'s `afterBind:` hook (run between the bind and the re-check) is the tests' alone:
    /// no source passes it, and it is declared only in `LocalSocket.swift`, internal (no `package` or `public`).
    @Test func afterBindHookIsTestOnly() throws {
        let root = EngineGitGuardTests.packageRoot
        var users: [String] = []
        for dir in SafetyLint.scanned + SafetyLint.Rule.appAndHelpers {
            for (path, text) in try SafetyLint.sources(under: dir, root: root) where text.contains("afterBind:") {
                users.append(path)
            }
        }
        #expect(users == ["Sources/BrahmaSafety/Net/LocalSocket.swift"])
        let source = try String(contentsOf: root.appending(path: "Sources/BrahmaSafety/Net/LocalSocket.swift"), encoding: .utf8)
        let declaration = try #require(source.split(separator: "\n").first { $0.contains("func listen(") && $0.contains("afterBind:") })
        #expect(!declaration.contains("package ") && !declaration.contains("public "), "\(declaration)")
        #expect(source.components(separatedBy: "afterBind:").count == 3, "declared once and forwarded once (`afterBind: nil`)")
    }

    /// SVC-4 lint review: the `unixSocket` pattern catches every evasion the reviewer compiled, and none of its near misses.
    @Test func unixSocketCatchesEvasions() throws {
        func hits(_ code: String, in path: String? = nil) -> Int { SafetyLint.unixSocketHits(in: code, path: path).count }
        #expect(hits("let fd = socket(AF_UNIX, SOCK_STREAM, 0)") == 2)
        #expect(hits("_ = connect (fd, address, length)") == 1, "white space before the paren")
        #expect(hits("_ = `connect`(fd, address, length)") == 1, "backticks")
        #expect(hits("_ = `bind` (fd, address, length)") == 1, "backticks and white space")
        #expect(hits("let f = Darwin.connect\nf(fd, a, l)") == 1, "a module-qualified function reference")
        #expect(hits("let g = Glibc . listen") == 1, "spaced qualification")
        #expect(hits("let h = Musl.socketpair") == 1)
        #expect(hits("let c: @convention(c) (Int32, UnsafePointer<sockaddr>?, socklen_t) -> Int32 = connect\nc(fd, a, l)") == 1,
                "a typed @convention(c) reference")
        #expect(hits("run(accept)\nrun(x, listen, y)") == 2, "a bare reference passed on")
        #expect(hits("var storage = sockaddr_storage(); storage.ss_family = sa_family_t(PF_LOCAL)") == 1, "sockaddr_storage + PF_LOCAL")
        #expect(hits("let c = NWConnection(to: .unix(path: p), using: .tcp)") == 2, "Network.framework's .unix(path:)")
        #expect(hits("let l = try NWListener(using: params); let e = NWEndpoint.unix(path: p)") == 3)
        #expect(hits("let s = CFSocketCreate(nil, PF_INET, 0, 0, 0, nil, nil)") == 1)
        #expect(hits("let p = socketpair(AF_LOCAL, SOCK_STREAM, 0, &fds)") == 2)
        #expect(hits("var t = audit_token_t(); _ = getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &t, &n)") == 1)
        // The fix-check's evasions.
        #expect(hits("self.f = connect") == 1, "a member assigned the function")
        #expect(hits("let f = dlsym(handle, \"connect\")") == 1)
        #expect(hits("let f = dlsym(handle, c ? \"connect\" : \"posix_spawn_file_actions_addclosefrom_np\")",
                     in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1, "the ?: literal trick is not the exempt lookup")
        #expect(hits("let f = dlsym (handle, name)") == 1, "dlsym with white space")
        #expect(hits("let f = `dlsym`(handle, name)") == 1, "backticked dlsym")
        #expect(hits("let dl = dlsym\nlet f = dl(handle, name)") == 1, "dlsym as a value")
        #expect(hits("let f = Darwin.dlsym") == 1)
        #expect(hits("let f = NSAddressOfSymbol(s); let g = CFBundleGetFunctionPointerForName(b, n)") == 2)
        #expect(hits("let f = connect as @convention(c) (Int32, UnsafePointer<sockaddr>?, socklen_t) -> Int32") == 1, "connect as CF")
        #expect(hits("func f() -> F { return connect }") == 1, "return connect")
        #expect(hits("let f = { connect }()") == 1, "{ connect }()")
        #expect(hits("let fs = [connect]") == 1, "[connect]")
        #expect(hits("let f =         connect") == 1, "= and nine spaces")
        #expect(hits("let f = cond ? connect : bind") == 2, "a ternary")
        #expect(hits("_ = \"\\(connect(fd, a, l))\"") == 1, "a call inside an interpolation")
        #expect(hits("_ = #\"\\#(listen(fd, 1))\"#") == 1, "inside a raw string's interpolation")
        // Near misses: members, declarations, cases, labels, names that only contain a socket word, prose.
        #expect(hits("try client.connect(); self.connect(); conn.accept(x)") == 0)
        #expect(hits("func connect(_ paths: BrahmaPaths) throws -> W\ncase socket(String)") == 0)
        #expect(hits("let socket = paths.serviceSocket; var listen = false") == 0, "a declaration")
        #expect(hits("f(listen: true, connect: x); init(socket: Int32)") == 0, "labels")
        #expect(hits("let listener = try LocalSocket.listen(runDir: d, name: n); f(socketName: x); let acceptDone = s") == 0)
        #expect(hits("let unixTime = 0; .unixEpoch; NWFoo()") == 0)
        #expect(hits("throw Fail(\"could not connect (errno \\(errno)) to the socket\")") == 0, "prose in a message")
        #expect(hits("/* listen(fd) */ // connect(fd)\nlet s = \"\"\"\nlisten (to me)\n\"\"\"") == 0, "comments and a multiline string")
        // The per-file exemptions: each file's exact text only.
        let memberwise = "self.helper = helper; self.listen = listen; self.processes = processes"
        #expect(hits(memberwise) == 1)
        #expect(hits(memberwise, in: "Sources/BrahmaCore/Preview/PreviewAdapter.swift") == 0)
        #expect(hits("self.f = listen", in: "Sources/BrahmaCore/Preview/PreviewAdapter.swift") == 1, "only `self.listen = listen`")
        let closefrom = "let symbol = dlsym(handle, \"posix_spawn_file_actions_addclosefrom_np\")"
        #expect(hits(closefrom) == 1)
        #expect(hits(closefrom, in: "Sources/BrahmaSafety/Process/Spawn.swift") == 0)
        #expect(hits(closefrom + "; let g = dlsym(handle, name)", in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1,
                "one exempt lookup exempts one hit")
        #expect(hits(closefrom, in: "Sources/BrahmaSafety/Process/Other.swift") == 1, "another file is not exempt")
        // The helper's one lookup, in its one file: a second one, or the same one by a variable name, is a hit.
        let helper = "Sources/brahma-helper/ProcessProbe.swift"
        let sockets = "guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), \"pid_shutdown_sockets\") else { return .unknown }"
        #expect(hits(sockets) == 1)
        #expect(hits(sockets, in: helper) == 0)
        #expect(hits(sockets, in: "Sources/brahma-helper/main.swift") == 1, "another file of the helper is not exempt")
        #expect(hits(sockets + "\nlet g = dlsym(h, \"connect\")", in: helper) == 1, "a second lookup")
        let exempt = try #require(SafetyLint.Rule.unixSocketExempt[helper]?.keys.first)
        #expect(SafetyLint.Rule.unixSocketExempt[helper]?.count == 1)
        #expect(SafetyLint.regexHits(in: sockets + "\n" + sockets, pattern: exempt).count == 2,
                "an exact copy fails `unixSocketExemptionsAreLive`, which wants the exempt text once in the file")
        #expect(hits(sockets.replacingOccurrences(of: "\"pid_shutdown_sockets\"", with: "symbol"), in: helper) == 1, "the lookup by a variable name")
        #expect(hits(sockets.replacingOccurrences(of: "pid_shutdown_sockets", with: "connect"), in: helper) == 1, "another name")
        // The SVC-5 security re-check (e): the exempt text in a comment exempts nothing, and a match exempts only a hit inside it.
        #expect(hits("let f = dlsym(handle, name) // " + closefrom, in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1,
                "an evil lookup whose comment holds the real one")
        #expect(hits("let f = dlsym(handle, name) /* " + closefrom + " */", in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1)
        #expect(hits("let g = dlsym(h, n); " + closefrom, in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1,
                "the match exempts its own dlsym, not the one before it")
        #expect(hits("/* 🙂🙂 */ let g = dlsym(h, n); " + closefrom, in: "Sources/BrahmaSafety/Process/Spawn.swift") == 1,
                "positions survive blanked text outside the Basic Multilingual Plane")
        #expect(hits("let s = \"🙂🙂\"; " + closefrom, in: "Sources/BrahmaSafety/Process/Spawn.swift") == 0)
        // (d): the attributes that bind a Swift name to a C symbol, in any form.
        #expect(hits("@_silgen_name(\"connect\") func c(_ fd: Int32) -> Int32") == 1)
        #expect(hits("@_extern(c, \"bind\") func b() -> Int32\n@_cdecl(\"x\") func x() {}") == 2)
        #expect(hits("@_silgen_name (\"socket\") func s() -> Int32") == 1, "white space before the paren")
        #expect(hits("// @_silgen_name(\"connect\")\nlet t = \"@_cdecl\"") == 0, "prose")
    }

    /// Every `unixSocketExempt` site still exempts a hit of its file (else the exemption is dropped).
    @Test func unixSocketExemptionsAreLive() throws {
        let root = EngineGitGuardTests.packageRoot
        for (path, sites) in SafetyLint.Rule.unixSocketExempt {
            let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            let all = SafetyLint.unixSocketHits(in: text, path: nil)
            let kept = SafetyLint.unixSocketHits(in: text, path: path)
            #expect(all.count - kept.count == sites.count, "\(path): each exemption exempts one hit")
            for (pattern, reason) in sites {
                #expect(!reason.isEmpty)
                #expect(SafetyLint.regexHits(in: text, pattern: pattern).count == 1, "\(path): \(pattern) matches once")
            }
        }
    }

    /// SVC-4 security review: `umask(` (process-wide: it tightens every other thread's files while it is set) appears only in
    /// the kernel's `LocalSocket`, and there only off Darwin.
    @Test func umaskOnlyInLocalSocket() throws {
        let root = EngineGitGuardTests.packageRoot
        var users: [String] = []
        for dir in SafetyLint.scanned + SafetyLint.Rule.appAndHelpers {
            for (path, text) in try SafetyLint.sources(under: dir, root: root)
            where SafetyLint.regexHits(in: text, pattern: #"\bumask\s*\("#).count > 0 {
                users.append(path)
            }
        }
        #expect(users == ["Sources/BrahmaSafety/Net/LocalSocket.swift"], "\(users)")
    }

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

    /// Slash sweep fix round 1: every per-match exemption names a scanned file, gives its reason, and still matches a hit
    /// there (an exemption left behind by a fix would hide the next site with that spelling).
    @Test func siteExemptionsAreLive() throws {
        let raw = try SafetyLint.rawHits(root: Self.root)
        for rule in SafetyLint.Rule.allCases {
            for (path, sites) in rule.siteExempt {
                #expect(rule.only?.contains(where: { path.hasPrefix($0) }) ?? true, "\(rule.rawValue): \(path) is outside the rule's scope")
                for (snippet, reason) in sites {
                    #expect(!reason.isEmpty, "\(rule.rawValue): \(path) \(snippet) needs a reason")
                    #expect(raw[rule]?.contains { $0.path == path && $0.snippet == snippet } == true,
                            "\(rule.rawValue): \(path) no longer has \(snippet); drop the exemption")
                }
            }
        }
    }

    /// The lints read their sources from `SourceCorpus`, once per process: the cached list is exactly what a fresh walk of the
    /// disk finds (the same files, in the same order, with the same text) for every root a lint scans, each file is read once
    /// whichever root lists it, and the memoized scan is the scan.
    @Test func corpusMatchesDisk() throws {
        let roots = Set(SafetyLint.scanned + SafetyLint.Rule.allCases.flatMap(\.alsoScanned) + ["Sources", "Sources/BrahmaCore"])
        var byPath: [String: SourceCorpus.File] = [:]
        for dir in roots.sorted() {
            let cached = try SourceCorpus.files(under: dir, root: Self.root)
            let disk = try SourceCorpus.uncached(under: dir, root: Self.root)
            #expect(!disk.isEmpty, "\(dir): no sources")
            #expect(cached.map(\.path) == disk.map(\.path), "\(dir): the cached file set differs from the disk")
            #expect(zip(cached, disk).allSatisfy { $0.text == $1.text }, "\(dir): a cached text differs from the disk")
            #expect(try SafetyLint.sources(under: dir, root: Self.root).map(\.path) == disk.map(\.path))
            for file in cached {
                if let seen = byPath[file.path] { #expect(seen === file, "\(file.path) was read twice") } else { byPath[file.path] = file }
            }
        }
        #expect(try EngineGitGuardTests.sources(under: "Sources").map(\.path) == SourceCorpus.uncached(under: "Sources", root: Self.root).map(\.path))
        // The memo holds the scan.
        func flat(_ hits: [SafetyLint.Rule: [SafetyLint.RawHit]]) -> [String] {
            SafetyLint.Rule.allCases.flatMap { rule in (hits[rule] ?? []).map { "\(rule)|\($0.hit)|\($0.snippet ?? "")" } }
        }
        #expect(flat(try SafetyLint.rawHits(root: Self.root)) == flat(try SafetyLint.scanRawHits(root: Self.root)))
    }

    /// The comment blanking's byte walk (a plain ASCII line) and its Character walk (any other line) agree, the line breaks
    /// split as `String.split(separator: "\n")` splits them (a `"\r\n"` is one Character), and line numbers count line feeds.
    @Test func blankingMatchesTheCharacterWalk() {
        func byCharacters(_ text: String, _ line: (Substring) -> String) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false).map(line).joined(separator: "\n")
        }
        let samples = ["a\r\nb // c\r\nd", "x\n\n// y\n", "é // \"x\"", "\"a//b\" // c", "s = \"\\\"//\" // t", "a/\u{301}/b // c", "\n", "",
                       "//", "/\u{301}/ x", "\t// tab", "x = \"é\" // ü\r", "e\u{301}//f", "p.hasPrefix(\"https://x\") // \"y\"", "\"\\\\\" // z",
                       "let a = 1 /* b */ // c\nlet d = \"//\"\n"]
        for text in samples {
            #expect(EngineGitGuardTests.code(text) == byCharacters(text, EngineGitGuardTests.codeLine), "\(text.debugDescription)")
            #expect(SafetyLint.slashLiteralCode(text) == byCharacters(text, SafetyLint.slashLiteralLine), "\(text.debugDescription)")
        }
        let text = "a\nbé\n\nc\r\nd\u{2028}e\n"
        let ns = text as NSString, scan = ScanText(text)
        for offset in 0...ns.length {
            let feeds = (text.utf16.prefix(offset).filter { $0 == 10 }).count
            #expect(SafetyLint.line(of: offset, in: ns) == feeds + 1 && scan.line(of: offset) == feeds + 1, "\(offset)")
        }
    }

    /// The scan's fast matchers find exactly what their plain patterns find: `promptEscapeHits` (scanned without the
    /// comma-`.clean` alternative where it cannot match) and `pathPrefixMatches` (run only over the lines naming a method), on
    /// the edge cases and on the real kernel and Keychain sources.
    @Test func fastMatchersMatchThePlainPatterns() throws {
        func plainEscape(_ code: ScanText) -> [String] { SafetyLint.regexHits(in: code, pattern: SafetyLint.Rule.promptEscape.pattern).map { "\($0.line) \($0.text)" } }
        func fastEscape(_ code: ScanText) -> [String] { SafetyLint.promptEscapeHits(in: code).map { "\($0.line) \($0.text)" } }
        func plainPrefix(_ code: ScanText) -> [String] {
            code.matches(SafetyLint.Rule.pathPrefix.pattern).map { m in (0..<m.numberOfRanges).map { "\(m.range(at: $0))" }.joined(separator: " ") }
        }
        func fastPrefix(_ code: ScanText) -> [String] {
            SafetyLint.pathPrefixMatches(in: code).map { m in (0..<m.numberOfRanges).map { "\(m.range(at: $0))" }.joined(separator: " ") }
        }
        let samples = [
            "b.quote(nil, .agent(a, b, .clean), maxChars: 1)", "f(x,\n    .clean)\nlet y = 1", "f(x, .clean )\ng(\\(engine: e), .clean)",
            "let t = TaintState.clean; f(a,.clean)", "no hatch here", "",
            "s.starts(\n    with: root)\np.hasPrefix(base)", "a.b(c).contains(path); x[i].hasSuffix(dir)\n\nq.dropFirst(root.count)",
            "p.starts(with:\n\n  base) + r.starts( with :\nhome)", "x\r.hasPrefix(path)\ny.contains(home)", "é.hasPrefix(root)\u{2028}z.dropLast(p.count)",
            "a.contains(b).contains(path).hasPrefix(root)", ".contains(prefix)",
        ]
        for sample in samples {
            let code = ScanText(sample)
            #expect(fastEscape(code) == plainEscape(code), "\(sample.debugDescription)")
            #expect(fastPrefix(code) == plainPrefix(code), "\(sample.debugDescription)")
        }
        #expect(fastEscape(ScanText("b.quote(nil, .agent(a, b, .clean), maxChars: 1)")).count == 2, "the comma `.clean` is still found")
        for dir in ["Sources/BrahmaSafety", "Sources/BrahmaKeychain"] {
            for file in try SourceCorpus.files(under: dir, root: Self.root) {
                #expect(fastEscape(file.code) == plainEscape(file.code), "\(file.path)")
                #expect(fastPrefix(file.slashCode) == plainPrefix(file.slashCode), "\(file.path)")
            }
        }
    }

    /// Ruling S3-2: a zero scope (or an exemption) outside the scanned roots would pass whatever its directory holds.
    @Test func zeroScopesLieUnderScannedRoots() {
        for rule in SafetyLint.Rule.allCases {
            let roots = SafetyLint.scanned + rule.alsoScanned
            #expect(SafetyLint.unscanned(rule.zero, roots: roots).isEmpty, "\(rule.rawValue): \(SafetyLint.unscanned(rule.zero, roots: roots)) is not scanned")
            for dir in rule.alsoScanned {
                #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: dir).path), "\(rule.rawValue): \(dir) does not exist")
            }
            #expect(SafetyLint.unscanned(Array(rule.zeroExempt.keys), roots: roots).isEmpty, "\(rule.rawValue): an exemption outside the scan")
            #expect(SafetyLint.unscanned(rule.only ?? [], roots: roots).isEmpty, "\(rule.rawValue): a scope outside the scan")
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
        #expect(slash(#"u.hasPrefix("https://")"#) == 0, "the HTTPS scheme is exempt")
        #expect(slash(#"t.contains("://"); u.hasPrefix("file://")"#) == 2, "a scheme is split by bytes (`PathBytes.splitScheme`)")
        #expect(slash(#"s.range(of: "^[^/]+$", options: .regularExpression)"#) == 0, "a regular expression is not a Character comparison")
        // Per match: a regular expression on the line does not exempt another comparison beside it.
        #expect(slash(#"s.range(of: "^[^/]+$", options: .regularExpression) != nil && t.contains("/")"#) == 1)
        #expect(slash(#"t.contains("/") && s.range(of: "a/", options: [.regularExpression, .caseInsensitive]) != nil"#) == 1)
        #expect(SafetyLint.slashLiteralHits(in: #"a.hasPrefix(b +  "/")"#).map(\.snippet) == [#".hasPrefix(b + "/")"#])
        #expect(SafetyLint.Rule.slashLiteralExempt.values.allSatisfy { !$0.isEmpty })
        #expect(try SafetyLint.hits(root: Self.root)[.slashLiteral]?.isEmpty == true, "a Character comparison with a / literal in the kernel, the engine, the app model or the Keychain")
        // `pathPrefix`: a Character prefix, suffix or substring check against a variable named like a path, and a Character
        // `dropFirst`/`dropLast` by a `.count`; never a byte one, a literal, a closure, or a name that looks like no path.
        func prefix(_ code: String) -> [String] { SafetyLint.pathPrefixHits(in: SafetyLint.slashLiteralCode(code)).map(\.snippet) }
        #expect(prefix(#"name.hasPrefix(prefix); x.hasSuffix(rootDir); p.contains(base + "x"); s.starts(with: home)"#)
                == ["name.hasPrefix(prefix)", "x.hasSuffix(rootDir)", #"p.contains(base + "x")"#, "s.starts(with: home)"])
        #expect(prefix("path.hasPrefix(x); SandboxPath.key($0).hasPrefix(k); a.sourcePath.dropFirst(root.count + 1); b.dropLast(ext.count)")
                == ["path.hasPrefix(x)", "SandboxPath.key($0).hasPrefix(k)", "a.sourcePath.dropFirst(root.count + 1)", "b.dropLast(ext.count)"])
        #expect(prefix(#"error?.hasPrefix(Store.heldJournalPrefix); s.hasPrefix(\#n    branchName)"#) == ["error?.hasPrefix(Store.heldJournalPrefix)", "s.hasPrefix( branchName)"])
        #expect(prefix(#"path.hasPrefix("item/"); s.hasPrefix(x); p.utf8.starts(with: root.utf8); PathBytes.hasPrefix(path, root)"#).isEmpty)
        #expect(prefix(#"paths.contains { $0.hasPrefix("a") }; dirs.contains(where: { $0 == path }); (1...9).contains(refs.count)"#).isEmpty)
        #expect(prefix(#"data.prefix(8).contains(0); t.dropFirst(prefix.utf8.count); t.dropFirst(2); words.dropFirst(n)"#).isEmpty)
        #expect(prefix("p.hasPrefix(root) // q.hasPrefix(root)") == ["p.hasPrefix(root)"], "a comment is blanked")
        #expect(try SafetyLint.hits(root: Self.root)[.pathPrefix]?.isEmpty == true, "a Character prefix check of a path in the kernel, the engine, the app model or the Keychain")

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
