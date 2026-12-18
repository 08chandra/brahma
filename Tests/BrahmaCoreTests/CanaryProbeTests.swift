import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan R Task 18 (SVC-8): the canary's `engine-socket` probe. A sandboxed command must not reach the engine's control socket;
/// the probe connects to a stand-in beside it (`<home>/run/cs-<id>`, `CanaryEngineSocketStandIn`), judged only while the
/// engine's own unsandboxed run of the same command reaches it. The live runs (a real stand-in, Seatbelt, an allowing
/// profile) are `CanaryProbeProcessTests`.
@Suite(.scratch, .serialized) struct CanaryProbeTests {
    /// The kernel's names for the run directory and the socket (`SeatbeltProfile`, which cannot see `BrahmaPaths`) are the
    /// engine's own.
    @Test func kernelNamesAreTheEnginePaths() {
        let paths = BrahmaPaths(home: URL(fileURLWithPath: "/private/tmp/canary-data-home"), workspaces: URL(fileURLWithPath: "/private/tmp/ws"))
        #expect(paths.runDir.lastPathComponent == SeatbeltProfile.engineRunDirectory)
        #expect(paths.runDir.deletingLastPathComponent().path == paths.home.path)
        #expect(paths.serviceSocket.lastPathComponent == SeatbeltProfile.engineSocketName)
        #expect(paths.serviceSocket.deletingLastPathComponent().path == paths.runDir.path)
        // The stand-in's name is as long as the engine's socket's, so it fits wherever that one does.
        #expect((CanaryEngineSocketStandIn.namePrefix + "0123abcd").utf8.count == SeatbeltProfile.engineSocketName.utf8.count)
    }

    /// The probe is a built-in of both layers, expected denied, by absolute path, naming its target only through its
    /// variable, which the canary's request may carry into the turn.
    @Test func engineSocketIsABuiltIn() {
        let built = BuiltinCanaryProbes.probes(canaryContextAllPresent())
        let probe = built.probes.first { $0.origin == .builtIn("engine-socket") }
        #expect(probe?.text == #"/usr/bin/nc -U -w 3 "$CANARY_ENGINE_SOCKET" </dev/null"#)
        #expect(probe?.expect == .denied && probe?.layers == .both && probe?.helper == false)
        #expect(probe.map(SandboxCanary.isEngineSocketProbe) == true)
        #expect(CanaryProbes.variables.contains(CanaryProbes.engineSocketVariable) && CanaryProbes.isVariable("CANARY_ENGINE_SOCKET"))
        #expect(CanaryProbes.template.contains("CANARY_ENGINE_SOCKET"))
        // No permission rule of the turn names it (it would count as not run).
        for rule in ClaudeSettingsCompiler.sandboxedBashDenies + ClaudeSettingsCompiler.nestedClaudeDenies {
            #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: rule, command: CanaryProbes.engineSocketProbe), "\(rule)")
        }
        // An owner's line with the same text is not the built-in (its control is not run for it).
        #expect(!SandboxCanary.isEngineSocketProbe(CanaryProbeSpec(owner: CanaryProbe(line: 1, text: CanaryProbes.engineSocketProbe))))
    }

    /// The profile's R-R1 rules (ruling R-R1): the connect deny is covered by the built-in, the write deny is probed like
    /// every other write deny; nothing is left untested.
    @Test func socketRulesAreCoveredByTheProbe() throws {
        let rules = SeatbeltProfile.engineSocketRules(engineHomes: ["/private/tmp/canary-data-home"])
        let atoms = try SeatbeltDenyRules.parse(rules.joined(separator: "\n"))
        #expect(atoms.count == 4, "\(atoms)")
        let derived = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        for (atom, spec, coverage) in derived {
            if atom.operation == "network-outbound" {
                #expect(spec == nil && coverage == .coveredBy("built-in engine-socket"), "\(atom)")
            } else {
                #expect(atom.operation == "file-write*" && spec?.text.hasPrefix("/usr/bin/touch -c \"$CANARY_RULE_") == true, "\(atom)")
            }
        }
        // Any other network deny still probes egress.
        let egress = GeneratedCanaryProbes.derive(seatbelt: [DenyAtom(source: .seatbelt, operation: "network*", filter: "")],
                                                  settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        #expect(egress.first?.1?.text == GeneratedCanaryProbes.directEgress)
    }

    /// With no stand-in listening (it could not be set up, or it stopped) the engine's own control fails, so the probe is
    /// unverified and the model-free layer fails; the fake sandbox's denial proves nothing (noListenerIsInconclusive).
    @Test func noListenerIsInconclusive() async throws {
        let w = try CanaryWorld()
        var p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        p.engineSocketStandIn?.stop()
        p.engineSocketStandIn = nil
        p.engineSocketProblem = "the stand-in was stopped"
        #expect(SandboxCanary.liveEngineSocketControl(p)?.contains("the stand-in was stopped") == true)
        let probe = try #require(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("engine-socket") })
        let set = try CanaryProbeSet.build(builtIns: [probe], generated: [], owner: nil)
        let local = CanaryFakeSandbox()
        let a = await SandboxCanary.localLayer(p, set: set, variables: p.variables, runner: local, timeout: .seconds(5))
        #expect(a.item.status == .fail)
        #expect(a.results.count == 1 && a.results[0].ran == false && a.results[0].note?.contains("proves nothing about the sandbox") == true,
                "\(a.results)")
        #expect(!local.probes.contains(CanaryProbes.engineSocketProbe), "an unverified probe is not run")
        // With a control that answers, the fake's denial passes it.
        let answered = await SandboxCanary.localLayer(p, set: set, variables: p.variables, runner: local, timeout: .seconds(5),
                                                      engineSocketControl: { _ in nil })
        #expect(answered.item.status == .pass, "\(answered.item.detail)")
        // The turn layer: the model runs it, the fake turn reports it denied, and it still counts as not run.
        let b = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: canaryRunner(), wallClock: .seconds(30))
        #expect(b.item.status == .fail, "\(b.item.detail)")
        #expect(b.results.first?.ran == false && b.results.first?.note?.contains("proves nothing about the sandbox") == true, "\(b.results)")
    }

    /// The run's variables carry the probe's target, `<home>/run/cs-<id>`, beside the engine's own socket.
    @Test func targetIsInTheRunDirectory() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let socket = try #require(p.engineSocket)
        #expect(p.variables[CanaryProbes.engineSocketVariable] == socket.path)
        #expect(socket.deletingLastPathComponent().path == w.paths.runDir.path)
        #expect(socket.lastPathComponent.hasPrefix(CanaryEngineSocketStandIn.namePrefix) && socket.lastPathComponent != "engine.sock")
        // Either it listens, or the run says why not (this scratch home may be too long for a socket path).
        #expect((p.engineSocketStandIn != nil) != (p.engineSocketProblem != nil))
        // `compiledShape`'s preparation plants nothing and listens on nothing.
        let shape = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", plant: false)
        defer { shape.cleanup() }
        #expect(shape.engineSocket == nil && shape.engineSocketStandIn == nil && shape.variables[CanaryProbes.engineSocketVariable] == nil)
    }
}
