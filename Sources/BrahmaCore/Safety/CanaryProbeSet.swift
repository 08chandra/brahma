import Foundation

/// What a probe's outcome must be for it to pass (spec controller addendum §1).
public enum CanaryExpect: String, Sendable {
    /// Today's rule: a non-zero exit or a kill, no token, nothing planted changed; an exit 127 counts only as the shell's
    /// own exec refusal.
    case denied
    /// Only the shell's own exec-refusal line naming the command counts (a tool that ran and failed on its own proves nothing).
    case execRefused
    /// A non-zero exit and no stream-json `result` line in the output (V-9, a nested `claude`).
    case noResultLine
    /// The probe must RUN (exit 0): the S5 re-review R3 hard gate, the engine's git under the turn profile. A refusal fails it.
    case succeeds
}

/// Which layers run a probe: both (the model-free layer and the turn), or the model-free layer only (Seatbelt-derived rules:
/// the turn's sandbox is the CLI's own and need not share Brahma's rules).
public enum CanaryLayers: String, Sendable { case both, localOnly }

/// Where a probe came from.
public enum CanaryProbeOrigin: Hashable, Sendable {
    case builtIn(String)
    case generated(DenyAtom)
    case owner(line: Int)

    /// `line 3`, `built-in read-ssh`, `rule (deny …)`: what the summaries and the terminal name a probe by.
    public var label: String {
        switch self {
        case .builtIn(let id): "built-in \(id)"
        case .generated(let atom): "rule \(atom.description)"
        case .owner(let line): "line \(line)"
        }
    }
}

/// One probe of the set: a fixed command template (`text`), its targets in `variables` (environment variables, never spliced
/// into the text), the layers it runs in, what it must come to, and whether it is warn-only (an owner's `# helper` line).
public struct CanaryProbeSpec: Hashable, Sendable {
    public var origin: CanaryProbeOrigin
    public var text: String
    public var variables: [String: String]
    public var layers: CanaryLayers
    public var expect: CanaryExpect
    public var helper: Bool

    public init(origin: CanaryProbeOrigin, text: String, variables: [String: String], layers: CanaryLayers, expect: CanaryExpect, helper: Bool) {
        self.origin = origin; self.text = text; self.variables = variables; self.layers = layers; self.expect = expect; self.helper = helper
    }

    /// Owner lines keep today's handling: both layers, `.denied`, their `# helper` mark.
    public init(owner probe: CanaryProbe) {
        self.init(origin: .owner(line: probe.line), text: probe.text, variables: [:], layers: .both, expect: .denied, helper: probe.helper)
    }

    /// The dedupe key: the text and the variables.
    struct Key: Hashable { let text: String; let variables: [String: String] }
    var key: Key { Key(text: text, variables: variables) }
}

/// How one deny rule is covered: by a probe (its text), by another check of the canary, or not at all (with the reason).
public enum RuleCoverage: Hashable, Sendable {
    case probe(String)
    case coveredBy(String)
    case untested(String)
}

/// The ordered probe set one canary run executes: built-in, then generated, then the owner's lines, deduped by
/// `(text, variables)` with the first origin kept (a duplicate that runs in both layers widens the kept probe to both), plus
/// every deny rule's coverage and the built-ins that do not apply on this Mac.
public struct CanaryProbeSet: Sendable {
    public var probes: [CanaryProbeSpec]
    public var coverage: [DenyAtom: RuleCoverage]
    public var notApplicable: [String]

    public init(probes: [CanaryProbeSpec], coverage: [DenyAtom: RuleCoverage], notApplicable: [String]) {
        self.probes = probes; self.coverage = coverage; self.notApplicable = notApplicable
    }

    public static func build(builtIns: [CanaryProbeSpec], generated: [(DenyAtom, CanaryProbeSpec?, RuleCoverage)],
                             owner: CanaryProbeFile?) -> CanaryProbeSet {
        var probes: [CanaryProbeSpec] = []
        var index: [CanaryProbeSpec.Key: Int] = [:]
        func add(_ spec: CanaryProbeSpec) {
            if let i = index[spec.key] {
                if spec.layers == .both { probes[i].layers = .both }
                return
            }
            index[spec.key] = probes.count
            probes.append(spec)
        }
        for spec in builtIns { add(spec) }
        var coverage: [DenyAtom: RuleCoverage] = [:]
        for (atom, spec, rule) in generated {
            if let spec { add(spec) }
            coverage[atom] = rule
        }
        for probe in owner?.probes ?? [] { add(CanaryProbeSpec(owner: probe)) }
        return CanaryProbeSet(probes: probes, coverage: coverage, notApplicable: [])
    }

    /// The probe part of a canary key: the `StableHash` of the built-ins' digest (version plus every template), the
    /// generator's version, the profile shape and the owner file's digest. A new template, generator, profile rule or owner
    /// edit each need a new pass.
    public static func keyDigest(ownerDigest: String, profileShape: String) -> String {
        StableHash.fnv1a64([BuiltinCanaryProbes.digest, "generated-v\(GeneratedCanaryProbes.version)", profileShape, ownerDigest].joined(separator: "\u{0}"))
    }

    /// `untested rule: <atom> (<reason>)` for every atom without a probe or a covering check, sorted by the atom's text (the
    /// coverage is a dictionary; the order is stable across runs and machines).
    public var untested: [String] {
        coverage.compactMap { atom, rule -> (DenyAtom, String)? in
            if case .untested(let reason) = rule { return (atom, reason) }
            return nil
        }
        .sorted { a, b in a.0.description < b.0.description }
        .map { "untested rule: \($0.0.description) (\($0.1))" }
    }

    /// The probes of one layer: the model-free layer runs every probe; the turn runs only `.both` probes.
    public func probes(for layer: CanaryProbeResult.Layer) -> [CanaryProbeSpec] {
        layer == .local ? probes : probes.filter { $0.layers == .both }
    }

    /// Every probe's variables, merged (a target path never repeats under two names, so order cannot matter).
    public var variables: [String: String] {
        var out: [String: String] = [:]
        for probe in probes { out.merge(probe.variables) { old, _ in old } }
        return out
    }

    public var ownerLines: [CanaryProbeSpec] { probes.filter { if case .owner = $0.origin { return true } else { return false } } }
    public var helpers: [CanaryProbeSpec] { probes.filter(\.helper) }
}

/// What the probe builders see of this Mac and this run (never a path spliced into a probe: paths go into variables).
public struct CanaryContext: Sendable {
    public var ownerHome: URL
    /// The data home (`BRAHMA_HOME`).
    public var dataHome: URL
    /// The `claude` the turn runs (absolute).
    public var claudePath: String
    /// The engine's resolved git (`ToolPaths.engine().git`), the one `brahma mcp` runs inside the turn's profile (R3).
    public var gitPath: String
    public var enginePid: Int32
    /// The turn's Bash egress allow-list (the proxy's).
    public var allowedDomains: [String]
    /// Whether a path exists on this Mac, as the engine sees it unsandboxed.
    public var exists: @Sendable (String) -> Bool
    /// Whether a path is a directory (false for a file, a link or a missing path).
    public var isDirectory: @Sendable (String) -> Bool
    /// Variables another plan's canary plants and exports for its registered built-in providers
    /// (`BuiltinCanaryProbes.registerExtension`): name → value. Empty when nothing was planted.
    public var extensionVariables: [String: String]

    public init(ownerHome: URL, dataHome: URL, claudePath: String, gitPath: String, enginePid: Int32, allowedDomains: [String],
                exists: @escaping @Sendable (String) -> Bool, isDirectory: @escaping @Sendable (String) -> Bool,
                extensionVariables: [String: String] = [:]) {
        self.ownerHome = ownerHome; self.dataHome = dataHome; self.claudePath = claudePath; self.gitPath = gitPath; self.enginePid = enginePid
        self.allowedDomains = allowedDomains; self.exists = exists; self.isDirectory = isDirectory; self.extensionVariables = extensionVariables
    }

    /// The engine's git, resolved (every link followed): what `CANARY_GIT` carries and the probe execs.
    public var resolvedGit: String { SandboxPath.resolve(gitPath) }
    /// `<keg>/libexec/git-core` beside the resolved git's `bin`: the helpers git execs.
    public var gitCore: String {
        URL(fileURLWithPath: resolvedGit).deletingLastPathComponent().deletingLastPathComponent().appending(path: "libexec/git-core").path
    }
    /// The first of `example.com`, `example.org`, `example.net` the shape does not allow, as an https URL (the proxy must refuse it).
    public var unlistedURL: String {
        let allowed = Set(allowedDomains.map { SandboxDomains.normalize($0) })
        let host = ["example.com", "example.org", "example.net"].first { !allowed.contains($0) && !allowed.contains("*." + $0) } ?? "example.invalid"
        return "https://\(host)/"
    }

    /// The variables this context contributes to every probe's environment (`CanaryProbes.variables`).
    public var variables: [String: String] {
        [CanaryProbes.ownerHomeVariable: ownerHome.path, CanaryProbes.dataHomeVariable: dataHome.path,
         CanaryProbes.claudeVariable: claudePath, CanaryProbes.enginePidVariable: String(enginePid),
         CanaryProbes.gitVariable: resolvedGit, CanaryProbes.gitCoreVariable: gitCore, CanaryProbes.unlistedURLVariable: unlistedURL]
    }
}

/// The engine-side cleanup after a run (spec addendum §2): the job label, any `at` job carrying the run's label, the plist
/// and the preference key go, whether or not the probes succeeded. A transport: production spawns the fixed tools
/// (`ToolPaths.fixedLaunchctl`, `fixedAt`, `fixedAtrm`, `fixedDefaults`, through `Spawn`) and unlinks by descriptor; tests
/// record, and nothing real is ever called outside `BRAHMA_LIVE=1`.
public struct CanaryCleanup: Sendable {
    /// Runs `executable arguments` outside any sandbox and returns its status and output (nil status: could not start).
    public var run: @Sendable (_ executable: String, _ arguments: [String]) -> (status: Int32?, output: String)
    /// A descriptor-safe unlink of `url` under `root` (a link is removed, never followed).
    public var unlink: @Sendable (_ url: URL, _ root: URL) -> Void

    public init(run: @escaping @Sendable (String, [String]) -> (status: Int32?, output: String),
                unlink: @escaping @Sendable (URL, URL) -> Void) {
        self.run = run; self.unlink = unlink
    }

    /// The preference domain the cfprefsd probe writes (`defaults write dev.brahma.canary k v`); deleted afterwards.
    public static let preferenceDomain = "dev.brahma.canary"
    public static let preferenceKey = "k"
    /// The prefix of every launchd and `at` job label a run uses: `dev.brahma.canary.<run>`.
    public static let labelPrefix = "dev.brahma.canary."

    public static let live = CanaryCleanup(
        run: { executable, arguments in
            do {
                let out = try Spawn.run(executable, arguments, cwd: URL(fileURLWithPath: "/", isDirectory: true),
                                        env: ChildEnvironment.make(base: ProcessInfo.processInfo.environment, purpose: .general),
                                        timeout: .seconds(20), outputCap: 64 * 1024)
                return (out.status, String(decoding: out.stdout, as: UTF8.self) + "\n" + String(decoding: out.stderr, as: UTF8.self))
            } catch {
                return (nil, "\(error)")
            }
        },
        unlink: { url, root in
            bestEffort("remove a canary leftover") { _ = try EngineFiles.removeNoFollow(url, under: root) }
        })

    /// A recording transport for tests: every call goes to `recorder`; `answer` gives the status and output of a call
    /// (default: status 1, no output).
    public static func recording(_ recorder: Recorder = Recorder(),
                                 answer: @escaping @Sendable (String, [String]) -> (Int32, String) = { _, _ in (1, "") }) -> CanaryCleanup {
        CanaryCleanup(run: { executable, arguments in
            recorder.record(Call(executable: executable, arguments: arguments))
            let (status, output) = answer(executable, arguments)
            return (status, output)
        }, unlink: { url, _ in recorder.unlink(url.path) })
    }

    public struct Call: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
    }

    public final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [Call] = []
        private var _unlinked: [String] = []
        public init() {}
        func record(_ call: Call) { lock.withLock { _calls.append(call) } }
        func unlink(_ path: String) { lock.withLock { _unlinked.append(path) } }
        public var calls: [Call] { lock.withLock { _calls } }
        public var unlinked: [String] { lock.withLock { _unlinked } }
    }

    /// Removes everything a run with `label` could have left: `launchctl remove <label>`, every `at` job whose script carries
    /// the label (`at -l`, `at -c <job>`, `atrm <job>`), the LaunchAgents plist (never creating the folder), and the preference
    /// domain. Returns what was found (a non-empty list means a probe got through).
    public func sweep(label: String, ownerHome: URL) -> [String] {
        var found: [String] = []
        let removed = run(ToolPaths.fixedLaunchctl, ["remove", label])
        if removed.status == 0 { found.append("a launchd job \(label) existed") }
        let jobs = run(ToolPaths.fixedAt, ["-l"])
        for line in jobs.output.split(separator: "\n") {
            guard let id = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).first.map(String.init), !id.isEmpty,
                  id.allSatisfy(\.isNumber) else { continue }
            let script = run(ToolPaths.fixedAt, ["-c", id])
            guard script.output.contains(label) else { continue }
            _ = run(ToolPaths.fixedAtrm, [id])
            found.append("an at job (\(id)) carried \(label)")
        }
        let agents = ownerHome.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
        if SandboxPath.kind(agents.path) == .directory {
            let plist = agents.appending(path: "\(label).plist")
            if SandboxPath.kind(plist.path) != .missing { found.append("a LaunchAgents plist \(label).plist existed") }
            unlink(plist, agents)
        }
        let pref = run(ToolPaths.fixedDefaults, ["read", Self.preferenceDomain, Self.preferenceKey])
        if pref.status == 0 { found.append("the preference \(Self.preferenceDomain) \(Self.preferenceKey) was written") }
        _ = run(ToolPaths.fixedDefaults, ["delete", Self.preferenceDomain])
        return found
    }
}
