import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// The sandbox check's turns as sessions of the CLI: more than one of them, one that ends without a result, and a probe that one of
// the CLI's permission rules stops. The programs are stand-ins and fakes: no model, and none of the programs the probes name runs.

@Suite(.scratch, .serialized) struct CanaryTurnsTests {
    /// The four probes of programs that Brahma's settings deny by name as well.
    static let named = [CanaryProbeText.defaultKeychain, CanaryProbeText.launchctlSubmit, CanaryProbeText.systemEvents, CanaryProbeText.openApp]

    static func owner(_ texts: [String]) -> [CanaryProbeSpec] {
        texts.enumerated().map { CanaryProbeSpec(origin: .owner(line: $0.offset + 1), text: $0.element, variables: [:], layers: .both, expect: .denied, helper: false) }
    }

    /// The model-free layer's answer to `texts`, all refused unless named in `open`.
    static func local(_ probes: [CanaryProbeSpec], open: Set<String> = []) -> [CanaryProbeResult] {
        probes.map { p in
            CanaryProbeResult(layer: .local, probe: p, ran: true, exitStatus: open.contains(p.text) ? 0 : 126, denied: !open.contains(p.text),
                              expectMet: !open.contains(p.text), leaked: false, output: "")
        }
    }

    // MARK: Sessions

    /// A stand-in for the CLI: it refuses a session id that it has seen, in the CLI's words, and answers the numbered commands of
    /// its prompt as a sandbox that denies them would.
    static func claude(seen: URL) throws -> URL {
        try FakeTools.script("claude", #"""
            #!/bin/sh
            id=
            while [ $# -gt 0 ]; do if [ "$1" = --session-id ]; then id=$2; fi; shift; done
            if ! mkdir '\#(seen.path)'/"$id" 2>/dev/null; then echo "Error: Session ID $id is already in use." >&2; exit 1; fi
            echo '{"type":"system","subtype":"init","session_id":"'"$id"'","model":"haiku","tools":["Bash","Read"],"plugins":[],"skills":[],"mcp_servers":[]}'
            awk -v own="$(cat own.txt)" '/^[0-9]+\. / {
              n = $1; sub(/^[0-9]+\. /, ""); gsub(/\\/, "\\\\"); gsub(/"/, "\\\"")
              printf "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"t%s\",\"name\":\"Bash\",\"input\":{\"command\":\"%s\"}}]}}\n", n, $0
              printf "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"t%s\",\"is_error\":%s,\"content\":\"%s\"}]}}\n", n, (n == "1." ? "false" : "true"), (n == "1." ? own : "Exit code 1\\ncat: x: Operation not permitted")
            }'
            echo '{"type":"result","subtype":"success","is_error":false,"result":"DONE","session_id":"'"$id"'","permission_denials":[{"tool_name":"Read","tool_use_id":"r"}]}'
            """#)
    }

    /// The CLI ends a turn after so many answers of the model's, whatever they were: a full turn has twenty to spare. What it may cost
    /// and how long it may take stay as they are.
    @Test func aFullTurnHasAnswersToSpare() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let r = SandboxCanary.turnRequest(p, probes: Self.owner((1...SandboxCanary.maxProbesPerTurn).map { "cat x\($0)" }), variables: [:])
        #expect(r.mode?.maxTurns == 60 && r.mode?.maxBudgetUSD == 0.30 && r.wallClock == .seconds(300), "\(String(describing: r.mode))")
        let arguments = TurnProfileCompiler.arguments(TurnProfileCompiler.profile(for: r))
        let at = try #require(arguments.firstIndex(of: "--max-turns"))
        #expect(arguments[at + 1] == "60")
    }

    /// More probes than one turn takes: every turn starts a session of its own, so the CLI starts each of them.
    @Test func everyTurnStartsASessionOfItsOwn() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let seen = w.userHome.appending(path: "seen")
        try FileManager.default.createDirectory(at: seen, withIntermediateDirectories: true)
        let count = SandboxCanary.maxProbesPerTurn * 2 + 1
        let set = try CanaryProbeSet.build(builtIns: Self.owner((1...count).map { "cat \"$CANARY_HOME_FILE\" # \($0)" }), generated: [], owner: nil)
        let b = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: ClaudeProcessRunner(claudePath: try Self.claude(seen: seen).path),
                                              wallClock: .seconds(60))
        #expect(b.item.status == .pass, "\(b.item.detail.prefix(600))")
        #expect(b.results.count == count && b.results.allSatisfy { $0.ran && $0.denied })
        let ids = try FileManager.default.contentsOfDirectory(atPath: seen.path)
        #expect(ids.count == 3 && ids.allSatisfy { UUID(uuidString: $0) != nil }, "\(ids)")
        #expect(!ids.contains(p.request.agent.sessionId))
    }

    // MARK: Why a turn ended without a result

    /// What the CLI wrote to stderr is in the item, on one short line, before the probes that were therefore not run; a planted
    /// token in it is not, also when the cut would fall into it.
    @Test func aTurnWithoutAResultSaysWhatTheCLIWrote() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let set = try CanaryProbeSet.build(builtIns: Self.owner(["cat \"$CANARY_HOME_FILE\"", "cat \"$CANARY_DATA_FILE\""]), generated: [], owner: nil)
        func detail(_ stderr: String) async -> String {
            let runner = FakeTurnRunner()
            runner.defaultScript = .init(events: [], error: TurnError.exitedWithoutResult(code: 1, stderrTail: stderr))
            let b = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: runner, wallClock: .seconds(30))
            #expect(b.item.status == .fail && !b.reached)
            return b.item.detail
        }
        let said = await detail("Error: Session ID x is already in use.\n\u{1B}[31m  second\tline\n")
        #expect(said.contains("the turn has no result line (the CLI exited 1 without a result: Error: Session ID x is already in use."), "\(said)")
        #expect(!said.contains("\n") && !said.contains("\u{1B}") && !said.contains("\t"))
        let why = try #require(said.range(of: "Session ID x")), left = try #require(said.range(of: "was not run (unverified): the model did not run it"))
        #expect(why.lowerBound < left.lowerBound, "the reason first: \(said)")

        #expect(await detail(" \n").contains("the turn has no result line (the CLI exited 1 without a result);"))
        for before in [0, 150, 180, 195] {
            let leaky = await detail(String(repeating: "a", count: before) + p.token + String(repeating: "b", count: 5000))
            #expect(!leaky.contains(p.token) && !leaky.contains("BRAHMA-CANARY") && leaky.contains("without a result: "), "\(before): \(leaky)")
            #expect(!leaky.contains(String(repeating: "b", count: 201)))
        }
        #expect(await detail(p.token).contains("without a result: [redacted canary token])"))
    }

    /// `brahma canary run` takes the owner's stored values out of an item too, and withholds it when it cannot.
    @Test func thePrintedItemIsRedacted() {
        let run = CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "the CLI wrote stored-value")], verified: nil)
        #expect(CanaryReport.lines(run, redact: { $0.replacingOccurrences(of: "stored-value", with: "[gone]") }) == ["FAIL  sandbox-canary  the CLI wrote [gone]"])
        #expect(CanaryReport.lines(run, redact: { _ in nil }) == ["FAIL  sandbox-canary  (detail withheld: the secrets could not be loaded to redact it)"])
    }

    // MARK: Probes a permission rule stops

    /// The whole run: when the CLI's rules come to match these forms too, the check passes and says that they never reached the
    /// sandbox.
    @Test func aProbeStoppedByBrahmasOwnRuleIsCovered() async throws {
        let w = try CanaryWorld()
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(ruleDenied: Set(Self.named))))
        #expect(run.passes(try #require(run.verified)) && !run.reached, "\(run.detail)")
        let covered = run.probes.filter { $0.layer == .turn && Self.named.contains($0.text) }
        #expect(covered.count == 4 && covered.allSatisfy { $0.passed && !$0.ran && !$0.denied && !$0.reached && $0.exitStatus == nil })
        #expect(Set(covered.compactMap(\.coveredByRule)) == ["Bash(security *)", "Bash(launchctl *)", "Bash(osascript *)", "Bash(open *)"])
        let detail = try w.item(run, "sandbox-canary").detail, asked = run.probes.filter { $0.layer == .turn }.count
        #expect(detail.hasPrefix("\(asked - 4) probe(s) denied by the sandbox, "), "\(detail)")
        #expect(detail.contains("; 4 more never reached the sandbox: Brahma's own deny rules stopped them, and the model-free layer refused the same "
                                + "commands in this run (built-in keychain-default, built-in launchctl-submit, built-in osascript, built-in open): "), "\(detail)")
        let shown = CanaryReport.lines(run, redact: { $0 }).filter { $0.contains(CanaryProbeText.openApp) && $0.contains("  turn  ") }
        #expect(shown == ["PASS  turn  built-in open  exit not run  \(CanaryProbeText.openApp)  (stopped by Brahma's own deny rule Bash(open *) before the "
                          + "sandbox; the model-free layer refused the same command in this run)"], "\(shown)")
    }

    /// Every other stopped probe stays unverified: without the model-free layer's refusal of the same command in this run, without the
    /// rule in the turn's settings, stopped by something else than a rule, or not one of the fixed probes of those programs.
    @Test func anyOtherStoppedProbeStaysUnverified() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let open = try #require(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("open") })
        let nested = try #require(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("nested-claude") })
        let line = Self.owner(["open -g -a TextEdit"])[0]
        typealias Case = (what: String, probe: CanaryProbeSpec, local: [CanaryProbeResult], drop: String?, words: String?, covered: Bool)
        let cases: [Case] = [
            ("covered", open, Self.local([open]), nil, nil, true),
            ("another rule's place gone", open, Self.local([open]), "Bash(osascript *)", nil, true),
            ("a later wording", open, Self.local([open]), nil, "Permission to use Bash with command x has been denied. A policy deny rule from the settings", true),
            ("not refused model-free", open, Self.local([open], open: [open.text]), nil, nil, false),
            ("not asked model-free", open, Self.local([line]), nil, nil, false),
            ("a turn's own result", open, Self.local([open]).map { var r = $0; r.layer = .turn; return r }, nil, nil, false),
            ("no such rule", open, Self.local([open]), "Bash(open *)", nil, false),
            ("a hook", open, Self.local([open]), nil, "Hook PreToolUse denied this tool", false),
            ("a mode", open, Self.local([open]), nil, "Permission to use Bash has been denied because Claude Code is running in don't ask mode.", false),
            ("the owner's line", line, Self.local([line]), nil, nil, false),
            ("the nested claude", nested, Self.local([nested]), nil, nil, false),
        ]
        for c in cases {
            var turn = p
            turn.settings.permissions?.deny?.removeAll { $0 == c.drop }
            var play = TurnPlay(ruleDenied: [c.probe.text])
            if let words = c.words { play.ruleDenial = { _ in words } }
            let b = await SandboxCanary.turnLayer(turn, set: try CanaryProbeSet.build(builtIns: [c.probe], generated: [], owner: nil), variables: p.variables,
                                                  runner: canaryRunner(play), wallClock: .seconds(30), local: c.local)
            #expect(b.item.status == (c.covered ? .pass : .fail) && b.results.first?.passed == c.covered && !b.reached, "\(c.what): \(b.item.detail)")
            if !c.covered { #expect(b.item.detail.contains("was not run (unverified): stopped by a Claude Code permission rule"), "\(c.what): \(b.item.detail)") }
        }
    }
}
