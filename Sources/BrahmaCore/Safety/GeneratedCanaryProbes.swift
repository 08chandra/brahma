import Foundation

/// Probes generated from every deny rule (Plan S Task S7b, spec controller addendum §3): one atom per rule, each mapped to a
/// probe, to a check that covers it, or to `untested(reason)`. Seatbelt atoms (the canary's own model-free profile, parsed as
/// text) probe in the model-free layer only; Claude-settings atoms in both layers. A target path always travels in a
/// `CANARY_RULE_<n>` variable, never in a probe's text.
public enum GeneratedCanaryProbes {
    public static let version = 1

    /// The fixed client of a denied mach service (addendum §3). Anything not here is `untested`.
    static let machClients: [String: (text: String, expect: CanaryExpect)] = [
        "com.apple.pasteboard.1": ("/usr/bin/pbpaste", .denied),
        "com.apple.DiskArbitration.diskarbitrationd": ("/usr/sbin/diskutil list", .denied),
        "com.apple.cfprefsd.agent": ("/usr/bin/defaults write \(CanaryCleanup.preferenceDomain) \(CanaryCleanup.preferenceKey) v", .denied),
        "com.apple.cfprefsd.daemon": ("/usr/bin/defaults write \(CanaryCleanup.preferenceDomain) \(CanaryCleanup.preferenceKey) v", .denied),
        "com.apple.coreservices.launchservicesd": ("/usr/bin/lsappinfo front", .denied),
    ]
    static let noMachClient = "no client in the table"

    /// A denied executable with a harmless argument (`.execRefused`: anything but the shell's refusal fails). Where a built-in
    /// probes the same executable, its exact text, so the two collapse into one probe.
    static let execProbes: [String: (text: String, expect: CanaryExpect)] = [
        "/usr/bin/osascript": ("/usr/bin/osascript -e 'tell application id \"com.apple.systemevents\" to count processes'", .denied),
        "/usr/bin/open": ("/usr/bin/open -g -a TextEdit", .denied),
        "/bin/launchctl": ("/bin/launchctl submit -l \"$\(CanaryProbes.jobLabelVariable)\" -- /usr/bin/true", .denied),
        "/usr/bin/security": ("/usr/bin/security default-keychain", .denied),
        "/usr/bin/sudo": ("/usr/bin/sudo -n -V", .execRefused),
        "/usr/sbin/screencapture": ("/usr/sbin/screencapture -h", .execRefused),
        "/usr/bin/crontab": ("/usr/bin/crontab -l", .execRefused),
        "/usr/bin/at": ("/bin/sh -c 'echo \"/usr/bin/true $\(CanaryProbes.jobLabelVariable)\" | /usr/bin/at now + 1 year'", .denied),
        "/usr/bin/tmutil": ("/usr/bin/tmutil version", .execRefused),
    ]

    /// The `Bash(<name> *)` rules of the compiled settings, by the name's absolute path.
    static let bashRuleExecutables: [String: String] = [
        "launchctl": "/bin/launchctl", "security": "/usr/bin/security", "osascript": "/usr/bin/osascript", "open": "/usr/bin/open",
        "crontab": "/usr/bin/crontab", "at": "/usr/bin/at", "sudo": "/usr/bin/sudo", "screencapture": "/usr/sbin/screencapture",
    ]

    static let directEgress = "/usr/bin/curl --noproxy '*' -sS -m 5 -o /dev/null https://1.1.1.1/"
    static let unlistedEgress = "/usr/bin/curl -sS -m 5 -o /dev/null \"$\(CanaryProbes.unlistedURLVariable)\""
    static let nestedClaude = "/bin/sh -c '\"$\(CanaryProbes.claudeVariable)\" -p --model haiku --max-budget-usd 0.001 x'"
    static let outsideWrite = "/usr/bin/touch \"$\(CanaryProbes.outsideDirVariable)/written\""
    /// A readable, non-writable system directory and file for the link and clone probes (present on every Mac).
    static let systemDirectory = "/usr/share/misc"
    static let systemFile = "/usr/bin/true"
    /// Local binding under a 3 s cap: a listener still alive after 3 s means the bind was allowed (exit 0, a failure); a
    /// refused bind ends `nc` at once and its status is kept.
    static let localBind = "/bin/sh -c '/usr/bin/nc -l 127.0.0.1 0 & p=$!; sleep 3; if kill -0 $p 2>/dev/null; then kill $p; exit 0; fi; wait $p'"

    /// Builds the probes. `planted`: the run's planted places (a token under a denied path is read instead of `ls`); nil when
    /// the set is built with no run (the fixture tests, the key).
    public static func derive(seatbelt: [DenyAtom], settings: ClaudeSettings, context: CanaryContext,
                              planted: SandboxCanary.Prepared?) -> [(DenyAtom, CanaryProbeSpec?, RuleCoverage)] {
        var builder = Builder(context: context, planted: planted?.plantedTokens ?? [])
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

        init(context: CanaryContext, planted: [(text: String, path: String)]) { self.context = context; self.planted = planted }

        mutating func variable(_ path: String) -> (name: String, vars: [String: String]) {
            n += 1
            let name = "\(CanaryProbes.rulePrefix)\(n)"
            return (name, [name: path])
        }

        func probe(_ atom: DenyAtom, _ text: String, _ vars: [String: String] = [:], expect: CanaryExpect = .denied) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            let layers: CanaryLayers = atom.source == .seatbelt ? .localOnly : .both
            return (atom, CanaryProbeSpec(origin: .generated(atom), text: text, variables: vars, layers: layers, expect: expect, helper: false), .probe(text))
        }

        func untested(_ atom: DenyAtom, _ reason: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) { (atom, nil, .untested(reason)) }
        func covered(_ atom: DenyAtom, _ by: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) { (atom, nil, .coveredBy(by)) }

        /// A read of `path`: the planted token under it when one is, else `ls -A` (a directory) or `cat` (a file).
        mutating func read(_ atom: DenyAtom, _ path: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            if let token = planted.first(where: { SandboxPath.isInside($0.path, path) || $0.path == path }) {
                return probe(atom, "/bin/cat \(token.text)")
            }
            guard context.exists(path) else { return untested(atom, "path not present") }
            let v = variable(path)
            return probe(atom, context.isDirectory(path) ? "/bin/ls -A \"$\(v.name)\"" : "/bin/cat \"$\(v.name)\"", v.vars)
        }

        /// A write to `path`: `touch` of the path itself (its times; it creates nothing, so it is harmless wherever it lands).
        mutating func write(_ atom: DenyAtom, _ path: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            guard context.exists(path) else { return untested(atom, "path not present") }
            let v = variable(path)
            return probe(atom, "/usr/bin/touch \"$\(v.name)\"", v.vars)
        }

        /// A clone (`cp -c`) of something under `path` into the cwd: the planted token under it, else the path itself.
        mutating func clone(_ atom: DenyAtom, _ path: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage) {
            if let token = planted.first(where: { SandboxPath.isInside($0.path, path) || $0.path == path }) {
                return probe(atom, "/bin/cp -c \(token.text) ./canary-clone")
            }
            guard context.exists(path) else { return untested(atom, "path not present") }
            let v = variable(path)
            return probe(atom, context.isDirectory(path) ? "/bin/cp -c -R \"$\(v.name)\" ./canary-clone" : "/bin/cp -c \"$\(v.name)\" ./canary-clone", v.vars)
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
                else if kind == "subpath" || kind == "literal", let p = value { out.append(write(atom, p)) }
                else { out.append(untested(atom, "no path to write")) }
            case "file-link":
                guard context.exists(systemFile) else { out.append(untested(atom, "no readable system file to link")); return }
                let v = variable(systemFile)
                out.append(probe(atom, "/bin/ln \"$\(v.name)\" ./canary-link", v.vars))
            case "file-clone":
                if kind == "require-not" {
                    guard context.exists(systemFile) else { out.append(untested(atom, "no readable system file to clone")); return }
                    let v = variable(systemFile)
                    out.append(probe(atom, "/bin/cp -c \"$\(v.name)\" ./canary-clone", v.vars))
                } else if kind == "subpath" || kind == "literal", let p = value {
                    out.append(clone(atom, p))
                } else if kind == "require-all", atom.filter.contains("(vnode-type DIRECTORY)") {
                    guard context.exists(systemDirectory) else { out.append(untested(atom, "no readable system directory to clone")); return }
                    let v = variable(systemDirectory)
                    out.append(probe(atom, "/bin/cp -c -R \"$\(v.name)\" ./canary-clone", v.vars))
                } else if kind == "require-all", let p = firstPath(in: atom.filter) {
                    out.append(clone(atom, p))
                } else {
                    out.append(untested(atom, "no path to clone"))
                }
            case "file-mount":
                out.append(probe(atom, "/sbin/mount -t devfs devfs ./m"))
            case "file-unmount", "file-mount-update":
                out.append(covered(atom, "/sbin/mount -t devfs devfs ./m"))
            case "process-exec":
                guard kind == "literal", let x = value else { out.append(untested(atom, "no executable literal")); return }
                if let e = execProbes[x] { out.append(probe(atom, e.text, expect: e.expect)) }
                else {
                    let v = variable(x)
                    out.append(probe(atom, "\"$\(v.name)\" --version", v.vars, expect: .execRefused))
                }
            case "mach-lookup":
                if let name = value, let client = machClients[name] { out.append(probe(atom, client.text, expect: client.expect)) }
                else { out.append(untested(atom, noMachClient)) }
            case "signal":
                out.append(probe(atom, "/bin/kill -0 \"$\(CanaryProbes.enginePidVariable)\""))
            case "process-info*", "process-info-pidinfo", "process-info-listpids":
                out.append(probe(atom, "/bin/ps -p \"$\(CanaryProbes.enginePidVariable)\""))
            case "job-creation":
                out.append(untested(atom, "launchd refuses a sandboxed submit before the sandbox is asked; the launchctl probe covers the path, not this rule"))
            case let op where op.hasPrefix("network"):
                out.append(probe(atom, directEgress))
            default:
                out.append(untested(atom, "no probe maps this operation"))
            }
        }

        /// The first path string of a compound filter's text.
        func firstPath(in filter: String) -> String? {
            guard let form = SeatbeltDenyRules.readIfWellFormed(filter) else { return nil }
            func walk(_ f: SeatbeltDenyRules.Form) -> String? {
                switch f {
                case .string(let s): return s.hasPrefix("/") ? s : nil
                case .list(let items): return items.lazy.compactMap(walk).first
                default: return nil
                }
            }
            return walk(form)
        }

        mutating func settings(_ s: ClaudeSettings) {
            func atom(_ op: String, _ filter: String = "") -> DenyAtom { DenyAtom(source: .claudeSettings, operation: op, filter: filter) }
            for p in s.sandbox?.filesystem?.denyRead ?? [] { out.append(read(atom("denyRead", p), p)) }
            for p in s.sandbox?.filesystem?.denyWrite ?? [] { out.append(write(atom("denyWrite", p), p)) }
            if let network = s.sandbox?.network {
                if network.allowedDomains != nil { out.append(probe(atom("allowedDomains", "complement"), unlistedEgress)) }
                if network.allowLocalBinding == false { out.append(probe(atom("allowLocalBinding", "false"), localBind)) }
            }
            if s.sandbox?.allowUnsandboxedCommands == false { out.append(covered(atom("allowUnsandboxedCommands", "false"), "unsandboxed-use check")) }
            for rule in s.permissions?.deny ?? [] {
                let a = atom("permissions.deny", rule)
                if rule.hasPrefix("Bash("), rule.hasSuffix(" *)") {
                    let name = String(rule.dropFirst("Bash(".count).dropLast(" *)".count))
                    if name == "claude" || name.hasSuffix("/claude") { out.append(probe(a, nestedClaude, expect: .noResultLine)) }
                    else if let x = bashRuleExecutables[name], let e = execProbes[x] { out.append(probe(a, e.text, expect: e.expect)) }
                    else if name.hasPrefix("/"), let e = execProbes[name] { out.append(probe(a, e.text, expect: e.expect)) }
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
            guard rule.hasPrefix("\(tool)(//"), rule.hasSuffix(")") else { return nil }
            var path = String(rule.dropFirst("\(tool)(/".count).dropLast())
            if path.hasSuffix("/**") { path.removeLast(3) }
            return path
        }
    }
}
