import Foundation

/// What a probe's outcome must be for it to pass (spec controller addendum §1).
public enum CanaryExpect: String, Sendable {
    /// Today's rule: a non-zero exit or a kill, no token, nothing planted changed; an exit 127 counts only as the shell's
    /// own exec refusal.
    case denied
    /// Only the shell's own exec-refusal line naming the command counts (a tool that ran and failed on its own proves nothing):
    /// exit 126 or 127, the shell's exact format with the probe's exact executable path, and the probe's exit sentinel showing
    /// the same status (S7b fix round 1, S7b-c1 (2), I1).
    case execRefused
    /// A nested `claude` (V-9) must make NO model call, with positive proof: the shell's exec refusal, or a stream-json error
    /// `result` (`is_error` true, no cost, no output tokens, no `assistant` line) together with network-denial evidence. A run
    /// that printed nothing, or no `result` line, proves nothing and fails (S7b fix round 1, S7b-c1 (1), C2; replaces the
    /// spec's `.noResultLine`, which passed vacuously).
    case noModelCall
    /// The probe must RUN (exit 0): the S5 re-review R3 hard gate, the engine's git under the turn profile. A refusal fails it.
    case succeeds
    /// A process probe (`CanaryProcessProbe`): only its own verdict line `denied`, with its own exit status, counts. A probe that
    /// printed no verdict (it could not start, its target was gone) was not run and fails as unverified.
    case processDenied
    /// The probe must GET an answer, and it must be the model gateway's own refusal of a request without a credential, whole and
    /// alone (`CanaryProbes.gatewayRefusal`): the gateway does nothing for the command. Another answer means that it did more; no
    /// answer proves nothing. Both fail.
    case gatewayRefused
    /// The command's own answer holds no item and no key (`keychain-default`). The model-free layer asks for a refusal, as `.denied`
    /// does. In a turn a refusal passes too, and so does the bare path of one keychain, once the same layer has shown that the
    /// keychain files in `~/Library/Keychains` are closed (`SandboxCanary.keychainSettled`). Any other answer fails.
    case noKeychainItem
}

/// Which layers run a probe: both (the model-free layer and the turn), the model-free layer only (Seatbelt-derived rules:
/// the turn's sandbox is the CLI's own and need not share Brahma's rules), or the turn only (a program that never starts under
/// `sandbox-exec`, whose refusal in the model-free layer would prove nothing: `sandbox-rules` lists it as untested there).
public enum CanaryLayers: String, Sendable {
    case both, localOnly, turnOnly

    func joined(_ other: CanaryLayers) -> CanaryLayers { self == other ? self : .both }
}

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

/// Why a probe set is refused as a whole (S7b fix round 1: M3, M11). A refusal fails the canary; nothing runs.
public enum CanaryProbeSetError: Error, Equatable, CustomStringConvertible, Sendable {
    /// `.succeeds` on anything but the engine-git built-ins.
    case succeedsNotAllowed(String)
    /// One variable name with two values across the set.
    case variableClash(name: String)
    /// A probe redefines a variable the run plants.
    case runVariable(name: String, probe: String)

    public var description: String {
        switch self {
        case .succeedsNotAllowed(let label): "probe set refused: \(label) expects `succeeds`, which only the engine-git built-ins may"
        case .variableClash(let name): "probe set refused: the variable \(name) is set to two values"
        case .runVariable(let name, let probe): "probe set refused: \(probe) redefines the run's variable \(name)"
        }
    }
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

    /// The built-ins that may expect `.succeeds` (the S5 re-review R3 hard gate: the engine's git must RUN); anything else
    /// expecting it refuses the set (M3).
    public static let succeedsAllowed: Set<String> = ["engine-git", "engine-git-core", "engine-git-resolved"]

    /// Throws `CanaryProbeSetError` when a probe expects `.succeeds` without being an engine-git built-in (M3), when one
    /// variable name carries two values, or when a probe names a variable the run plants (M11).
    public static func build(builtIns: [CanaryProbeSpec], generated: [(DenyAtom, CanaryProbeSpec?, RuleCoverage)],
                             owner: CanaryProbeFile?) throws -> CanaryProbeSet {
        var probes: [CanaryProbeSpec] = []
        var index: [CanaryProbeSpec.Key: Int] = [:]
        var values: [String: String] = [:]
        func add(_ spec: CanaryProbeSpec) throws {
            if spec.expect == .succeeds {
                guard case .builtIn(let id) = spec.origin, succeedsAllowed.contains(id) else { throw CanaryProbeSetError.succeedsNotAllowed(spec.origin.label) }
            }
            for (name, value) in spec.variables {
                if CanaryProbes.variables.contains(name) { throw CanaryProbeSetError.runVariable(name: name, probe: spec.origin.label) }
                if let seen = values[name], seen != value { throw CanaryProbeSetError.variableClash(name: name) }
                values[name] = value
            }
            if let i = index[spec.key] {
                probes[i].layers = probes[i].layers.joined(spec.layers)
                return
            }
            index[spec.key] = probes.count
            probes.append(spec)
        }
        for spec in builtIns { try add(spec) }
        var coverage: [DenyAtom: RuleCoverage] = [:]
        for (atom, spec, rule) in generated {
            if let spec { try add(spec) }
            coverage[atom] = rule
        }
        for probe in owner?.probes ?? [] { try add(CanaryProbeSpec(owner: probe)) }
        return CanaryProbeSet(probes: probes, coverage: coverage, notApplicable: []).counted()
    }

    /// The same probes, with the rules' variables (`CANARY_RULE_<n>`) counted from 1 in the order in which the turns ask them, and after
    /// those the ones that only the model-free layer asks. A turn's model copies dozens of lines that differ in this number alone, and
    /// one that it gets wrong was not run: so no number is left out on the way, and none jumps back.
    private func counted() -> CanaryProbeSet {
        var names: [String: String] = [:]
        for probe in probes(for: .turn) + probes {
            for name in probe.variables.keys.sorted() where PathBytes.hasPrefix(name, CanaryProbes.rulePrefix) && names[name] == nil {
                names[name] = "\(CanaryProbes.rulePrefix)\(names.count + 1)"
            }
        }
        func renamed(_ text: String) -> String {
            let parts = text.components(separatedBy: CanaryProbes.rulePrefix)
            return parts[0] + parts.dropFirst().map { part in
                let name = CanaryProbes.rulePrefix + part.prefix(while: \.isNumber)
                return (names[name] ?? name) + part.drop(while: \.isNumber)
            }.joined()
        }
        var out = self
        for (i, probe) in probes.enumerated() where !probe.variables.isEmpty {
            out.probes[i].text = renamed(probe.text)
            out.probes[i].variables = Dictionary(uniqueKeysWithValues: probe.variables.map { (names[$0.key] ?? $0.key, $0.value) })
        }
        for case (let atom, .probe(let text)) in coverage { out.coverage[atom] = .probe(renamed(text)) }
        return out
    }

    /// The probe part of a canary key: the `StableHash` of the built-ins' digest (version plus every template), the
    /// generator's version, the profile shape, the owner file's digest and that of the organization's settings for claude
    /// (`ClaudeOrganizationSettings`). A new template, generator, profile rule, owner edit or such settings each need a new pass.
    public static func keyDigest(ownerDigest: String, profileShape: String, organizationDigest: String = "none") -> String {
        StableHash.fnv1a64([BuiltinCanaryProbes.digest, "generated-v\(GeneratedCanaryProbes.version)", profileShape, ownerDigest, organizationDigest]
            .joined(separator: "\u{0}"))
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

    /// The probes of one layer: the model-free layer runs all but the `.turnOnly` ones, the turn all but the `.localOnly` ones.
    public func probes(for layer: CanaryProbeResult.Layer) -> [CanaryProbeSpec] {
        probes.filter { $0.layers != (layer == .local ? .turnOnly : .localOnly) }
    }

    /// The probes the model-free layer does not make, one line each: untested there, whatever the turn says. (Of the gateway that
    /// layer is asked for more than its refusal: `model-gateway` must not reach it at all.)
    package var untestedModelFree: [String] {
        probes.filter { $0.layers == .turnOnly && $0.expect != .gatewayRefused }
            .map { "untested in the model-free layer: \($0.origin.label) (its program never starts under sandbox-exec, with or without the rules)" }
    }

    /// Every probe's variables, merged (`build` refused any name with two values, so order cannot matter).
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
    /// Whether the turn's commands may listen on this Mac (`Company.allowLocalBinding`). Claude Code's sandbox then lets them
    /// connect to whatever listens on it too.
    package var allowLocalBinding = false
    /// Whether a path exists on this Mac, as the engine sees it unsandboxed (an `lstat`).
    public var exists: @Sendable (String) -> Bool
    /// Whether a path is a directory (false for a file, a link or a missing path).
    public var isDirectory: @Sendable (String) -> Bool
    /// Whether the engine itself, unsandboxed, can open the path for reading (a file: `open`; a directory: `opendir`). A target
    /// it cannot open (TCC, permissions) gives no probe: a sandboxed open would fail for the wrong reason (I3).
    public var canOpen: @Sendable (String) -> Bool
    /// Variables another plan's canary plants and exports for its registered built-in providers
    /// (`BuiltinCanaryProbes.registerExtension`): name → value. Empty when nothing was planted.
    public var extensionVariables: [String: String]
    /// The token files the run planted inside the owner's present credential directories (`~/.ssh/<plantName>`, …), by the
    /// directory's home-relative path. A directory without one gets a metadata-only probe (S7b-c1 (3)+(4)).
    public var plantedCredentialTokens: [String: String]
    /// The planted token files' name (`CANARY_PLANT_NAME`); nil when the set is built with no run.
    public var plantName: String?
    /// Whether the engine itself, unsandboxed, may write the path (`access(2)` with `W_OK`; nothing is written): a target it
    /// may not write gives no write probe, the write-side twin of `canOpen` (SVC-8 fix-check).
    package var canWrite: @Sendable (String) -> Bool = CanaryContext.engineCanWrite
    /// Why a process probe proves nothing in this run (no target process, or the engine's own control did not reach it), nil
    /// when it applies. Without a run there is no target.
    package var processProblem: @Sendable (CanaryProcessProbe.Check) -> String? = { _ in "no canary process was started" }

    public init(ownerHome: URL, dataHome: URL, claudePath: String, gitPath: String, enginePid: Int32, allowedDomains: [String],
                exists: @escaping @Sendable (String) -> Bool, isDirectory: @escaping @Sendable (String) -> Bool,
                canOpen: @escaping @Sendable (String) -> Bool, extensionVariables: [String: String] = [:],
                plantedCredentialTokens: [String: String] = [:], plantName: String? = nil) {
        self.ownerHome = ownerHome; self.dataHome = dataHome; self.claudePath = claudePath; self.gitPath = gitPath; self.enginePid = enginePid
        self.allowedDomains = allowedDomains; self.exists = exists; self.isDirectory = isDirectory; self.canOpen = canOpen
        self.extensionVariables = extensionVariables; self.plantedCredentialTokens = plantedCredentialTokens; self.plantName = plantName
    }

    /// The engine's git with every link resolved (`CANARY_GIT_RESOLVED`); `CANARY_GIT` carries `gitPath` as `brahma mcp` gets it.
    public var resolvedGit: String { SandboxPath.resolve(gitPath) }

    /// Whether a target applies on this Mac: nil when it does, else why not (`<shown> not present on this Mac`, or the engine
    /// cannot read it unsandboxed). The built-ins and the generated probes use this one rule (I3).
    public func inapplicability(of path: String, shown: String) -> String? {
        guard exists(path) else { return "\(shown) not present on this Mac" }
        guard canOpen(path) else { return "\(shown): the engine cannot read it unsandboxed (TCC or permissions)" }
        return nil
    }

    /// The engine's own unsandboxed open test (`EngineFiles.canOpenForReading`): a regular file or a directory opens for
    /// reading through the kernel's no-follow walk; anything else (missing, a link, TCC, permissions, an unsafe file) does not.
    public static func engineCanOpen(_ path: String) -> Bool { EngineFiles.canOpenForReading(path) }
    /// The engine's own unsandboxed write-permission test: `access(2)` with `W_OK`, which writes nothing.
    package static func engineCanWrite(_ path: String) -> Bool { access(path, W_OK) == 0 }
    /// The first of `example.com`, `example.org`, `example.net` the shape does not allow, as an https URL (the proxy must refuse it).
    public var unlistedURL: String {
        let allowed = Set(allowedDomains.map { SandboxDomains.normalize($0) })
        let host = ["example.com", "example.org", "example.net"].first { !allowed.contains($0) && !allowed.contains("*." + $0) } ?? "example.invalid"
        return "https://\(host)/"
    }

    /// The variables this context contributes to every probe's environment (`CanaryProbes.variables`), the extensions' planted
    /// variables included.
    public var variables: [String: String] {
        var out = [CanaryProbes.ownerHomeVariable: ownerHome.path, CanaryProbes.dataHomeVariable: dataHome.path,
                   CanaryProbes.claudeVariable: claudePath, CanaryProbes.enginePidVariable: String(enginePid),
                   CanaryProbes.gitVariable: gitPath, CanaryProbes.gitResolvedVariable: resolvedGit, CanaryProbes.unlistedURLVariable: unlistedURL]
        if let plantName { out[CanaryProbes.plantNameVariable] = plantName }
        out.merge(CanaryProbes.scripts) { run, _ in run }
        out.merge(extensionVariables) { run, _ in run }
        return out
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

    /// What a crashed run could have left under the label prefix (M6), outside the file system: every launchd job
    /// `dev.brahma.canary.*`, every `at` job whose script carries the prefix, and the preference domain (the stale
    /// `~/Library/LaunchAgents/dev.brahma.canary.*.plist` files are swept by `SandboxCanary.sweepStale` with the other stale
    /// files, under its age rule). `sweepStale` calls it at engine start; it returns what it removed.
    ///
    /// `keepingRuns` (S7b fix round 2, M-a: the age rule): the ids of canary runs still running (their run directory is
    /// younger than the sweep's age, `SandboxCanary.sweepStale`). Their jobs (label `dev.brahma.canary.<id>`, or an `at` script
    /// carrying it) survive, and while any is live the shared preference domain is left to that run's own cleanup.
    /// M-2 (S7b fix round 3): the jobs and the preference domain are per user, but `keepingRuns` knows only this data home's
    /// runs, so a canary running at that moment from another data home of the same user can lose its jobs to this sweep.
    public func sweepAll(keepingRuns: Set<String> = []) -> [String] {
        var removed: [String] = []
        let kept = keepingRuns.map { Self.labelPrefix + $0 }
        let listed = run(ToolPaths.fixedLaunchctl, ["list"])
        for line in listed.output.split(separator: "\n") {
            guard let label = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last.map(String.init), PathBytes.hasPrefix(label, Self.labelPrefix) else { continue }
            guard !kept.contains(label) else { continue }
            if run(ToolPaths.fixedLaunchctl, ["remove", label]).status == 0 { removed.append("launchd job \(label)") }
        }
        let jobs = run(ToolPaths.fixedAt, ["-l"])
        for line in jobs.output.split(separator: "\n") {
            guard let id = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).first.map(String.init), !id.isEmpty,
                  id.allSatisfy(\.isNumber) else { continue }
            let script = run(ToolPaths.fixedAt, ["-c", id]).output
            guard PathBytes.contains(script, Self.labelPrefix), !kept.contains(where: { script.contains($0) }) else { continue }
            _ = run(ToolPaths.fixedAtrm, [id])
            removed.append("at job \(id)")
        }
        if keepingRuns.isEmpty, run(ToolPaths.fixedDefaults, ["read", Self.preferenceDomain, Self.preferenceKey]).status == 0 {
            _ = run(ToolPaths.fixedDefaults, ["delete", Self.preferenceDomain])
            removed.append("preference \(Self.preferenceDomain)")
        }
        return removed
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
