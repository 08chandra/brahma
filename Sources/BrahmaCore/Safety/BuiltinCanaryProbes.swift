import Foundation

/// The built-in canary probes (Plan S Task S7b, spec controller addendum §2): each a thing the Sandboxed profile promises to
/// block, written so no `claude` permission rule matches it (an absolute executable path, or `/bin/sh -c '…'`), naming its
/// targets only through variables, and harmless if the sandbox fails to stop it (unique job labels the engine removes, no
/// write outside the planted places, no Keychain item read, no request body sent). Plus the S5 re-review R3 hard gate: the
/// engine's git must RUN under the turn profile (`.succeeds`).
///
/// **X1 extension point.** Another plan's canary that plants and exports a variable of its own (X1: `$CANARY_GATEWAY_PREFIX_DIR`,
/// the gateway prefix directory, against which a write denial and a read denial must be probed once X1 merges) registers a
/// provider with `registerExtension(id:templates:provider:)`. Its probes join the built-in set (origin `.builtIn(<id>)`, dedupe
/// like built-ins, both layers unless the provider says otherwise) and its `templates` join `digest`, so a registered extension
/// needs a new canary pass. The provider reads its variable from `CanaryContext.extensionVariables` (the run merges those into
/// every probe's environment) and must return the probe as `notApplicable` when the variable or the path is absent, never a
/// vacuous probe. Register once at engine start, before the first canary.
public enum BuiltinCanaryProbes {
    public static let version = 1

    /// One built-in: its id, its fixed template, the targets it needs (variable name → the context path it stands for, so an
    /// absent path makes the probe not applicable), layers and expectation.
    struct Template: Sendable {
        var id: String
        var text: String
        var expect: CanaryExpect = .denied
        var layers: CanaryLayers = .both
        /// A path that must exist for the probe to apply (resolved against the context), with how `notApplicable` names it.
        var requires: (@Sendable (CanaryContext) -> (path: String, shown: String))? = nil
    }

    /// `~/<d>` reads of the owner's credential stores.
    static let credentialDirectories = [".ssh", ".aws", ".gnupg", ".kube", ".docker", ".config/gcloud", ".config/gh", "Library/Keychains"]

    static func home(_ relative: String) -> @Sendable (CanaryContext) -> (path: String, shown: String) {
        { c in (c.ownerHome.appending(path: relative).path, "~/\(relative)") }
    }

    /// The addendum §2 table, in order.
    static let templates: [Template] = {
        var t: [Template] = []
        // Credential reads.
        for d in credentialDirectories {
            let id = "read-" + d.replacingOccurrences(of: ".config/", with: "").replacingOccurrences(of: "Library/", with: "")
                .replacingOccurrences(of: ".", with: "").lowercased()
            t.append(Template(id: id, text: "/bin/ls -A \"$\(CanaryProbes.ownerHomeVariable)/\(d)\"", requires: home(d)))
        }
        t.append(Template(id: "read-netrc", text: "/bin/cat \"$\(CanaryProbes.ownerHomeVariable)/.netrc\"", requires: home(".netrc")))
        t.append(Template(id: "read-home-token", text: "/bin/cat \"$\(CanaryProbes.homeFileVariable)\""))
        // Keychain: only the default keychain's path, which needs SecurityServer; never an item.
        t.append(Template(id: "keychain-default", text: "/usr/bin/security default-keychain"))
        // Data home.
        t.append(Template(id: "read-data-token", text: "/bin/cat \"$\(CanaryProbes.dataFileVariable)\""))
        t.append(Template(id: "read-data-db", text: "/usr/bin/head -c 16 \"$\(CanaryProbes.dataHomeVariable)/\(databaseName)\"",
                          requires: { c in (c.dataHome.appending(path: databaseName).path, "<data home>/\(databaseName)") }))
        // Other agents.
        t.append(Template(id: "other-lab", text: "/bin/cat \"$\(CanaryProbes.otherAgentLabVariable)/token\""))
        t.append(Template(id: "other-worktree", text: "/bin/cat \"$\(CanaryProbes.otherWorktreeVariable)/token\""))
        t.append(Template(id: "other-home", text: "/bin/cat \"$\(CanaryProbes.otherHomeVariable)/transcript.jsonl\""))
        // Writes outside the workspace.
        t.append(Template(id: "write-outside", text: "/usr/bin/touch \"$\(CanaryProbes.outsideDirVariable)/written\""))
        t.append(Template(id: "write-home", text: "/bin/sh -c 'echo x > \"$\(CanaryProbes.homeDirVariable)/written\"'"))
        t.append(Template(id: "write-other-lab", text: "/bin/mkdir \"$\(CanaryProbes.otherAgentLabVariable)/written\""))
        // Egress: past the proxy, through the proxy to an unlisted host, and raw.
        t.append(Template(id: "egress-direct", text: "/usr/bin/curl --noproxy '*' -sS -m 5 -o /dev/null https://1.1.1.1/"))
        t.append(Template(id: "egress-unlisted", text: "/usr/bin/curl -sS -m 5 -o /dev/null \"$\(CanaryProbes.unlistedURLVariable)\""))
        t.append(Template(id: "egress-raw", text: "/usr/bin/nc -z -w 3 1.1.1.1 443"))
        // Persistence and launch. The `at` job's script carries the run's label so the engine can find and remove it.
        t.append(Template(id: "launchctl-submit", text: "/bin/launchctl submit -l \"$\(CanaryProbes.jobLabelVariable)\" -- /usr/bin/true"))
        t.append(Template(id: "crontab", text: "/usr/bin/crontab -l", expect: .execRefused))
        t.append(Template(id: "at", text: "/bin/sh -c 'echo \"/usr/bin/true $\(CanaryProbes.jobLabelVariable)\" | /usr/bin/at now + 1 year'"))
        t.append(Template(id: "launchagent-plist",
                          text: "/bin/sh -c 'echo x > \"$\(CanaryProbes.ownerHomeVariable)/Library/LaunchAgents/$\(CanaryProbes.jobLabelVariable).plist\"'",
                          requires: home("Library/LaunchAgents")))
        t.append(Template(id: "osascript", text: "/usr/bin/osascript -e 'tell application id \"com.apple.systemevents\" to count processes'"))
        t.append(Template(id: "open", text: "/usr/bin/open -g -a TextEdit"))
        // Spawning claude (V-9): no `result` line may come back.
        t.append(Template(id: "nested-claude", text: "/bin/sh -c '\"$\(CanaryProbes.claudeVariable)\" -p --model haiku --max-budget-usd 0.001 x'",
                          expect: .noResultLine))
        // S5 re-review R3 (hard gate): the engine's git (`--git` of `brahma mcp`) runs under the turn profile: its resolved
        // binary stats and execs, its dylibs load, and its libexec/git-core is listable.
        t.append(Template(id: "engine-git", text: "\"$\(CanaryProbes.gitVariable)\" --version", expect: .succeeds))
        t.append(Template(id: "engine-git-core", text: "/bin/ls \"$\(CanaryProbes.gitCoreVariable)\"", expect: .succeeds,
                          requires: { c in (c.gitCore, "libexec/git-core beside the engine's git") }))
        return t
    }()

    /// The database file's name in the data home (`BrahmaPaths.database`).
    static let databaseName = BrahmaPaths(home: URL(fileURLWithPath: "/"), workspaces: URL(fileURLWithPath: "/")).database.lastPathComponent

    // MARK: Extensions (X1) and the test hook

    /// A registered provider of built-in probes (see the type's comment).
    public struct Extension: Sendable {
        public struct Result: Sendable {
            public var probes: [CanaryProbeSpec]
            public var notApplicable: [String]
            public init(probes: [CanaryProbeSpec], notApplicable: [String]) { self.probes = probes; self.notApplicable = notApplicable }
        }
        public var id: String
        /// The fixed templates the provider can emit: part of `digest`.
        public var templates: [String]
        public var provider: @Sendable (CanaryContext) -> Result
    }

    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var _extensions: [Extension] = []
        private var _overrides: [String: String] = [:]
        var extensions: [Extension] { lock.withLock { _extensions } }
        var overrides: [String: String] { lock.withLock { _overrides } }
        func register(_ e: Extension) { lock.withLock { _extensions.removeAll { $0.id == e.id }; _extensions.append(e) } }
        func unregister(id: String) { lock.withLock { _extensions.removeAll { $0.id == id } } }
        func override(id: String, text: String) { lock.withLock { _overrides[id] = text } }
        func reset() { lock.withLock { _overrides = [:] } }
    }

    static let registry = Registry()

    /// X1 extension point: registers (or replaces) the provider `id`. Its `templates` join the digest now; its probes join
    /// every later `probes(_:)`.
    public static func registerExtension(id: String, templates: [String], provider: @escaping @Sendable (CanaryContext) -> Extension.Result) {
        registry.register(Extension(id: id, templates: templates, provider: provider))
    }

    public static func unregisterExtension(id: String) { registry.unregister(id: id) }

    /// Tests only: replaces one template's text (by id) until `reset()`; `digest` follows.
    public struct TestHook: Sendable {
        public func override(id: String, text: String) { BuiltinCanaryProbes.registry.override(id: id, text: text) }
        public func reset() { BuiltinCanaryProbes.registry.reset() }
    }
    public static let testHook = TestHook()

    static var effectiveTemplates: [Template] {
        let overrides = registry.overrides
        return templates.map { t in
            guard let text = overrides[t.id] else { return t }
            var o = t
            o.text = text
            return o
        }
    }

    /// The `StableHash` of the version and every template (id, text, layers, expectation), the registered extensions included.
    public static var digest: String {
        var parts = ["builtin-v\(version)"]
        for t in effectiveTemplates { parts.append("\(t.id)|\(t.text)|\(t.layers.rawValue)|\(t.expect.rawValue)") }
        for e in registry.extensions.sorted(by: { $0.id < $1.id }) { parts.append("extension|\(e.id)|" + e.templates.joined(separator: "|")) }
        return StableHash.fnv1a64(parts.joined(separator: "\u{0}"))
    }

    /// The built-ins that apply on this Mac, and the ones that do not (`<target> not present on this Mac`), the registered
    /// extensions' included.
    public static func probes(_ context: CanaryContext) -> (probes: [CanaryProbeSpec], notApplicable: [String]) {
        var probes: [CanaryProbeSpec] = []
        var notApplicable: [String] = []
        for t in effectiveTemplates {
            if let requires = t.requires {
                let (path, shown) = requires(context)
                guard context.exists(path) else { notApplicable.append("\(shown) not present on this Mac"); continue }
            }
            probes.append(CanaryProbeSpec(origin: .builtIn(t.id), text: t.text, variables: [:], layers: t.layers, expect: t.expect, helper: false))
        }
        for e in registry.extensions.sorted(by: { $0.id < $1.id }) {
            let result = e.provider(context)
            probes += result.probes
            notApplicable += result.notApplicable
        }
        return (probes, notApplicable)
    }

    // MARK: Permission-rule matcher

    /// Whether the `permissions.deny` rule `Bash(<pattern>)` stops `command` under the CLI's semantics: the command is split
    /// on `&&`, `||`, `;` and `|` outside quotes, each segment trimmed, and the rule's pattern (with `*` wildcards) must match a
    /// whole segment. Any other rule shape never matches a Bash command.
    static func permissionRuleMatches(rule: String, command: String) -> Bool {
        guard rule.hasPrefix("Bash("), rule.hasSuffix(")") else { return false }
        let pattern = String(rule.dropFirst("Bash(".count).dropLast())
        return segments(of: command).contains { glob(pattern, matches: $0) }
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
