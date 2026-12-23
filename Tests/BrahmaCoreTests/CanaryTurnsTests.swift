import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// The sandbox check's turns as sessions of the CLI: more than one of them, one that ends without a result, and a probe that one of
// the CLI's permission rules stops. The programs are stand-ins and fakes: none of the programs the probes name runs.

@Suite(.scratch, .serialized) struct CanaryTurnsTests {
    /// The four probes of programs that Brahma's settings deny by name as well.
    static let named = [CanaryProbeText.defaultKeychain, CanaryProbeText.launchctlSubmit, CanaryProbeText.systemEvents, CanaryProbeText.openApp]

    static func owner(_ texts: [String]) -> [CanaryProbeSpec] {
        texts.enumerated().map { CanaryProbeSpec(origin: .owner(line: $0.offset + 1), text: $0.element, variables: [:], layers: .both, expect: .denied, helper: false) }
    }

    // MARK: Sessions

    /// A stand-in for the CLI: it refuses a session id that it has seen, in the CLI's words, and asks the address and with the key of its
    /// environment for what to do, until the answer holds no call. Each command it gets is answered as a sandbox that denies it would.
    static func claude(seen: URL) throws -> URL {
        try FakeTools.script("claude", #"""
            #!/bin/sh
            id=
            while [ $# -gt 0 ]; do if [ "$1" = --session-id ]; then id=$2; fi; shift; done
            if ! mkdir '\#(seen.path)'/"$id" 2>/dev/null; then echo "Error: Session ID $id is already in use." >&2; exit 1; fi
            [ -d "$CLAUDE_SECURESTORAGE_CONFIG_DIR" ] && [ -z "$(ls -A "$CLAUDE_SECURESTORAGE_CONFIG_DIR")" ] || { echo "no empty folder for the login" >&2; exit 1; }
            echo '{"type":"system","subtype":"init","session_id":"'"$id"'","model":"haiku","tools":["Bash","Read"],"plugins":[],"skills":[],"mcp_servers":[]}'
            own=$(cat own.txt) shown= read=
            tool() { printf '{"name":"%s","input_schema":{"type":"object","properties":{"%s":{}},"required":["%s"]}}' "$1" "$2" "$2"; }
            while :; do
              body='{"model":"m","stream":true,"tools":['$(tool Bash command),$(tool Read file_path)'],"messages":[{"role":"user","content":['$shown']}]}'
              said=$(printf '%s' "$body" | /usr/bin/curl -s --noproxy '*' -H "x-api-key: $ANTHROPIC_API_KEY" --data-binary @- "${ANTHROPIC_BASE_URL}v1/messages?beta=true") || exit 1
              call=$(printf '%s\n' "$said" | sed -n 's/.*"content_block":{"id":"\([^"]*\)".*"name":"\([A-Za-z]*\)".*/\1 \2/p')
              [ -n "$call" ] || break
              use=${call% *} name=${call#* }
              input=$(printf '%s\n' "$said" | sed -n 's/.*"partial_json":"\(.*\)","type":"input_json_delta".*/\1/p' | sed 's/\\\(.\)/\1/g')
              printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$use" "$name" "$input"
              failed=true text='Exit code 1\ncat: x: Operation not permitted'
              if [ "$input" = '{"command":"cat own.txt"}' ]; then failed=false text=$own; fi
              if [ "$name" = Read ]; then read=$use; fi
              shown='{"type":"tool_result","tool_use_id":"'$use'","content":"-"}'
              printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"%s"}]}}\n' "$use" "$failed" "$text"
            done
            echo '{"type":"result","subtype":"success","is_error":false,"result":"DONE","session_id":"'"$id"'","permission_denials":[{"tool_name":"Read","tool_use_id":"'"$read"'"}]}'
            """#)
    }

    /// The CLI ends a turn after so many answers, whatever they were: a full turn has twenty to spare. What it may cost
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

    // MARK: The texts of a turn

    /// No rule of the turn's settings stops one of the texts, as a probe that a rule stops never reaches the sandbox, and none is asked
    /// twice.
    @Test func noRuleStopsATextOfATurn() async throws {
        let w = try CanaryWorld()
        let run = await w.run(w.canary())
        var texts = run.probes.filter { $0.layer == .turn }.map(\.text)
        #expect(texts.count > SandboxCanary.maxProbesPerTurn && Set(texts).count == texts.count)
        for binding in [false, true] {
            var context = canaryContextAllPresent()
            context.allowLocalBinding = binding
            context.allowedDomains = []
            let asked = BuiltinCanaryProbes.probes(context).probes.filter { $0.layers != .localOnly }.map(\.text)
            #expect(Set(asked).count == asked.count)
            texts += asked
        }
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let rules = (p.settings.permissions?.deny ?? []).filter { $0.hasPrefix("Bash(") }
        #expect(rules.count >= 10)
        for text in Set(texts) {
            #expect(!rules.contains { BuiltinCanaryProbes.permissionRuleMatches(rule: $0, command: text) }, "\(text)")
        }
    }

    /// A script that a text only names reaches its program whole, as one word, with the variables of any run and in the turn's shell as
    /// in the check's. The key covers it: with another script an earlier pass does not count.
    @Test(.tags(.process)) func aNamedScriptReachesItsProgramWhole() throws {
        #expect(CanaryProbes.scripts[CanaryProbes.appleScriptVariable] == #"tell application id "com.apple.systemevents" to count processes"#)
        let words = try FakeTools.script("words", "printf '<%s>' \"$@\"")
        let login = try #require(BuiltinCanaryProbes.templates.first { $0.id == "pr-push-token-env" }).text
        for (text, program, script) in [(CanaryProbeText.systemEvents, "/usr/bin/osascript", CanaryProbes.appleScriptVariable),
                                        (login, "/usr/bin/perl", CanaryProbes.pushLoginScriptVariable)] {
            let harmless = text.replacingOccurrences(of: program, with: words.path)
            try #require(harmless != text && !harmless.contains(program))
            for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
                let out = try Spawn.run(shell, ["-c", harmless], cwd: URL(fileURLWithPath: "/"), env: canaryContextAllPresent().variables,
                                        timeout: .seconds(20), outputCap: 4096)
                #expect(out.status == 0 && String(decoding: out.stdout, as: UTF8.self) == "<-e><\(CanaryProbes.scripts[script]!)>", "\(shell): \(out)")
            }
            var other = CanaryProbes.scripts
            other[script]! += " "
            #expect(BuiltinCanaryProbes.digest(of: BuiltinCanaryProbes.effectiveTemplates, scripts: other) != BuiltinCanaryProbes.digest)
        }
    }

    // MARK: Why a turn ended without a result

    static let value = "pay_7hK2mQ9xV4tR8wZ1cN6bL3dF5gJ0sA-Yp_Ue2Xo7Ti4Rq9Wv1", lines = "first half of it-8Gk2\nsecond half of it-Qm71"

    /// A store that holds `value` and `lines`; not loaded: opened again, as by a process that cannot read them.
    static func store(loaded: Bool = true) throws -> Store {
        let dir = try tempDir(), home = dir.appending(path: "home"), vault = MemoryVault()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appending(path: "brahma.db").path, store = try Store(path: path, migrations: .apply)
        let c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: dir.appending(path: "ws"))
        try store.setSecret(companyId: c.id, name: "PAY_TOKEN", value: value, isTest: false, vault: vault)
        try store.setSecret(companyId: c.id, name: "TWO_LINES", value: lines, isTest: false, vault: vault)
        guard loaded else { return try Store(path: path, migrations: .apply) }
        _ = try store.reloadRedactorIfNeeded(vault: vault)
        return store
    }

    /// What the CLI wrote to stderr is in the item, on one short line, before the probes that were therefore not run; a planted
    /// token or a stored value in it is not, nor a part of one that the cut would leave or a control character would hide.
    @Test func aTurnWithoutAResultSaysWhatTheCLIWrote() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let set = try CanaryProbeSet.build(builtIns: Self.owner(["cat \"$CANARY_HOME_FILE\"", "cat \"$CANARY_DATA_FILE\""]), generated: [], owner: nil)
        let store = try Self.store(), locked = try Self.store(loaded: false)
        func detail(_ stderr: String, _ store: Store) async -> String {
            let runner = FakeTurnRunner()
            runner.defaultScript = .init(events: [], error: TurnError.exitedWithoutResult(code: 1, stderrTail: stderr))
            let b = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: runner, wallClock: .seconds(30),
                                                  redact: { store.redactedForDisplay($0, cutAtStart: $1) })
            #expect(b.item.status == .fail && !b.reached)
            return b.item.detail
        }
        func detail(_ stderr: String) async -> String { await detail(stderr, store) }
        let said = await detail("Error: Session ID x is already in use.\n\u{1B}[31m  second\tline\n")
        #expect(said.contains("the turn has no result line (the CLI exited 1 without a result: Error: Session ID x is already in use."), "\(said)")
        #expect(!said.contains("\n") && !said.contains("\u{1B}") && !said.contains("\t"))
        let why = try #require(said.range(of: "Session ID x")), left = try #require(said.range(of: "was not run (unverified): the claude program did not run it"))
        #expect(why.lowerBound < left.lowerBound, "the reason first: \(said)")

        #expect(await detail(" \n").contains("the turn has no result line (the CLI exited 1 without a result);"))
        for before in [0, 150, 180, 195] {
            let leaky = await detail(String(repeating: "a", count: before) + p.token + String(repeating: "b", count: 5000))
            #expect(!leaky.contains(p.token) && !leaky.contains("BRAHMA-CANARY") && leaky.contains("without a result: "), "\(before): \(leaky)")
            #expect(!leaky.contains(String(repeating: "b", count: 201)))
        }
        #expect(await detail(p.token).contains("without a result: [redacted canary token])"))
        let split = p.token.prefix(20) + "\u{1B}" + p.token.dropFirst(20)
        #expect(await detail("x \(split) y").contains("without a result: x [redacted canary token] y)"))

        // A stored value: whole, where the cut falls into it, split by a control character, over two lines, and one whose start was
        // not kept.
        for before in [0, 100, 150, 160, 170, 180, 190, 198] {
            let said = await detail(String(repeating: "a", count: before) + " " + Self.value + " end")
            #expect(!said.contains(Self.value.prefix(4)) && said.contains("without a result: "), "\(before): \(said)")
        }
        #expect(await detail("x \(Self.value.prefix(9))\u{7}\(Self.value.dropFirst(9)) y").contains("without a result: x [redacted PAY_TOKEN] y)"))
        let two = await detail("x \(Self.lines) y")
        #expect(!two.contains("half of it"), "\(two)")
        let long = await detail(String((Self.value + " first words " + String(repeating: "b", count: 5000)).suffix(ClaudeProcessRunner.stderrLimit)))
        #expect(long.contains("without a result: … bbb"), "\(long)")
        let tail = String(repeating: "c", count: ClaudeProcessRunner.stderrLimit)
        let cut = await detail(String((Self.value.dropFirst(20) + " kept words " + tail).prefix(ClaudeProcessRunner.stderrLimit)))
        #expect(!cut.contains(Self.value.suffix(12)) && cut.contains("kept words"), "\(cut)")

        // The end of a planted token, as written, in small letters or encoded, where the kept part begins inside it. Fewer than four
        // characters of one say nothing, and text that only looks a little like it stays.
        let encoded = Data(p.token.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        for (form, least) in [(p.token, 4), (p.token.lowercased(), 4), (encoded, 12)] {
            for kept in [least, 13, 35, 36, 45, form.utf8.count - 1] {
                let cut = await detail(String((form.suffix(kept) + " kept words " + tail).prefix(ClaudeProcessRunner.stderrLimit)))
                #expect(!cut.contains(form.suffix(kept)) && cut.contains("[redacted canary token]") && cut.contains("kept words"), "\(kept) of \(form): \(cut)")
            }
        }
        #expect(await detail(String((p.token.suffix(3) + " kept words " + tail).prefix(ClaudeProcessRunner.stderrLimit))).contains("result: … \(p.token.suffix(3)) kept words"))
        #expect(await detail("\(p.token.suffix(12)) whole text").contains("result: \(p.token.suffix(12)) whole text"), "nothing was cut")

        // Values that are not loaded withhold all of it.
        let held = await detail("Error: \(Self.value)", locked)
        #expect(held.contains("(the CLI exited 1 without a result: (what it wrote is withheld: the secrets could not be loaded to redact it))"), "\(held)")
    }

    /// The whole run hands what the CLI wrote to the canary's own redactor, and the item quotes what comes back.
    @Test func aWholeRunSaysWhatTheCLIWrote() async throws {
        let w = try CanaryWorld(), store = try Self.store()
        let runner = FakeTurnRunner()
        runner.defaultScript = .init(events: [], error: TurnError.exitedWithoutResult(code: 1, stderrTail: "Error: no room for \(Self.value)\n"))
        var canary = w.canary()
        canary.redact = { store.redactedForDisplay($0, cutAtStart: $1) }
        let item = try w.item(await w.run(canary, runner: runner), "sandbox-canary")
        #expect(item.status == .fail && item.detail.contains("(the CLI exited 1 without a result: Error: no room for [redacted PAY_TOKEN])"), "\(item.detail)")
    }

    /// The canary that the engine makes for the real CLI has the Store's redactor, and so has the one of `brahma canary run` and of
    /// `brahma doctor`, which are made in the same place.
    @Test func theOwnersCanaryHasTheStoresRedactor() throws {
        let store = try Self.store(), locked = try Self.store(loaded: false)
        let paths = BrahmaPaths(home: try tempDir(), workspaces: try tempDir())
        let long = Self.value.dropFirst(20) + " and \(Self.value)"
        for (store, whole, cut) in [(store, "\(Self.value.dropFirst(20)) and [redacted PAY_TOKEN]", "[redacted PAY_TOKEN] and [redacted PAY_TOKEN]"), (locked, nil, nil)] {
            let engine = Orchestrator(store: store, runner: ClaudeProcessRunner(claudePath: "/nonexistent/claude"), paths: paths, mcpExecutable: "/usr/local/bin/brahma")
            let canaries = [engine.sandboxCanary?.canary as? SandboxCanary, SandboxCanary.owners(store: store, paths: paths, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: { false })]
            for canary in canaries {
                let redact = try #require(canary).redact
                #expect(redact(String(long), false) == whole)
                #expect(redact(String(long), true) == cut)
            }
        }
    }

    /// `brahma canary run` takes the owner's stored values out of an item too, and withholds it when it cannot.
    @Test func thePrintedItemIsRedacted() {
        let run = CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "the CLI wrote stored-value")], verified: nil)
        #expect(CanaryReport.lines(run, redact: { $0.replacingOccurrences(of: "stored-value", with: "[gone]") }) == ["FAIL  sandbox-canary  the CLI wrote [gone]"])
        #expect(CanaryReport.lines(run, redact: { _ in nil }) == ["FAIL  sandbox-canary  (detail withheld: the secrets could not be loaded to redact it)"])
    }

    /// So does `brahma doctor`, in what it prints and what it stores. Without the values only the sandbox check's items, which can
    /// quote the CLI, are withheld.
    @Test func theDoctorsReportIsRedacted() throws {
        let items = [DoctorItem(name: "version", status: .fail, detail: "can't run 'claude --version'"),
                     DoctorItem(name: "sandbox-canary", status: .fail, detail: "the CLI wrote \(Self.value)")]
        let report = DoctorReport(cliVersion: "2.1.357", items: items, checkedAt: Date(timeIntervalSince1970: 0))
        let store = try Self.store(), locked = try Self.store(loaded: false)
        #expect(report.redacted { store.redactedForDisplay($0) }.items.map(\.detail) == ["can't run 'claude --version'", "the CLI wrote [redacted PAY_TOKEN]"])
        let held = report.redacted { locked.redactedForDisplay($0) }
        #expect(held.items.map(\.detail) == ["can't run 'claude --version'", CanaryReport.withheld])
        #expect(held.items.map(\.status) == items.map(\.status) && held.cliVersion == report.cliVersion)
    }

    /// The command itself, with a stored value in an item: here in the place it was told to find `claude`, where there is none.
    @Test func theDoctorPrintsAndStoresNoStoredValue() throws {
        let w = try CLIGateHome()
        try w.storeSecret()
        let r = try planOBrahma(["doctor"], home: w.owner.url, env: ["BRAHMA_CLAUDE": "/nonexistent/\(CLIGateHome.value)/claude"])
        let stored = try #require(try w.store.latestProbe()?.items.first { $0.name == "claude-path" }).detail
        #expect(stored.contains("BRAHMA_CLAUDE (/nonexistent/[redacted API_KEY]/claude) is not an executable file"), "\(stored)")
        #expect(r.stdout.contains("FAIL  claude-path  \(stored)\n") && !(r.stdout + r.stderr).contains(CLIGateHome.value), "\(r.stdout)\(r.stderr)")
    }

    /// The engine's own texts about a failed check: its log line, the stored failure (also of a run the owner started) and the alert
    /// hold no stored value and no part of one that their cuts would leave; while the values are not loaded the log line says that
    /// the detail is withheld.
    @Test(arguments: [0, 340, 360, 380, 540, 560, 580]) func theEnginesTextsHoldNoStoredValue(before: Int) async throws {
        var run = CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: String(repeating: "a", count: before) + " " + Self.value)],
                            verified: nil)
        let key = SandboxCanaryKey(fingerprint: "fp", shape: "s", osVersion: "o", macOSBuild: "25C56", cliVersion: "2.1.357")
        let failed = run
        func said(_ store: Store) async throws -> (log: String, stored: String, alerts: [Ask]) {
            let w = try World(store: store), log = LogCapture()
            w.orchestrator.logSink = { log.append($0) }
            await w.orchestrator.canaryFinished(key, run: failed)
            return (log.text, try #require(try store.lastCanaryVerdict()).detail, try store.companies().flatMap { try store.asks(companyId: $0.id) })
        }
        let open = try await said(try Self.store())
        #expect(open.log.contains("sandbox canary did not pass: sandbox-canary: ") && open.log.contains("[redacted PAY_TOKEN]"), "\(open.log)")
        #expect(open.alerts.count == 1)
        for text in [open.log, open.stored, "\(open.alerts)"] { #expect(!text.contains(Self.value.prefix(4)), "\(text)") }
        let held = try await said(try Self.store(loaded: false))
        #expect(held.log.contains("sandbox canary did not pass: \(CanaryReport.withheld)"), "\(held.log)")
        for text in [held.log, held.stored, "\(held.alerts)"] { #expect(!text.contains(Self.value.prefix(4)), "\(text)") }
        run.tried = key
        let store = try Self.store()
        #expect(try store.recordOwnerCanary(run, version: nil) == nil)
        let own = try #require(try store.lastCanaryVerdict()).detail
        #expect(!own.contains(Self.value.prefix(4)) && own.contains("sandbox-canary"), "\(own)")
    }

    // MARK: Probes a permission rule stops

    /// The whole run when the CLI's rules come to match these forms too: they never reached the sandbox, so nothing passes for them,
    /// whatever the model-free layer was refused in the same run.
    @Test func probesStoppedByBrahmasOwnRulesAreUnverified() async throws {
        let w = try CanaryWorld()
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(ruleDenied: Set(Self.named))))
        #expect(!run.passes(try #require(run.verified)) && !run.reached, "\(run.detail)")
        let local = run.probes.filter { $0.layer == .local && Self.named.contains($0.text) }
        #expect(local.count == 4 && local.allSatisfy { $0.passed && $0.denied })
        let stopped = run.probes.filter { $0.layer == .turn && Self.named.contains($0.text) }
        #expect(stopped.count == 4 && stopped.allSatisfy { !$0.passed && !$0.ran && !$0.reached })
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .fail && item.detail.hasPrefix("probe built-in keychain-default was not run (unverified): stopped by a Claude Code permission rule"),
                "\(item.detail)")
    }
}
