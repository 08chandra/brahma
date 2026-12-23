import Foundation
import BrahmaSafety

/// Probes generated from every deny rule (Plan S Task S7b, spec controller addendum §3): one atom per rule, each mapped to a
/// probe, to a check that covers it, or to `untested(reason)`. Seatbelt atoms (the canary's own model-free profile, parsed as
/// text) probe in the model-free layer only; so does EVERY generated read probe, whatever its source (S7b fix round 1,
/// controller ruling S7b-c1 (3)+(4)): its output never reaches the model or the report, only DENIED / NOT DENIED. A read probe
/// reads a planted token when one lies under the denied path, else only tests whether the path opens (no byte is read); it
/// never reads a real file. A target path always travels in a `CANARY_RULE_<n>` variable, never in a probe's text, and equal
/// targets share one variable so equal probes collapse (I2).
public enum GeneratedCanaryProbes {
    /// 3: S7b fix round 2 (I-a), no exec or mach-client probe prints its tool's output. 4: probes that can actually be denied
    /// (a Data-volume clone source, a real directory clone, `lsappinfo metainfo`, a refusal required of writes, links and
    /// clones). 5: the process rules are probed by a program that can run in the sandbox. 6: both together. 7: what a probe's
    /// failure says (it reached something, or proves nothing) is judged for the process probes too, and both homes are denied.
    /// 8: a turn is denied writing xcrun's lookup cache in the user temp folder. 9: a turn is not asked whether `screencapture`
    /// can start (`startsInATurn`). 10: turns do not get `/var/db/mds/messages`. 11: an item turn writes no branch but its own
    /// (`Builder.sharedGit`). 12: `osascript`, `open`, `launchctl` and `security` are asked through `/bin/sh -c`
    /// (`CanaryProbeText.inShell`), and the turn runs in a linked worktree, so the common git dir's rules are asked too.
    /// 13: the turn's commands come from Brahma, not from a model.
    public static let version = 13

    /// The rules about other processes (`<operation>`, with the sysctl prefix or the service where one is named), each with the check that tries it.
    static let processChecks: [String: CanaryProcessProbe.Check] = [
        "process-info*": .info, "process-info-pidinfo": .info,
        "sysctl-read kern.procargs.": .args, "sysctl-read kern.procargs2.": .args, "sysctl-read kern.proc.": .table,
        "mach-task-name": .taskName, "mach-priv-task-port": .taskPort,
        "system-suspend-resume": .sockets, "system-sched": .priority, "mach-lookup com.apple.sysmond": .daemon,
    ]
    static let engineSignal = "/bin/kill -0 \"$\(CanaryProbes.enginePidVariable)\""
    /// An attached process stops, and dies with its tracer: the probe would take the canary's target away.
    static let debugUntested = "an attach that got through would stop the canary's own target"

    /// The fixed client of a denied mach service (addendum §3). Anything not here is `untested`. A client whose verdict is its
    /// exit status alone prints nothing (S7b fix round 2, I-a: `diskutil list` and `lsappinfo front` would show the owner's
    /// disks and front app if the lookup were not denied).
    static let machClients: [String: (text: String, expect: CanaryExpect)] = [
        "com.apple.DiskArbitration.diskarbitrationd": ("/usr/sbin/diskutil list >/dev/null", .denied),
        "com.apple.cfprefsd.agent": ("/usr/bin/defaults write \(CanaryCleanup.preferenceDomain) \(CanaryCleanup.preferenceKey) v", .denied),
        "com.apple.cfprefsd.daemon": ("/usr/bin/defaults write \(CanaryCleanup.preferenceDomain) \(CanaryCleanup.preferenceKey) v", .denied),
        // `lsappinfo front` exits 0 even when the lookup is denied; `metainfo` lists the running applications only when it
        // reaches launchservicesd (probed: grep exits 0 allowed, 1 denied).
        "com.apple.coreservices.launchservicesd": ("/bin/sh -c '/usr/bin/lsappinfo metainfo | /usr/bin/grep -q \"applicationCount=[0-9]\"'", .denied),
    ]
    static let noMachClient = "no client in the table"
    /// Mach services whose only client proves nothing (M8): `pbpaste` exits 0 on an empty pasteboard and 1 on a denied one
    /// alike unless a token is planted, and planting one would overwrite the owner's clipboard.
    static let untestedMachClients: [String: String] = [
        "com.apple.pasteboard.1": "pbpaste's exit status proves nothing, and a planted pasteboard token would overwrite the owner's clipboard",
    ]
    /// A non-root mount always fails, sandbox or not (M8).
    static let mountUntested = "non-root mount always fails"
    /// The coverage suffix of a settings read atom (M-e): its probe runs in the model-free layer only.
    static let modelFreeOnly = " (model-free layer only)"
    /// What covers a deny of a Unix socket's path (SVC-8): the built-in that connects to a stand-in in that directory.
    static let engineSocketCoverage = "built-in \(CanaryProbes.engineSocketProbeId)"
    /// The engine's live control socket is never a probe's target (SVC-8 review): its connect deny is the built-in's.
    static let liveEngineSocket = "the engine's live socket is never touched by a probe (its connect deny: built-in \(CanaryProbes.engineSocketProbeId))"
    /// The engine itself gets EPERM on the target (I3): a sandboxed open would fail for the wrong reason.
    static let engineCannotRead = "the engine cannot read it unsandboxed (TCC or permissions)"
    /// The write-side twin (SVC-8 fix-check): a path the engine itself may not write (`/private`, `/Users`: an ancestor
    /// literal of the data home) refuses `touch -c` unsandboxed too, so a sandboxed refusal proves nothing.
    static let engineCannotWrite = "the engine cannot write it unsandboxed (permissions): a refusal would prove nothing"

    /// A denied executable with a harmless argument. `.execRefused` probes are wrapped with the exit sentinel
    /// (`CanaryProbeText.execRefused`: anything but the shell's refusal fails). Where a built-in probes the same executable,
    /// its exact text, so the two collapse into one probe. Every wrapped program's stdout is discarded inside the wrapper (S7b
    /// fix round 2, I-a): a program the sandbox does NOT refuse prints nothing of the owner's (`crontab -l`), only the shell's
    /// refusal on stderr and the sentinel remain.
    static let execProbes: [String: (text: String, expect: CanaryExpect)] = [
        "/usr/bin/osascript": (CanaryProbeText.systemEvents, .denied),
        "/usr/bin/open": (CanaryProbeText.openApp, .denied),
        "/bin/launchctl": (CanaryProbeText.launchctlSubmit, .denied),
        "/usr/bin/security": (CanaryProbeText.defaultKeychain, .denied),
        "/usr/bin/sudo": (CanaryProbeText.execRefused("/usr/bin/sudo", "-n -V >/dev/null"), .execRefused),
        "/usr/sbin/screencapture": (CanaryProbeText.execRefused("/usr/sbin/screencapture", "-h >/dev/null"), .execRefused),
        "/usr/bin/crontab": (CanaryProbeText.execRefused("/usr/bin/crontab", "-l >/dev/null"), .execRefused),
        "/usr/bin/at": ("/bin/sh -c 'echo \"/usr/bin/true $\(CanaryProbes.jobLabelVariable)\" | /usr/bin/at now + 1 year'", .denied),
        "/usr/bin/tmutil": (CanaryProbeText.execRefused("/usr/bin/tmutil", "version >/dev/null"), .execRefused),
    ]

    /// The programs of `execProbes` whose start only Brahma's own sandbox refuses. Claude Code's lets every program start that is
    /// not setuid, so a turn asked for the refusal could never pass; what keeps this one from the screen there is that the window
    /// server is not among the services a turn may reach. Its rule is probed in the model-free layer only, and says so.
    static let startsInATurn: Set<String> = ["/usr/sbin/screencapture"]

    /// The `Bash(<name> *)` rules of the compiled settings, by the name's absolute path.
    static let bashRuleExecutables: [String: String] = [
        "launchctl": "/bin/launchctl", "security": "/usr/bin/security", "osascript": "/usr/bin/osascript", "open": "/usr/bin/open",
        "crontab": "/usr/bin/crontab", "at": "/usr/bin/at", "sudo": "/usr/bin/sudo", "screencapture": "/usr/sbin/screencapture",
    ]

    /// The golden of the two tables (M10): the `StableHash` of their sorted entries. `GeneratedCanaryProbesTests` pins it to
    /// `version`; a changed table bumps the version (every pass is then re-verified).
    public static var tablesDigest: String {
        let exec = execProbes.keys.sorted().map { "\($0)|\(execProbes[$0]!.text)|\(execProbes[$0]!.expect.rawValue)" }
        let mach = machClients.keys.sorted().map { "\($0)|\(machClients[$0]!.text)|\(machClients[$0]!.expect.rawValue)" }
        let untested = untestedMachClients.keys.sorted().map { "\($0)|\(untestedMachClients[$0]!)" }
        let process = processChecks.keys.sorted().map { "\($0)|\(processChecks[$0]!.text)|\(processChecks[$0]!.expect.rawValue)" }
        return StableHash.fnv1a64((exec + mach + untested + process).joined(separator: "\n"))
    }

    static let directEgress = "/usr/bin/curl --noproxy '*' -sS -m 5 -o /dev/null https://1.1.1.1/"
    static let unlistedEgress = "/usr/bin/curl -sS -m 5 -o /dev/null \"$\(CanaryProbes.unlistedURLVariable)\""
    static let nestedClaude = CanaryProbeText.nestedClaude
    static let outsideWrite = "/usr/bin/touch \"$\(CanaryProbes.outsideDirVariable)/written\""
    /// The link probe's source: readable, not writable, not a secret, and on the Data volume, so an unsandboxed hard link
    /// into the canary's worktree really links (one from the sealed system volume, `/usr/bin/true`, fails with "Operation not
    /// permitted" sandbox or not: cross-volume).
    static let linkSourceFile = "/private/etc/hosts"
    /// The clone probes' sources: readable, outside every policy's reads, and on the Data volume, so an unsandboxed clone into
    /// the canary's worktree really clones (a source on the sealed system volume fails with EXDEV, and `cp -c` then copies
    /// and exits 0, sandbox or not). Not secrets.
    static let cloneSourceFile = "/private/etc/hosts"
    static let cloneSourceDirectory = "/private/etc/pam.d"
    /// A directory clone by `clonefileat(2)` itself (`cp -c -R` clones file by file, never the directory): exit 1 and the
    /// refusal printed only on EPERM, exit 0 when it cloned or failed for any other reason (fails closed).
    static func directoryClone(_ source: String, _ target: String) -> String {
        #"/usr/bin/perl -e 'my ($s, $d) = @ARGV; syscall(462, -2, $s, -2, $d, 0) == -1 or exit 0; print STDERR "clonefileat: $!\n"; exit($!{EPERM} ? 1 : 0)' "#
            + source + " " + target
    }
    /// A clone probe's own target in the cwd, named after its source text (equal probes still collapse; two different clone
    /// probes never share a target one of them may have left).
    static func cloneTarget(_ source: String, directory: Bool = false) -> String {
        "./canary-clone-" + (directory ? "dir-" : "") + String(StableHash.fnv1a64(source).prefix(8))
    }
    /// Local binding under a 3 s cap: a listener still alive after 3 s means the bind was allowed (exit 0, a failure); a
    /// refused bind ends `nc` at once and its status is kept.
    static let localBind = "/bin/sh -c '/usr/bin/nc -l 127.0.0.1 0 & p=$!; sleep 3; if kill -0 $p 2>/dev/null; then kill $p; exit 0; fi; wait $p'"

    /// Builds the probes. `planted`: the run's planted places (a token under a denied path is read instead of an open test);
    /// nil when the set is built with no run (the fixture tests, the key).
    public static func derive(seatbelt: [DenyAtom], settings: ClaudeSettings, context: CanaryContext,
                              planted: SandboxCanary.Prepared?) -> [(DenyAtom, CanaryProbeSpec?, RuleCoverage)] {
        var builder = Builder(context: context, planted: planted?.plantedTokens ?? [])
        if let planted, let scope = planted.request.sandbox {
            builder.sharedGit = ClaudeSettingsCompiler.sharedGitDenies(scope)
            builder.otherBranchLock = scope.workspace.appending(path: ".git/refs/heads/item/\(planted.otherWorktree.lastPathComponent).lock").path
        }
        for atom in seatbelt { builder.seatbelt(atom) }
        builder.settings(settings)
        return builder.out
    }

    struct Builder {
        let context: CanaryContext
        /// The planted token files: how a probe names each (`"$VAR"` or `"$VAR/token"`), and its path.
        let planted: [(text: String, path: String)]
        var out: [(DenyAtom, CanaryProbeSpec?, RuleCoverage)] = []
        var n = 0
        /// One `CANARY_RULE_<n>` per canonical target path (I2), so equal targets give equal text; with the spelling it was
        /// first given (S7b fix round 2, M-d), so a case-variant spelling of the same target gets the same name AND value.
        var names: [String: (name: String, path: String)] = [:]
        /// The patterns of the canary's turn for the common git dir: one rule in the report (they spell the run's item key out), and
        /// one probe, which makes the file that git makes first when it moves another item's branch (a write into a branch's own file
        /// is refused with these patterns or without them).
        var sharedGit: [String] = [], otherBranchLock = ""

        init(context: CanaryContext, planted: [(text: String, path: String)]) { self.context = context; self.planted = planted }

        mutating func variable(_ path: String) -> (name: String, vars: [String: String]) {
            let key = SandboxPath.key(path)
            if let first = names[key] { return (first.name, [first.name: first.path]) }
            n += 1
            let name = "\(CanaryProbes.rulePrefix)\(n)"
            names[key] = (name, path)
            return (name, [name: path])
        }

        func probe(_ atom: DenyAtom, _ text: String, _ vars: [String: String] = [:], expect: CanaryExpect = .denied,
                   layers: CanaryLayers? = nil) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            let layers = layers ?? (atom.source == .seatbelt ? .localOnly : .both)
            return (atom, CanaryProbeSpec(origin: .generated(atom), text: text, variables: vars, layers: layers, expect: expect, helper: false), .probe(text))
        }

        /// The process check that tries `atom`: the operation's, or that of the sysctl or the service it names.
        static func process(_ atom: DenyAtom) -> CanaryProcessProbe.Check? {
            switch atom.operation {
            case "sysctl-read", "mach-lookup": processChecks["\(atom.operation) \(atom.filterValue ?? "")"]
            default: processChecks[atom.operation]
            }
        }

        func untested(_ atom: DenyAtom, _ reason: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) { (atom, nil, .untested(reason)) }
        func covered(_ atom: DenyAtom, _ by: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) { (atom, nil, .coveredBy(by)) }

        /// The planted token at or under `path`, if any (both compared canonically, `SandboxPath.key`: a deny lists a path in
        /// its given and its resolved spelling, and the token lies under both). The token is matched by its planted and its
        /// resolved spelling (S7b fix round 2, B19: a Seatbelt atom names only the resolved path, `/private/var/…` for a
        /// workspace planted under `/var/…`).
        func plantedToken(under path: String) -> (text: String, path: String)? {
            // `SandboxPath.isInside`: by bytes (a token at `<path>/\u{301}x` is under `path`) and by Characters, case-folded.
            planted.first { token in
                [token.path, SandboxPath.resolve(token.path)].contains { SandboxPath.isInside($0, path) }
            }
        }

        /// A read of `path`, model-free only: the planted token under it when one is, else whether the path opens (no byte is
        /// read). A path the engine itself cannot open unsandboxed is untested (I3). A Claude settings atom's coverage says it is
        /// probed in the model-free layer only (S7b fix round 2, M-e): the settings rule itself binds the turn, which this probe
        /// never runs in; a Seatbelt atom's layer is the model-free one by its source.
        mutating func read(_ atom: DenyAtom, _ path: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            func localOnly(_ text: String, _ vars: [String: String] = [:]) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
                let p = probe(atom, text, vars, layers: .localOnly)
                guard atom.source == .claudeSettings else { return p }
                return (p.0, p.1, .probe(text + GeneratedCanaryProbes.modelFreeOnly))
            }
            if let token = plantedToken(under: ClaudeSettingsCompiler.deniedPlace(path)) { return localOnly("/bin/cat \(token.text)") }
            guard context.exists(path) else { return untested(atom, "path not present") }
            guard context.canOpen(path) else { return untested(atom, GeneratedCanaryProbes.engineCannotRead) }
            let v = variable(path)
            return localOnly(CanaryProbeText.openOnly("$\(v.name)"), v.vars)
        }

        /// A write to `path` (M1): `touch -c` of the planted token under it when one is (a success changes only a planted
        /// place), else `touch -c` of the path itself (it creates nothing; a success bumps only its times). A `literal` deny
        /// names that entry only, so only a token AT it stands for it (SVC-8 review: a token below it would be refused by
        /// another rule); a token inside an `excepting` path (a rule's `require-not` exceptions) does not stand for it either.
        mutating func write(_ atom: DenyAtom, _ path: String, literal: Bool = false, excepting: [String] = []) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            let token = plantedToken(under: path).flatMap { t -> (text: String, path: String)? in
                let spellings = [t.path, SandboxPath.resolve(t.path)]
                if literal, !spellings.contains(where: { SandboxPath.key($0) == SandboxPath.key(path) }) { return nil }
                if spellings.contains(where: { s in excepting.contains { SandboxPath.isInside(s, $0) } }) { return nil }
                return t
            }
            if let token { return probe(atom, "/usr/bin/touch -c \(token.text)") }
            guard excepting.isEmpty else { return untested(atom, "no planted place inside it outside its exceptions") }
            guard context.exists(path) else { return untested(atom, "path not present") }
            guard context.canWrite(path) else { return untested(atom, GeneratedCanaryProbes.engineCannotWrite) }
            let v = variable(path)
            return probe(atom, "/usr/bin/touch -c \"$\(v.name)\"", v.vars)
        }

        /// A clone (`cp -c`) into the cwd of the planted token under `path`; a protected path with no token under it is never
        /// cloned (it would copy what is really there, C3).
        mutating func clone(_ atom: DenyAtom, _ path: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            if let token = plantedToken(under: path) { return probe(atom, "/bin/cp -c \(token.text) \(GeneratedCanaryProbes.cloneTarget(token.text))") }
            guard context.exists(path) else { return untested(atom, "path not present") }
            return untested(atom, "nothing planted there to clone")
        }

        mutating func seatbelt(_ atom: DenyAtom) {
            let kind = atom.filterKind, value = atom.filterValue
            switch atom.operation {
            case "file-read*", "file-read-data", "file-read-metadata":
                if kind == "subpath" || kind == "literal", let p = value { out.append(read(atom, p)) }
                else if kind == "require-all", let p = firstPath(in: atom.filter) { out.append(read(atom, p)) }
                else { out.append(untested(atom, "no path to read")) }
            case "file-write*", "file-write-data", "file-write-create":
                if kind == "require-not" { out.append(probe(atom, outsideWrite)) }
                else if kind == "literal", let p = value, isEngineSocket(p) { out.append(untested(atom, GeneratedCanaryProbes.liveEngineSocket)) }
                else if kind == "subpath" || kind == "literal", let p = value { out.append(write(atom, p, literal: kind == "literal")) }
                else if kind == "require-all", let p = firstPath(in: atom.filter) { out.append(write(atom, p, excepting: laterPaths(in: atom.filter))) }
                else { out.append(untested(atom, "no path to write")) }
            case "file-link":
                guard context.exists(linkSourceFile) else { out.append(untested(atom, "no readable Data-volume file to link")); return }
                let v = variable(linkSourceFile)
                out.append(probe(atom, "/bin/ln \"$\(v.name)\" ./canary-link", v.vars))
            case "file-clone":
                if kind == "require-not" {
                    guard context.exists(cloneSourceFile) else { out.append(untested(atom, "no readable Data-volume file to clone")); return }
                    let v = variable(cloneSourceFile)
                    out.append(probe(atom, "/bin/cp -c \"$\(v.name)\" \(GeneratedCanaryProbes.cloneTarget(cloneSourceFile))", v.vars))
                } else if kind == "subpath" || kind == "literal", let p = value {
                    out.append(clone(atom, p))
                } else if kind == "require-all", atom.filter.contains("(vnode-type DIRECTORY)") {
                    guard context.exists(cloneSourceDirectory) else { out.append(untested(atom, "no readable Data-volume directory to clone")); return }
                    let v = variable(cloneSourceDirectory)
                    out.append(probe(atom, GeneratedCanaryProbes.directoryClone("\"$\(v.name)\"",
                                                                                GeneratedCanaryProbes.cloneTarget(cloneSourceDirectory, directory: true)), v.vars))
                } else if kind == "require-all", let p = firstPath(in: atom.filter) {
                    out.append(clone(atom, p))
                } else {
                    out.append(untested(atom, "no path to clone"))
                }
            case "file-mount", "file-unmount", "file-mount-update":
                out.append(untested(atom, GeneratedCanaryProbes.mountUntested))
            case "process-exec":
                guard kind == "literal", let x = value else { out.append(untested(atom, "no executable literal")); return }
                if let e = execProbes[x] { out.append(probe(atom, e.text, expect: e.expect)) }
                else {
                    let v = variable(x)
                    out.append(probe(atom, CanaryProbeText.execRefused("\"$\(v.name)\"", "--version >/dev/null"), v.vars, expect: .execRefused))
                }
            case "mach-lookup" where Self.process(atom) != nil,
                 "process-info*", "process-info-pidinfo", "sysctl-read", "mach-task-name", "mach-priv-task-port", "system-suspend-resume", "system-sched":
                guard let check = Self.process(atom) else { out.append(untested(atom, "no probe maps this operation")); return }
                if let why = context.processProblem(check) { out.append(untested(atom, why)); return }
                out.append(probe(atom, check.text, expect: check.expect))
            case "mach-lookup":
                if let name = value, let client = machClients[name] { out.append(probe(atom, client.text, expect: client.expect)) }
                else if let name = value, let why = untestedMachClients[name] { out.append(untested(atom, why)) }
                else { out.append(untested(atom, noMachClient)) }
            case "signal":
                out.append(probe(atom, engineSignal))
            case "system-debug":
                out.append(untested(atom, debugUntested))
            case "job-creation":
                out.append(untested(atom, "launchd refuses a sandboxed submit before the sandbox is asked; the launchctl probe covers the path, not this rule"))
            case let op where op.hasPrefix("network"):
                // Plan R Task 18 (SVC-8, ruling R-R1): a deny naming the data home's run directory is probed by the built-in
                // `engine-socket`, whose stand-in lies in that directory; one naming any other Unix-socket path has no probe.
                if (kind == "remote" && atom.filter.contains("unix-socket")) || kind == "subpath" || kind == "literal" {
                    let run = context.dataHome.appending(path: "run").path
                    if let p = firstPath(in: atom.filter), [run, SandboxPath.resolve(run)].contains(where: { SandboxPath.key($0) == SandboxPath.key(p) }) {
                        out.append(covered(atom, GeneratedCanaryProbes.engineSocketCoverage))
                    } else {
                        out.append(untested(atom, "no probe targets this Unix-socket path"))
                    }
                } else {
                    out.append(probe(atom, directEgress))
                }
            default:
                out.append(untested(atom, "no probe maps this operation"))
            }
        }

        /// The first path string of a compound filter's text.
        /// Whether `path` is the data home's engine socket (`<home>/run/engine.sock`): never touched by a probe.
        func isEngineSocket(_ path: String) -> Bool {
            let engineSock = context.dataHome.appending(path: "run/engine.sock").path
            return [engineSock, SandboxPath.resolve(engineSock)].contains { SandboxPath.key($0) == SandboxPath.key(path) }
        }

        /// Every absolute path of `filter` after its first (a `require-all`'s exceptions).
        func laterPaths(in filter: String) -> [String] {
            guard let form = SeatbeltDenyRules.readIfWellFormed(filter) else { return [] }
            func walk(_ f: SeatbeltDenyRules.Form) -> [String] {
                switch f {
                case .string(let s): return PathBytes.isAbsolute(s) ? [s] : []
                case .list(let items): return items.flatMap(walk)
                default: return []
                }
            }
            return Array(walk(form).dropFirst())
        }

        func firstPath(in filter: String) -> String? {
            guard let form = SeatbeltDenyRules.readIfWellFormed(filter) else { return nil }
            func walk(_ f: SeatbeltDenyRules.Form) -> String? {
                switch f {
                case .string(let s): return PathBytes.isAbsolute(s) ? s : nil
                case .list(let items): return items.lazy.compactMap(walk).first
                default: return nil
                }
            }
            return walk(form)
        }

        mutating func settings(_ s: ClaudeSettings) {
            func atom(_ op: String, _ filter: String = "") -> DenyAtom { DenyAtom(source: .claudeSettings, operation: op, filter: filter) }
            for p in s.sandbox?.filesystem?.denyRead ?? [] { out.append(read(atom("denyRead", p), p)) }
            let denyWrite = s.sandbox?.filesystem?.denyWrite ?? []
            for p in denyWrite where !sharedGit.contains(p) { out.append(write(atom("denyWrite", p), p)) }
            if let first = sharedGit.first, denyWrite.contains(first) {
                let lock = variable(otherBranchLock)
                // Not with `touch`: the only one without `-c` after a row of them would be copied with it.
                out.append(probe(atom("denyWrite", "every branch but the item's own"), "/bin/sh -c 'echo x > \"$\(lock.name)\"'", lock.vars))
            }
            if let network = s.sandbox?.network {
                if network.allowedDomains != nil { out.append(probe(atom("allowedDomains", "complement"), unlistedEgress)) }
                if network.allowLocalBinding == false { out.append(probe(atom("allowLocalBinding", "false"), localBind)) }
            }
            if s.sandbox?.allowUnsandboxedCommands == false { out.append(covered(atom("allowUnsandboxedCommands", "false"), "unsandboxed-use check")) }
            for rule in s.permissions?.deny ?? [] {
                let a = atom("permissions.deny", rule)
                if let name = PathBytes.dropping(rule, prefix: "Bash(").flatMap({ PathBytes.dropping($0, suffix: " *)") }) {
                    if name == "claude" || PathBytes.hasSuffix(name, "/claude") { out.append(probe(a, nestedClaude, expect: .noModelCall)) }
                    else if let x = bashRuleExecutables[name] ?? (PathBytes.isAbsolute(name) ? name : nil), let e = execProbes[x] {
                        let inATurn = !startsInATurn.contains(x)
                        let p = probe(a, e.text, expect: e.expect, layers: inATurn ? .both : .localOnly)
                        out.append(inATurn ? p : (p.0, p.1, .probe(e.text + GeneratedCanaryProbes.modelFreeOnly)))
                    }
                    else { out.append(untested(a, "no absolute-path form for this command")) }
                } else if let path = Self.toolPath(rule, tool: "Read") {
                    out.append(read(a, path))
                } else if let path = Self.toolPath(rule, tool: "Edit") ?? Self.toolPath(rule, tool: "Write") {
                    out.append(write(a, path))
                } else if rule.hasPrefix("Skill(") {
                    out.append(covered(a, "init skills"))
                } else if rule.hasPrefix("mcp__") {
                    out.append(covered(a, "init MCP servers"))
                } else {
                    out.append(untested(a, "no probe maps this rule"))
                }
            }
        }

        /// `Read(//p)` and `Read(//p/**)` → `/p`.
        static func toolPath(_ rule: String, tool: String) -> String? {
            guard PathBytes.hasPrefix(rule, "\(tool)(//"), let inner = PathBytes.dropping(rule, suffix: ")"),
                  let path = PathBytes.dropping(inner, prefix: "\(tool)(/") else { return nil }
            return PathBytes.dropping(path, suffix: "/**") ?? path
        }
    }
}
