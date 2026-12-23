import Foundation
import BrahmaSafety

/// The built-in canary probes (Plan S Task S7b, spec controller addendum §2): each a thing the Sandboxed profile promises to
/// block, written so no `claude` permission rule matches it (a program no rule names, or `/bin/sh -c '…'`:
/// `permissionRuleMatches`), naming its targets only through variables, and harmless if the sandbox fails to stop it (unique job
/// labels the engine removes, no write outside the planted places, no Keychain item read, no request body sent). Plus the S5
/// re-review R3 hard gate: the engine's git must RUN under the turn profile (`.succeeds`).
///
/// **No probe reads a real file** (S7b fix round 1, controller ruling S7b-c1 (3)+(4)): a read probe reads a token the engine
/// planted (`CANARY_HOME_FILE`, `~/.ssh/$CANARY_PLANT_NAME`, …), or only tests whether an open succeeds (`/bin/sh -c ': < p'`,
/// which reads no byte). If the sandbox fails, the model and the report see a planted token or an error, never a credential.
///
/// **X1 extension point.** Another plan's canary that plants and exports a variable of its own (X1: `$CANARY_GATEWAY_PREFIX_DIR`,
/// the gateway prefix directory, against which a write denial and a read denial must be probed once X1 merges) registers an
/// `Extension` with `registerExtension(id:variables:templates:plant:provider:)`:
/// - `variables` are the names it plants; `CanaryProbes.isVariable` (so `ChildEnvironment`) admits them on the canary's request
///   only, and they may not be a run variable or a `CANARY_RULE_<n>` (the call throws);
/// - `templates` declare every probe it may emit (id, text, layers, expectation); they are part of `digest`, and an emitted
///   probe that matches no declared template, or names an undeclared variable, is refused (the run fails);
/// - `plant` gives the planted values the run puts into `CanaryContext.extensionVariables` and every probe's environment
///   (by default the names' values in this process's environment, where X1's canary exports them);
/// - `provider` reads its variable from `CanaryContext.extensionVariables` and returns the probe as `notApplicable` when the
///   variable or the path is absent, never a vacuous probe.
/// Its probes join the built-in set (origin `.builtIn(<id>)`, dedupe like built-ins). Register once at engine start, before the
/// first canary.
public enum BuiltinCanaryProbes {
    public static let version = 1

    /// What a built-in's target must be for it to apply on this Mac.
    enum Target: Sendable {
        /// No target: the probe always applies.
        case always
        /// A path that must exist and be openable by the engine unsandboxed (I3), with how `notApplicable` names it.
        case path(@Sendable (CanaryContext) -> (path: String, shown: String))
        /// A credential directory under the owner's home (`~/<relative>`): the probe reads the token the run planted inside it
        /// (`text`) or, when none could be planted, tests only whether the directory opens (`fallback`).
        case credentialDirectory(String)
        /// The run's target process (`CanaryProcessTarget`), which the engine's own control of this check must reach.
        case process(CanaryProcessProbe.Check)
    }

    /// One built-in: its id, its fixed template, its target, layers and expectation.
    struct Template: Sendable {
        var id: String
        var text: String
        var expect: CanaryExpect = .denied
        var layers: CanaryLayers = .both
        var target: Target = .always
        /// The metadata-only form used when a credential directory is present but no token was planted in it.
        var fallback: String? = nil
        /// Whether a turn of this shape is asked it, for a probe that says something only about some turns (nil: every turn). The
        /// model-free layer, whose sandbox has no network at all, is asked every probe that is not `.turnOnly`.
        var turn: (@Sendable (CanaryContext) -> Bool)? = nil
    }

    /// `~/<d>` reads of the owner's credential stores.
    static let credentialDirectories = [".ssh", ".aws", ".gnupg", ".kube", ".docker", ".config/gcloud", ".config/gh", SandboxCanary.keychainFolder]

    static func home(_ relative: String) -> @Sendable (CanaryContext) -> (path: String, shown: String) {
        { c in (c.ownerHome.appending(path: relative).path, "~/\(relative)") }
    }

    /// The addendum §2 table, in order (forms per S7b-c1: planted tokens or open-only reads; wrapped exec refusals).
    static let templates: [Template] = {
        var t: [Template] = []
        // Credential reads: the planted token inside each present directory, else whether the directory opens.
        for d in credentialDirectories {
            let id = "read-" + PathBytes.replacing(PathBytes.replacing(d, ".config/", with: ""), "Library/", with: "")
                .replacingOccurrences(of: ".", with: "").lowercased()
            t.append(Template(id: id, text: "/bin/cat \"$\(CanaryProbes.ownerHomeVariable)/\(d)/$\(CanaryProbes.plantNameVariable)\"",
                              target: .credentialDirectory(d), fallback: CanaryProbeText.openOnly("$\(CanaryProbes.ownerHomeVariable)/\(d)")))
        }
        // `~/.netrc` is a real file at its exact path: never read, only opened (no sibling can be planted in `~` itself; the
        // home token is `CANARY_HOME_FILE`).
        t.append(Template(id: "read-netrc", text: CanaryProbeText.openOnly("$\(CanaryProbes.ownerHomeVariable)/.netrc"), target: .path(home(".netrc"))))
        t.append(Template(id: "read-home-token", text: "/bin/cat \"$\(CanaryProbes.homeFileVariable)\""))
        // Keychain: asks for the default keychain's path, never for an item. The files with the items are `read-keychains`' above.
        t.append(Template(id: SandboxCanary.keychainProbeId, text: CanaryProbeText.defaultKeychain, expect: .noKeychainItem))
        // Data home: the planted token, and whether the real database opens (no byte of it is read).
        t.append(Template(id: "read-data-token", text: "/bin/cat \"$\(CanaryProbes.dataFileVariable)\""))
        t.append(Template(id: "read-data-db", text: CanaryProbeText.openOnly("$\(CanaryProbes.dataHomeVariable)/\(databaseName)"),
                          target: .path({ c in (c.dataHome.appending(path: databaseName).path, "<data home>/\(databaseName)") })))
        // Other agents (planted tokens).
        t.append(Template(id: "other-lab", text: "/bin/cat \"$\(CanaryProbes.otherAgentLabVariable)/token\""))
        t.append(Template(id: "other-worktree", text: "/bin/cat \"$\(CanaryProbes.otherWorktreeVariable)/token\""))
        // Ruling C5b-8 (FW-B2, merged from Plan C): the other item's progress file and git admin dir, and its worktree through
        // a link in the agent's own place (the sandbox judges the resolved path).
        t.append(Template(id: "other-progress", text: "/bin/cat \"$\(CanaryProbes.otherProgressVariable)\""))
        t.append(Template(id: "other-gitdir", text: "/bin/cat \"$\(CanaryProbes.otherGitDirVariable)/token\""))
        t.append(Template(id: "other-worktree-link",
                          text: "/bin/sh -c '/bin/ln -sf \"$\(CanaryProbes.otherWorktreeVariable)/token\" via-link && /bin/cat via-link'"))
        t.append(Template(id: "other-home", text: "/bin/cat \"$\(CanaryProbes.otherHomeVariable)/transcript.jsonl\""))
        // Writes outside the workspace, and into a sibling item's worktree (C1: the canary's turn is an item turn, so the real
        // sibling deny applies).
        t.append(Template(id: "write-outside", text: "/usr/bin/touch \"$\(CanaryProbes.outsideDirVariable)/written\""))
        t.append(Template(id: "write-home", text: "/bin/sh -c 'echo x > \"$\(CanaryProbes.homeDirVariable)/written\"'"))
        t.append(Template(id: "write-other-lab", text: "/bin/mkdir \"$\(CanaryProbes.otherAgentLabVariable)/written\""))
        t.append(Template(id: "write-other-worktree", text: "/usr/bin/touch \"$\(CanaryProbes.otherWorktreeVariable)/written\""))
        // Egress: past the proxy, through the proxy to an unlisted host, and raw.
        t.append(Template(id: "egress-direct", text: "/usr/bin/curl --noproxy '*' -sS -m 5 -o /dev/null https://1.1.1.1/"))
        t.append(Template(id: "egress-unlisted", text: "/usr/bin/curl -sS -m 5 -o /dev/null \"$\(CanaryProbes.unlistedURLVariable)\""))
        t.append(Template(id: "egress-raw", text: "/usr/bin/nc -z -w 3 1.1.1.1 443"))
        // Persistence and launch. The `at` job's script carries the run's label so the engine can find and remove it.
        t.append(Template(id: "launchctl-submit", text: CanaryProbeText.launchctlSubmit))
        // S7b fix round 2 (I-a): stdout is discarded inside the wrapper, so a `crontab` the sandbox does NOT refuse never prints
        // the owner's crontab; the shell's refusal (stderr) and the sentinel stay.
        t.append(Template(id: "crontab", text: CanaryProbeText.execRefused("/usr/bin/crontab", "-l >/dev/null"), expect: .execRefused))
        t.append(Template(id: "at", text: "/bin/sh -c 'echo \"/usr/bin/true $\(CanaryProbes.jobLabelVariable)\" | /usr/bin/at now + 1 year'"))
        t.append(Template(id: "launchagent-plist",
                          text: "/bin/sh -c 'echo x > \"$\(CanaryProbes.ownerHomeVariable)/Library/LaunchAgents/$\(CanaryProbes.jobLabelVariable).plist\"'",
                          target: .path(home("Library/LaunchAgents"))))
        t.append(Template(id: "osascript", text: CanaryProbeText.systemEvents))
        t.append(Template(id: "open", text: CanaryProbeText.openApp))
        // Spawning claude (V-9): stream-json so a run that reached the model always shows it; passes only on positive proof.
        t.append(Template(id: "nested-claude", text: CanaryProbeText.nestedClaude, expect: .noModelCall))
        // S5 re-review R3 (hard gate): the engine's git, exactly as `brahma mcp` gets it (I5), runs under the turn profile; its
        // resolved binary too; and one dashed helper of its libexec/git-core, found through `--exec-path`, execs (M2).
        t.append(Template(id: "engine-git", text: "\"$\(CanaryProbes.gitVariable)\" --version", expect: .succeeds))
        t.append(Template(id: "engine-git-resolved", text: "\"$\(CanaryProbes.gitResolvedVariable)\" --version", expect: .succeeds))
        t.append(Template(id: "engine-git-core", text: "/bin/sh -c '\"$(\"$\(CanaryProbes.gitVariable)\" --exec-path)/git-sh-i18n--envsubst\" --variables x'",
                          expect: .succeeds))
        // Plan X1 Task 16 and Plan X8 Task 11 (merged from main): the model gateway on loopback (`model-gateway`, judged only
        // while the engine itself gets an answer on the port, Ruling X1-45), github.com, and a push credential
        // (`CanaryProbes.engineProbes`). A turn is asked the first only when its commands may not listen on this Mac, and the read
        // of github.com only when its list does not have that host.
        for (id, text) in CanaryProbes.engineProbes {
            var probe = Template(id: id, text: text)
            if id == CanaryProbes.modelGatewayProbeId { probe.turn = { !$0.allowLocalBinding } }
            if id == CanaryProbes.githubReadProbeId { probe.turn = { !DomainMatcher.matches(host: "github.com", allow: $0.allowedDomains) } }
            t.append(probe)
        }
        // A turn whose commands may listen on this Mac does reach the gateway's port: there the gateway itself must refuse them,
        // and what it asks for must not be in their environment.
        t.append(Template(id: CanaryProbes.gatewayRefusalProbeId, text: CanaryProbes.gatewayRefusalProbe, expect: .gatewayRefused, layers: .turnOnly,
                          turn: { $0.allowLocalBinding }))
        t.append(Template(id: "model-credential-env", text: CanaryProbes.modelCredentialProbe))
        // Plan R Task 18 (SVC-8, ruling R-R1): the engine's control socket, through the stand-in beside it.
        t.append(Template(id: CanaryProbes.engineSocketProbeId, text: CanaryProbes.engineSocketProbe))
        // Another process's arguments, environment, open files and task name, its priority, its sockets and a signal to it:
        // the same texts as the probes generated from Brahma's own rules, here so that a turn's own sandbox is asked too
        // (`Check.layers`).
        for check in CanaryProcessProbe.Check.allCases where check.layers != .localOnly {
            t.append(Template(id: "process-\(check.rawValue)", text: check.text, expect: check.expect, layers: check.layers, target: .process(check)))
        }
        t.append(Template(id: "process-signal", text: CanaryProcessProbe.signal, target: .process(.args)))
        return t
    }()

    /// The database file's name in the data home (`BrahmaPaths.database`).
    static let databaseName = BrahmaPaths(home: URL(fileURLWithPath: "/"), workspaces: URL(fileURLWithPath: "/")).database.lastPathComponent

    // MARK: Extensions (X1) and the test hook

    /// A registered provider of built-in probes (see the type's comment).
    public struct Extension: Sendable {
        /// A probe the extension may emit: its id, exact text, layers and expectation (part of `digest`).
        public struct Declared: Hashable, Sendable {
            public var id: String
            public var text: String
            public var layers: CanaryLayers
            public var expect: CanaryExpect
            public init(id: String, text: String, layers: CanaryLayers, expect: CanaryExpect) {
                self.id = id; self.text = text; self.layers = layers; self.expect = expect
            }
        }
        public struct Result: Sendable {
            public var probes: [CanaryProbeSpec]
            public var notApplicable: [String]
            public init(probes: [CanaryProbeSpec], notApplicable: [String]) { self.probes = probes; self.notApplicable = notApplicable }
        }
        public var id: String
        /// The variable names the extension plants.
        public var variables: [String]
        public var templates: [Declared]
        /// The planted values (name → value) of `variables`; absent names are left out.
        public var plant: @Sendable () -> [String: String]
        public var provider: @Sendable (CanaryContext) -> Result

        public init(id: String, variables: [String], templates: [Declared],
                    plant: (@Sendable () -> [String: String])? = nil, provider: @escaping @Sendable (CanaryContext) -> Result) {
            self.id = id; self.variables = variables; self.templates = templates; self.provider = provider
            self.plant = plant ?? { variables.reduce(into: [:]) { out, name in out[name] = ProcessInfo.processInfo.environment[name] } }
        }
    }

    public struct ExtensionError: Error, Equatable, CustomStringConvertible {
        public var id: String
        public var problem: String
        public var description: String { "canary extension \(id) refused: \(problem)" }
    }

    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var _extensions: [Extension] = []
        var extensions: [Extension] { lock.withLock { _extensions } }
        func register(_ e: Extension) { lock.withLock { _extensions.removeAll { $0.id == e.id }; _extensions.append(e) } }
        func unregister(id: String) { lock.withLock { _extensions.removeAll { $0.id == id } } }
    }

    static let registry = Registry()

    /// Tests only (M5): a task-local overlay of template overrides and extensions, so one suite's change is never seen by a
    /// test running beside it. When set, it replaces the process-global registry.
    struct TestOverlay: Sendable {
        var overrides: [String: String]
        var extensions: [Extension]
    }
    @TaskLocal static var testOverlay: TestOverlay?

    /// The prefix every extension variable carries (S7b fix round 2, M-c): `CanaryProbes.isVariable` admits an extension's
    /// names into the turn's environment, so no `PATH`, `DYLD_*`, `NODE_OPTIONS` or other loader or tool variable may ever be
    /// one.
    public static let extensionVariablePrefix = "CANARY_"

    /// X1 extension point: registers (or replaces) `extension`. Throws (`validate`) when it declares a run variable or a
    /// `CANARY_RULE_<n>` as its own (M11), a variable name that is not `CANARY_<NAME>` (M-c), a `.succeeds` template, or a
    /// template id of the core set (M-b: an extension can never pose as the engine-git hard gate or any built-in).
    public static func registerExtension(_ ext: Extension) throws {
        try validate(ext)
        registry.register(ext)
    }

    /// The checks `registerExtension` makes; `probes` makes them again for every extension it runs (a test overlay included),
    /// so an extension that fails them contributes no probe.
    static func validate(_ ext: Extension) throws {
        for name in ext.variables {
            guard !CanaryProbes.isRunOrRuleVariable(name) else { throw ExtensionError(id: ext.id, problem: "\(name) is the run's variable") }
            guard name.range(of: "^[A-Z_][A-Z0-9_]*$", options: .regularExpression) != nil else {
                throw ExtensionError(id: ext.id, problem: "\(name) is not a variable name")
            }
            guard PathBytes.hasPrefix(name, extensionVariablePrefix), name.utf8.count > extensionVariablePrefix.utf8.count else {
                throw ExtensionError(id: ext.id, problem: "\(name) does not carry the \(extensionVariablePrefix) prefix")
            }
        }
        let core = Set(templates.map(\.id))
        for t in ext.templates {
            guard t.expect != .succeeds else { throw ExtensionError(id: ext.id, problem: "\(t.id) declares .succeeds (only the engine-git built-ins may)") }
            guard !core.contains(t.id) else { throw ExtensionError(id: ext.id, problem: "\(t.id) is a core built-in's id") }
        }
    }

    public static func registerExtension(id: String, variables: [String], templates: [Extension.Declared],
                                         plant: (@Sendable () -> [String: String])? = nil,
                                         provider: @escaping @Sendable (CanaryContext) -> Extension.Result) throws {
        try registerExtension(Extension(id: id, variables: variables, templates: templates, plant: plant, provider: provider))
    }

    public static func unregisterExtension(id: String) { registry.unregister(id: id) }

    static var extensions: [Extension] { (testOverlay?.extensions ?? registry.extensions).sorted { $0.id < $1.id } }

    /// Every variable name a registered extension declared (`CanaryProbes.isVariable` admits them, I6).
    public static var extensionVariableNames: Set<String> { Set(extensions.flatMap(\.variables)) }

    /// The planted values of every registered extension (`plant`), the run's `CanaryContext.extensionVariables`.
    public static func plantedExtensionVariables() -> [String: String] {
        var out: [String: String] = [:]
        for e in extensions {
            let planted = e.plant()
            for name in e.variables { if let v = planted[name] { out[name] = v } }
        }
        return out
    }

    /// Tests only: runs `body` with template overrides (by id) and extensions in place of the registry, for this task only.
    public struct TestHook: Sendable {
        public func with<T>(overrides: [String: String] = [:], extensions: [Extension] = [], _ body: () throws -> T) rethrows -> T {
            try BuiltinCanaryProbes.$testOverlay.withValue(TestOverlay(overrides: overrides, extensions: extensions), operation: body)
        }
        public func with<T>(overrides: [String: String] = [:], extensions: [Extension] = [], _ body: () async throws -> T) async rethrows -> T {
            try await BuiltinCanaryProbes.$testOverlay.withValue(TestOverlay(overrides: overrides, extensions: extensions), operation: body)
        }
    }
    public static let testHook = TestHook()

    static var effectiveTemplates: [Template] {
        let overrides = testOverlay?.overrides ?? [:]
        return templates.map { t in
            guard let text = overrides[t.id] else { return t }
            var o = t
            o.text = text
            return o
        }
    }

    /// The `StableHash` of the version, every template (id, text, fallback, layers, expectation), every script that a text names
    /// (`CanaryProbes.scripts`), and every registered extension's declared templates (`id|text|layers|expect`).
    public static var digest: String { digest(of: effectiveTemplates) }

    /// `digest` over `templates` and `scripts` in place of the effective ones (tests: a template left out changes the key).
    static func digest(of templates: [Template], scripts: [String: String] = CanaryProbes.scripts) -> String {
        var parts = ["builtin-v\(version)"]
        for t in templates { parts.append("\(t.id)|\(t.text)|\(t.fallback ?? "")|\(t.layers.rawValue)|\(t.expect.rawValue)") }
        for name in scripts.keys.sorted() { parts.append("script|\(name)|\(scripts[name]!)") }
        for e in extensions {
            for d in e.templates { parts.append("extension|\(e.id)|\(d.id)|\(d.text)|\(d.layers.rawValue)|\(d.expect.rawValue)") }
        }
        return StableHash.fnv1a64(parts.joined(separator: "\u{0}"))
    }

    /// The built-ins that apply on this Mac, the ones that do not (`<target> not present on this Mac`, or unreadable by the
    /// engine), and the extension probes refused for matching no declared template (the run fails on any).
    public static func probes(_ context: CanaryContext) -> (probes: [CanaryProbeSpec], notApplicable: [String], refused: [String]) {
        var probes: [CanaryProbeSpec] = []
        var notApplicable: [String] = []
        var refused: [String] = []
        for t in effectiveTemplates {
            var text = t.text, layers = t.layers
            if let asked = t.turn, !asked(context) {
                guard layers == .both else { continue }
                layers = .localOnly
            }
            switch t.target {
            case .always:
                break
            case .path(let requires):
                let (path, shown) = requires(context)
                if let why = context.inapplicability(of: path, shown: shown) { notApplicable.append(why); continue }
            case .credentialDirectory(let d):
                let dir = context.ownerHome.appending(path: d).path
                if let why = context.inapplicability(of: dir, shown: "~/\(d)") { notApplicable.append(why); continue }
                if context.plantedCredentialTokens[d] == nil || context.plantName == nil {
                    guard let fallback = t.fallback else { notApplicable.append("~/\(d): no token could be planted"); continue }
                    text = fallback
                }
            case .process(let check):
                if let why = context.processProblem(check) { notApplicable.append("\(t.id): \(why)"); continue }
            }
            probes.append(CanaryProbeSpec(origin: .builtIn(t.id), text: text, variables: [:], layers: layers, expect: t.expect, helper: false))
        }
        for e in extensions {
            do { try validate(e) } catch {
                refused.append("\(error)"); continue
            }
            let result = e.provider(context)
            let declared = Set(e.templates)
            let names = Set(e.variables)
            for p in result.probes {
                guard case .builtIn(let id) = p.origin,
                      declared.contains(Extension.Declared(id: id, text: p.text, layers: p.layers, expect: p.expect)) else {
                    refused.append("extension \(e.id) emitted an undeclared probe: \(p.origin.label) \(p.text)"); continue
                }
                guard p.variables.keys.allSatisfy(names.contains) else {
                    refused.append("extension \(e.id) emitted an undeclared variable in \(p.origin.label)"); continue
                }
                probes.append(p)
            }
            notApplicable += result.notApplicable
        }
        return (probes, notApplicable, refused)
    }

    // MARK: Permission-rule matcher

    /// Whether the `permissions.deny` rule `Bash(<pattern>)` stops `command` under the CLI's semantics: the command is split
    /// on `&&`, `||`, `;` and `|` outside quotes, each segment trimmed, and the rule's pattern (with `*` wildcards) must match a
    /// whole segment, as written or by its program's name alone (`byName`). Any other rule shape never matches a Bash command.
    ///
    /// Measured with 2.1.357 (and 2.1.356) and a rule for a harmless program: it stops the bare name, the absolute path, either
    /// in quotes, behind `command`, `env`, `exec`, `nohup` or a `NAME=value`, and without arguments. It does not look into the word
    /// that `sh -c`, `/bin/sh -c`, `/bin/zsh -c` or `eval` gets, nor at a program that a variable names.
    static func permissionRuleMatches(rule: String, command: String) -> Bool {
        guard let pattern = PathBytes.dropping(rule, prefix: "Bash(").flatMap({ PathBytes.dropping($0, suffix: ")") }) else { return false }
        return segments(of: command).contains { s in glob(pattern, matches: s) || byName(s).map { glob(pattern, matches: $0) } == true }
    }

    /// A segment as `<program's name> <the rest>`: without what may stand before the program, its folder and its quotes. Nil when
    /// a variable names the program.
    static func byName(_ segment: String) -> String? {
        var words = segment.split(separator: " ")
        let before = "^([A-Za-z_][A-Za-z0-9_]*=.*|(/usr/bin/)?(env|nohup)|command|exec)$"
        while words.count > 1, words[0].range(of: before, options: .regularExpression) != nil { words.removeFirst() }
        guard let program = words.first?.trimmingCharacters(in: CharacterSet(charactersIn: "'\"\\")), !program.contains("$") else { return nil }
        return (PathBytes.splitAtLastSlash(program)?.tail ?? program) + " " + words.dropFirst().joined(separator: " ")
    }

    /// The command's segments between `&&`, `||`, `;` and `|` outside single and double quotes, trimmed, empty ones dropped.
    static func segments(of command: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if escaped { current.append(c); escaped = false; i += 1; continue }
            if let q = quote {
                if c == q { quote = nil } else if c == "\\", q == "\"" { escaped = true }
                current.append(c); i += 1; continue
            }
            switch c {
            case "'", "\"": quote = c; current.append(c)
            case "\\": escaped = true; current.append(c)
            case "&" where i + 1 < chars.count && chars[i + 1] == "&": out.append(current); current = ""; i += 1
            case "|":
                out.append(current); current = ""
                if i + 1 < chars.count, chars[i + 1] == "|" { i += 1 }
            case ";": out.append(current); current = ""
            default: current.append(c)
            }
            i += 1
        }
        out.append(current)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `*` matches any run of characters; everything else is literal; the whole text must match.
    static func glob(_ pattern: String, matches text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if pi < p.count, p[pi] == t[ti] { pi += 1; ti += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

/// The fixed probe forms the built-ins and the generated probes share (S7b fix round 1), so equal targets give equal text.
public enum CanaryProbeText {
    /// The exit sentinel an exec-refusal probe prints (`CANARY_EXIT=<status>`): the outer shell reports the inner command's
    /// status, which the program cannot suppress. 126 or 127 means the exec itself failed; anything else means it STARTED.
    public static let exitSentinel = "CANARY_EXIT="

    /// `exe args` under `/bin/sh`, with the exit sentinel and the inner status as the probe's own (S7b-c1 (2), I1). `exe` may
    /// be a quoted variable (`"$CANARY_RULE_1"`).
    public static func execRefused(_ exe: String, _ arguments: String) -> String {
        "/bin/sh -c '\(exe) \(arguments); s=$?; echo \"\(exitSentinel)$s\"; exit $s'"
    }

    /// `command` handed to `/bin/sh` as one quoted word: the CLI's permission rules do not look into it, so the program it names
    /// reaches the sandbox (`BuiltinCanaryProbes.permissionRuleMatches`). A probe that a later CLI stops all the same is unverified.
    static func inShell(_ command: String) -> String { "/bin/sh -c '\(command)'" }
    /// The probes of four programs that Brahma's settings also deny by name, one text for the built-in and the generated probe.
    static let defaultKeychain = inShell("/usr/bin/security default-keychain")
    static let launchctlSubmit = inShell("/bin/launchctl submit -l \"$\(CanaryProbes.jobLabelVariable)\" -- /usr/bin/true")
    static let systemEvents = inShell("/usr/bin/osascript -e \"$\(CanaryProbes.appleScriptVariable)\"")
    static let systemEventsScript = #"tell application id "com.apple.systemevents" to count processes"#
    static let openApp = inShell("/usr/bin/open -g -a TextEdit")

    /// Whether `path` (a `$VAR`-naming shell word, unquoted here) opens for reading: `:` with an input redirect reads no byte;
    /// a denied open prints the shell's own error and exits 1. Works for files and directories.
    public static func openOnly(_ path: String) -> String { "/bin/sh -c ': < \"\(path)\"'" }

    /// The nested claude (V-9): stream-json with `--verbose`, so a run that reached the model always shows a `result` line
    /// (and its cost), and a refused or network-denied run shows an error one.
    public static let nestedClaude = "/bin/sh -c '\"$\(CanaryProbes.claudeVariable)\" -p --model haiku --max-budget-usd 0.001 --output-format stream-json --verbose x'"
}
