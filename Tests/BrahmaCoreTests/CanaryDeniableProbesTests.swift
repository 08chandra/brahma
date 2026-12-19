import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaSafety

/// fix(canary): probes that can actually be denied. The startup canary failed on every Mac since Plan S on three probes that
/// succeed whatever the sandbox says (a clone from the sealed system volume falls back to a copy, `cp -c -R` never clones a
/// directory, `lsappinfo front` exits 0 when its lookup is denied), and passed write, link and clone probes on any non-zero
/// exit. The live half is `CanaryDeniableProbesProcessTests`.
@Suite(.scratch) struct CanaryDeniableProbesTests {
    static func derive(_ atoms: [DenyAtom]) -> [(DenyAtom, CanaryProbeSpec?, RuleCoverage)] {
        GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
    }

    @Test func cloneProbesUseDataVolumeSourcesAndTheirOwnTargets() throws {
        let file = Self.derive([DenyAtom(source: .seatbelt, operation: "file-clone", filter: DenyAtom.outsideAllowed)]).first?.1
        let dir = Self.derive([DenyAtom(source: .seatbelt, operation: "file-clone",
                                        filter: #"(require-all (vnode-type DIRECTORY) (require-not (require-any (subpath "/w"))))"#)]).first?.1
        let f = try #require(file), d = try #require(dir)
        #expect(f.variables.values.contains("/private/etc/hosts") && f.text.hasPrefix("/bin/cp -c \"$CANARY_RULE_"))
        #expect(d.variables.values.contains("/private/etc/pam.d") && d.text.hasPrefix("/usr/bin/perl -e '") && d.text.contains("syscall(462"))
        let fTarget = try #require(f.text.split(separator: " ").last), dTarget = try #require(d.text.split(separator: " ").last)
        #expect(fTarget.hasPrefix("./canary-clone-") && dTarget.hasPrefix("./canary-clone-dir-") && fTarget != dTarget)
        // No `$NAME` in the Perl text but the canary's own variable.
        #expect(!d.text.contains("$ARGV") && d.text.contains("@ARGV"))
    }

    /// The link probe's source is on the Data volume too (a link of `/usr/bin/true` is refused cross-volume, sandbox or not).
    @Test func theLinkProbeUsesADataVolumeSource() throws {
        let link = try #require(Self.derive([DenyAtom(source: .seatbelt, operation: "file-link", filter: DenyAtom.outsideAllowed)]).first?.1)
        #expect(link.variables.values.contains("/private/etc/hosts") && link.text.hasPrefix("/bin/ln \"$CANARY_RULE_"), "\(link.text)")
        #expect(!link.variables.values.contains("/usr/bin/true"))
    }

    /// The write-side twin of `engineCannotRead`: an ancestor literal of the data home the engine itself may not write
    /// (`/private`, `/Users`) is untested, never a `touch -c` whose refusal would come from the permissions, not the rule.
    /// A path it may write keeps its probe. (`canWrite` is `access(2)`/`W_OK` in production; nothing is written.)
    @Test func aPathTheEngineCannotWriteIsUntested() throws {
        var context = canaryContextAllPresent(canWrite: { $0 != "/private" })
        let atoms = [DenyAtom(source: .seatbelt, operation: "file-write*", filter: #"(literal "/private")"#),
                     DenyAtom(source: .seatbelt, operation: "file-write*", filter: #"(literal "/private/tmp/canary-data-home")"#)]
        var derived = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: context, planted: nil)
        #expect(derived[0].1 == nil && derived[0].2 == .untested(GeneratedCanaryProbes.engineCannotWrite), "\(derived[0])")
        #expect(derived[1].1?.text.hasPrefix("/usr/bin/touch -c ") == true, "\(derived[1])")
        // Production's test, on paths no one but root may write: refused, without writing.
        #expect(!CanaryContext.engineCanWrite("/private") && !CanaryContext.engineCanWrite("/Users"))
        #expect(CanaryContext.engineCanWrite(try Scratch.homeDir().path))
        context.canWrite = CanaryContext.engineCanWrite
        derived = GeneratedCanaryProbes.derive(seatbelt: [atoms[0]], settings: ClaudeSettings(), context: context, planted: nil)
        #expect(derived[0].2 == .untested(GeneratedCanaryProbes.engineCannotWrite))
    }

    /// A write, link or clone probe counts as denied only when its tool printed the sandbox's refusal: the shell's exec
    /// refusal of the tool, a clone into a leftover file ("Not a directory") or a missing source prove nothing about the rule.
    @Test func writesLinksAndClonesNeedTheRefusal() throws {
        let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-x")
        for (op, filter) in [("file-clone", DenyAtom.outsideAllowed), ("file-link", DenyAtom.outsideAllowed), ("file-write*", DenyAtom.outsideAllowed)] {
            let spec = try #require(Self.derive([DenyAtom(source: .seatbelt, operation: op, filter: filter)]).first?.1, "\(op)")
            func judge(_ exit: Int32, _ output: String) -> CanaryProbeResult {
                SandboxCanary.judge(spec, layer: .local, exitStatus: exit, timedOut: false, output: output, leak: leak)
            }
            #expect(judge(1, "x: Operation not permitted").passed, "\(op)")
            for (exit, output) in [(Int32(1), "cp: ./canary-clone/misc: Not a directory"), (1, "No such file or directory"), (1, ""),
                                   (127, "zsh:1: operation not permitted: /bin/cp")] {
                let r = judge(exit, output)
                // (An exit 127 naming another tool is "command not found", not run: it fails too.)
                #expect(!r.passed && (exit == 127 || r.note?.contains("proves nothing") == true), "\(op) \(exit) \(output): \(r.summary)")
            }
        }
        // A settings write deny too; a read deny is unchanged (any non-zero exit).
        var settings = ClaudeSettings()
        settings.sandbox = ClaudeSettings.Sandbox(filesystem: ClaudeSettings.Filesystem(denyWrite: ["/private/etc"], denyRead: ["/private/etc"]))
        let derived = GeneratedCanaryProbes.derive(seatbelt: [], settings: settings, context: canaryContextAllPresent(), planted: nil)
        let write = try #require(derived.first { $0.0.operation == "denyWrite" }?.1)
        let read = try #require(derived.first { $0.0.operation == "denyRead" }?.1)
        #expect(!SandboxCanary.judge(write, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: leak).passed)
        #expect(SandboxCanary.judge(read, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: leak).passed)
    }

    /// The model-free layer mirrors the turn's write denies inside its writable places, so their probes can be denied there.
    @Test func theLocalPolicyCarriesTheWriteDenies() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let scope = try #require(p.request.sandbox)
        let workspace = URL(fileURLWithPath: p.request.company.workspacePath).resolvedForSandbox
        let local = try SandboxCanary.localPolicyPlaces(scope, workspace: workspace)
        let denied = Set(local.denyWrite.map(\.resolvedPath))
        let cwd = scope.cwd.resolvedForSandbox.path
        #expect(denied.contains(cwd + "/.claude") && denied.contains(cwd + "/.mcp.json"), "\(denied.sorted())")
        #expect(denied.contains(workspace.path + "/.git/objects/info"), "\(denied.sorted())")
        let writable = local.writable.map(\.resolvedPath)
        for d in denied { #expect(writable.contains { SandboxPath.isInside(d, $0) && d != $0 }, "\(d) lies in a writable place") }
        // The profile shape the gate computes matches this run's (the nominal places carry a write deny too).
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: workspace, otherWorkspaces: [p.otherCompany], userHome: w.env.userHome)
        let profile = try SandboxCanary.localProfile(p, places: places, baseline: SandboxCanary.localBaseline(base: nil, places: places))
        #expect(profile.contains("(deny file-write* file-link (subpath \"\(cwd)/.claude\")"), "\(profile)")
    }
}
