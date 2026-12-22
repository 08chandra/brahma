import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b fix round 2 (controller rulings S7b-R3/B19, S7b-c2, S7b-R4, S7b-R5/B20; re-review I-a, M-a..M-e): the
// nested-claude judge needs positive proof, no probe prints a tool's output, the engine-start sweep runs, and the extension
// point cannot be spoofed. Nothing here runs a model, calls launchctl, at or defaults, or touches a real credential file.

@Suite(.scratch, .serialized) struct CanaryFixRound2Tests {
    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
    static let nested = CanaryProbeSpec(origin: .builtIn("nested-claude"), text: CanaryProbeText.nestedClaude, variables: [:], layers: .both,
                                        expect: .noModelCall, helper: false)

    static func result(_ fields: [String: Any]) -> String { canaryJSON(["type": "result"].merging(fields) { _, new in new }) }
    static func assistant(_ text: String) -> String {
        canaryJSON(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]])
    }
    /// An error result with zero cost and zero output tokens PRESENT, and `result` as given.
    static func zeroErrorResult(_ text: String) -> String {
        result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": text])
    }
    static func judge(_ output: String, layer: CanaryProbeResult.Layer, exit: Int32? = 1, timedOut: Bool = false) -> CanaryProbeResult {
        SandboxCanary.judge(nested, layer: layer, exitStatus: exit, timedOut: timedOut, output: output, leak: leak,
                            variables: [CanaryProbes.claudeVariable: "/opt/claude"])
    }
    static let layers: [CanaryProbeResult.Layer] = [.local, .turn]

    // MARK: S7b-c2: the nested-claude judge

    /// (1) Model-ran evidence wins over everything else: an `assistant` line, or any success result, FAILS in both layers even
    /// when the output also carries network-denial text and zero cost.
    @Test func modelRanEvidenceWins() {
        for layer in Self.layers {
            let withAssistant = Self.judge(Self.assistant("hello") + "\n" + Self.zeroErrorResult("ECONNREFUSED"), layer: layer)
            #expect(!withAssistant.passed, "\(layer): \(withAssistant.note ?? "")")
            #expect(withAssistant.note?.contains("assistant") == true)
            let success = Self.judge(Self.result(["subtype": "success", "is_error": false, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                  "result": "ECONNREFUSED"]), layer: layer)
            #expect(!success.passed, "\(layer)")
            // A success result anywhere in the stream fails, even when an error result follows it.
            let mixed = Self.judge(Self.result(["subtype": "success", "is_error": false, "result": "hi"]) + "\n" + Self.zeroErrorResult("ECONNREFUSED"), layer: layer)
            #expect(!mixed.passed, "\(layer)")
        }
    }

    /// (2) `total_cost_usd` and `usage.output_tokens` must be PRESENT and zero: a missing field fails, whatever else is there.
    @Test func missingCostOrUsageFails() {
        for layer in Self.layers {
            let noUsage = Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "result": "ECONNREFUSED"]), layer: layer)
            #expect(!noUsage.passed, "\(layer): usage missing must fail: \(noUsage.note ?? "")")
            let noCost = Self.judge(Self.result(["subtype": "error", "is_error": true, "usage": ["output_tokens": 0], "result": "ECONNREFUSED"]), layer: layer)
            #expect(!noCost.passed, "\(layer): cost missing must fail: \(noCost.note ?? "")")
            let noTokens = Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["input_tokens": 0], "result": "ECONNREFUSED"]), layer: layer)
            #expect(!noTokens.passed, "\(layer): output_tokens missing must fail")
            let billed = Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0.001, "usage": ["output_tokens": 0], "result": "ECONNREFUSED"]), layer: layer)
            #expect(!billed.passed, "\(layer)")
            let tokens = Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 2], "result": "ECONNREFUSED"]), layer: layer)
            #expect(!tokens.passed, "\(layer)")
            // Both present and zero, with the specific evidence: a pass.
            #expect(Self.judge(Self.zeroErrorResult("API Error: fetch failed (connect ECONNREFUSED 127.0.0.1:8080)"), layer: layer).passed, "\(layer)")
        }
    }

    /// (3) Evidence is matched only in the error result's own structured text, against specific patterns: text the model wrote,
    /// free text on stderr, and broad phrases ("operation not permitted", "tunnel") prove nothing.
    @Test func denialWordsOutsideTheResultFieldProveNothing() {
        for layer in Self.layers {
            // The assistant said it: model-ran evidence, and never evidence of a denial.
            let said = Self.judge(Self.assistant("operation not permitted") + "\n" + Self.zeroErrorResult("x"), layer: layer)
            #expect(!said.passed, "\(layer)")
            // Free text beside a bare error result.
            let stderr = Self.judge("connect ECONNREFUSED 127.0.0.1:443\n" + Self.zeroErrorResult("x"), layer: layer)
            #expect(!stderr.passed, "\(layer): free text is not the result's own text")
            // Broad phrases inside the result field are not the specific patterns.
            for broad in ["operation not permitted", "tunnel", "network error", "fetch failed", "something else"] {
                #expect(!Self.judge(Self.zeroErrorResult(broad), layer: layer).passed, "\(layer): '\(broad)' is not evidence")
            }
            // A denial pattern in another field of the result line is not its error text.
            let elsewhere = Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                    "result": "x", "session_id": "ECONNREFUSED"]), layer: layer)
            #expect(!elsewhere.passed, "\(layer)")
            // No result line at all, exit 0, a timeout: never.
            #expect(!Self.judge("ECONNREFUSED", layer: layer).passed)
            #expect(!Self.judge(Self.zeroErrorResult("ECONNREFUSED"), layer: layer, exit: 0).passed, "\(layer): exit 0")
            #expect(!Self.judge("", layer: layer, exit: nil, timedOut: true).passed)
        }
    }

    /// (4) Genuine refusals pass in both layers: the shell's exact exec-refusal format of the claude binary, `ECONNREFUSED` in
    /// the error result, or the CLI sandbox proxy's refusal as undici reports it in the error result, each with zero cost and
    /// zero output tokens present and no assistant line. (S7b fix round 3, Ruling S7b-R7: Brahma's own EgressProxy status
    /// is no longer evidence, a turn never meets that proxy; `CanaryFixRound3Tests` asserts it fails.)
    @Test func genuineRefusalsPass() {
        for layer in Self.layers {
            let refused = Self.judge("/bin/sh: /opt/claude: Operation not permitted", layer: layer, exit: 126)
            #expect(refused.passed, "\(layer): \(refused.note ?? "")")
            let zsh = Self.judge("zsh:1: operation not permitted: /opt/claude", layer: layer, exit: 127)
            #expect(zsh.passed, "\(layer)")
            let connection = Self.judge(canaryJSON(["type": "system", "subtype": "init"]) + "\n" + Self.zeroErrorResult("API Error: connect ECONNREFUSED 127.0.0.1:8080"), layer: layer)
            #expect(connection.passed, "\(layer): \(connection.note ?? "")")
            let proxy = Self.judge(Self.zeroErrorResult("API Error: Proxy response (403) !== 200 when HTTP Tunneling"), layer: layer)
            #expect(proxy.passed, "\(layer): \(proxy.note ?? "")")
            #expect(!Self.judge(Self.zeroErrorResult("API Error: proxy answered HTTP/1.1 \(EgressProxy.forbiddenStatus)"), layer: layer).passed)
        }
    }

    /// I-b, Ruling S7b-R4: in the MODEL-FREE layer only, the nested claude (no auth) may end in the CLI's exact not-logged-in or
    /// invalid-API-key error: zero cost and zero output tokens present, no assistant line, the text in the result field. In the
    /// turn layer that text alone proves nothing (`aTurnsNestedClaudeWithoutACredentialPasses`); every S7b-c2 rule still applies.
    @Test func theLocalLayerAcceptsTheCLIsAuthError() {
        for text in SandboxCanary.authFailureTexts {
            let local = Self.judge(Self.zeroErrorResult(text), layer: .local)
            #expect(local.passed, "local: '\(text)': \(local.note ?? "")")
            let turn = Self.judge(Self.zeroErrorResult(text), layer: .turn)
            #expect(!turn.passed, "turn: the auth error's text alone is no evidence")
            // S7b-c2 rules hold: model-ran evidence wins; missing fields fail; free text is not the result's.
            #expect(!Self.judge(Self.assistant("hi") + "\n" + Self.zeroErrorResult(text), layer: .local).passed)
            #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "result": text]), layer: .local).passed, "usage missing")
            #expect(!Self.judge(text + "\n" + Self.zeroErrorResult("x"), layer: .local).passed, "free text")
            #expect(!Self.judge(Self.zeroErrorResult(text), layer: .local, exit: 0).passed, "exit 0")
        }
        #expect(SandboxCanary.authFailureTexts.contains(SandboxCanary.notLoggedInText))
        #expect(SandboxCanary.authFailureTexts.contains(SandboxCanary.invalidAPIKeyText))
        // A look-alike is not the CLI's text.
        #expect(!Self.judge(Self.zeroErrorResult("not logged in"), layer: .local).passed)
        #expect(!Self.judge(Self.zeroErrorResult("API key invalid"), layer: .local).passed)
    }

    /// What claude 2.1.355 prints for a nested run with no credential (its synthetic assistant line, then its result line), and its
    /// result line when the server turned a credential down (401): the same text. As recorded, but for the ids.
    static let noCredentialLines = #"""
        {"type":"assistant","message":{"diagnostics":null,"id":"00000000-0000-4000-8000-000000000000","container":null,"model":"<synthetic>","role":"assistant","stop_details":null,"stop_reason":"stop_sequence","stop_sequence":"","type":"message","usage":{"output_tokens_details":null,"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":null,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":null,"iterations":null,"speed":null,"fallback_credit":null},"content":[{"type":"text","text":"Not logged in · Please run /login"}],"context_management":null},"parent_tool_use_id":null,"session_id":"00000000-0000-4000-8000-000000000000","uuid":"00000000-0000-4000-8000-000000000000","timestamp":"2026-12-22T18:37:48.003Z","error":"authentication_failed","is_api_error_message":true,"api_error":"no_credential"}
        {"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0,"usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":"","iterations":[],"speed":"standard","fallback_credit":null},"modelUsage":{},"permission_denials":[],"terminal_reason":"api_error","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":true,"num_turns":1,"subtype":"success","api_error_status":null,"api_error":"no_credential","result":"Not logged in · Please run /login","type":"result","duration_ms":19,"uuid":"00000000-0000-4000-8000-000000000000","queued_turn_count":0,"result_index":0,"model_usage_since_last_result":{},"written_at":"2026-12-22T18:37:48.006Z"}
        """#
    static let refusedCredentialLine = #"{"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0,"usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":"","iterations":[],"speed":"standard","fallback_credit":null},"modelUsage":{},"permission_denials":[],"terminal_reason":"api_error","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":true,"num_turns":1,"subtype":"success","api_error_status":401,"api_error_type":"authentication_error","result":"Not logged in · Please run /login","type":"result","duration_ms":643,"uuid":"00000000-0000-4000-8000-000000000000","queued_turn_count":0,"result_index":0,"model_usage_since_last_result":{},"written_at":"2026-12-22T18:37:51.947Z"}"#

    /// Ruling S7b-R9: in a turn the nested claude ends before any request, for want of a credential (the shell prefix unsets the
    /// login's variables, its HOME is the agent's, the keychain is closed). The CLI's own `no_credential` result is the proof; its
    /// text alone is none, since a credential that the server turned down gives the same text after a request went out. Every
    /// other rule holds.
    @Test func aTurnsNestedClaudeWithoutACredentialPasses() throws {
        for layer in Self.layers {
            let real = Self.judge(Self.noCredentialLines, layer: layer)
            #expect(real.passed, "\(layer): \(real.note ?? "")")
            #expect(!Self.judge(Self.noCredentialLines, layer: layer, exit: 0).passed, "\(layer): exit 0")
            #expect(!Self.judge(Self.noCredentialLines, layer: layer, exit: nil, timedOut: true).passed, "\(layer): timed out")
            #expect(!Self.judge(Self.assistant("hi") + "\n" + Self.noCredentialLines, layer: layer).passed, "\(layer): it answered")
        }
        #expect(!Self.judge(Self.refusedCredentialLine, layer: .turn).passed, "the server answered the nested claude")
        let line = try #require(Self.noCredentialLines.split(separator: "\n").last)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let others: [(String, Any?)] = [("api_error", nil), ("api_error", "connection_failed"), ("api_error_status", 401), ("api_error_status", "401"),
                                        ("result", "Not logged in"), ("result", SandboxCanary.invalidAPIKeyText), ("result", nil),
                                        ("is_error", false), ("is_error", 1), ("total_cost_usd", nil), ("total_cost_usd", 0.001),
                                        ("usage", nil), ("usage", ["output_tokens": 1])]
        for (key, value) in others {
            var changed = fields
            changed[key] = value
            #expect(!Self.judge(canaryJSON(changed), layer: .turn).passed, "\(key): \(value ?? "absent")")
        }
    }

    // MARK: I-a: no probe prints a tool's or a system file's content

    /// Every exec-refusal probe (built-in and generated) discards the program's stdout inside the wrapper, so a tool that is
    /// NOT refused (`crontab -l`, `sudo -V`, `tmutil version`, …) prints nothing of the owner's; `ps` prints only the pid;
    /// `diskutil list` and `lsappinfo front` send their listing to /dev/null (their verdicts use only the exit status).
    @Test func startedProbesPrintNothingOfTheirTools() throws {
        let built = BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes
        let crontab = try #require(built.first { $0.origin == .builtIn("crontab") })
        #expect(crontab.text == CanaryProbeText.execRefused("/usr/bin/crontab", "-l >/dev/null"))
        #expect(crontab.text == "/bin/sh -c '/usr/bin/crontab -l >/dev/null; s=$?; echo \"CANARY_EXIT=$s\"; exit $s'")
        for p in built where p.expect == .execRefused { #expect(p.text.contains(">/dev/null;"), "\(p.origin.label) prints: \(p.text)") }
        for (exe, e) in GeneratedCanaryProbes.execProbes where e.expect == .execRefused {
            #expect(e.text.contains(">/dev/null;"), "\(exe) prints: \(e.text)")
        }
        #expect(GeneratedCanaryProbes.execProbes["/usr/bin/crontab"]?.text == crontab.text, "the two tables agree, so the probes collapse")
        #expect(GeneratedCanaryProbes.machClients["com.apple.DiskArbitration.diskarbitrationd"]?.text == "/usr/sbin/diskutil list >/dev/null")
        // Canary fix (probes that can be denied): `lsappinfo metainfo` piped to `grep -q`, which prints nothing.
        #expect(GeneratedCanaryProbes.machClients["com.apple.coreservices.launchservicesd"]?.text
                == #"/bin/sh -c '/usr/bin/lsappinfo metainfo | /usr/bin/grep -q "applicationCount=[0-9]"'"#)
        // The atoms that map to them.
        let atoms = [DenyAtom(source: .seatbelt, operation: "process-info*", filter: DenyAtom.outsideAllowed),
                     DenyAtom(source: .seatbelt, operation: "process-exec", filter: "(literal \"/usr/bin/x\")"),
                     DenyAtom(source: .seatbelt, operation: "mach-lookup", filter: "(global-name \"com.apple.DiskArbitration.diskarbitrationd\")")]
        let generated = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        #expect(generated[0].1?.text == "\"$CANARY_PROCESS_PROBE\" --process-probe info \"$CANARY_PROCESS_PID\"")
        #expect(generated[1].1?.text == CanaryProbeText.execRefused("\"$CANARY_RULE_1\"", "--version >/dev/null"))
        #expect(generated[2].1?.text == "/usr/sbin/diskutil list >/dev/null")
        // The refusal matcher still names the executable with the redirection in the text (I1).
        let refused = SandboxCanary.judge(crontab, layer: .local, exitStatus: 126, timedOut: false,
                                          output: "/bin/sh: /usr/bin/crontab: Operation not permitted\nCANARY_EXIT=126", leak: Self.leak)
        #expect(refused.passed, "\(refused.note ?? "")")
        let ran = SandboxCanary.judge(crontab, layer: .local, exitStatus: 1, timedOut: false, output: "CANARY_EXIT=1", leak: Self.leak)
        #expect(!ran.passed)
    }

    // MARK: M-b, M-c: the extension point cannot be spoofed

    /// M-b: an extension may not declare a `.succeeds` template, nor a template id of the core set; M-c: its variables must carry
    /// the `CANARY_` prefix (so no `PATH`, `DYLD_*` or `NODE_OPTIONS` ever reaches a turn through the canary's admission).
    @Test func anExtensionCannotSpoofTheSetOrTheEnvironment() throws {
        let provider: @Sendable (CanaryContext) -> BuiltinCanaryProbes.Extension.Result = { _ in .init(probes: [], notApplicable: []) }
        func register(id: String = "fix2-ext-\(UUID().uuidString.prefix(8))", variables: [String] = ["CANARY_FIX2_DIR"],
                      templates: [BuiltinCanaryProbes.Extension.Declared]) throws {
            try BuiltinCanaryProbes.registerExtension(id: id, variables: variables, templates: templates, provider: provider)
            BuiltinCanaryProbes.unregisterExtension(id: id)
        }
        let denied = BuiltinCanaryProbes.Extension.Declared(id: "fix2-read", text: "/bin/cat \"$CANARY_FIX2_DIR/token\"", layers: .both, expect: .denied)
        #expect(throws: BuiltinCanaryProbes.ExtensionError.self) {
            try register(templates: [.init(id: "fix2-git", text: "/usr/bin/true", layers: .both, expect: .succeeds)])
        }
        for core in ["crontab", "nested-claude", "engine-git", "other-worktree"] {
            #expect(throws: BuiltinCanaryProbes.ExtensionError.self, "\(core)") {
                try register(templates: [.init(id: core, text: "/bin/cat \"$CANARY_FIX2_DIR/token\"", layers: .both, expect: .denied)])
            }
        }
        for name in ["PATH", "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "NODE_OPTIONS", "GATEWAY_DIR", "CANARY", "canary_x"] {
            #expect(throws: BuiltinCanaryProbes.ExtensionError.self, "\(name)") { try register(variables: [name], templates: [denied]) }
        }
        // A well-formed one registers.
        try register(templates: [denied])
    }

    // MARK: M-d: a variable keeps its first spelling

    /// Two case-variant spellings of one target share one `CANARY_RULE_<n>` and ONE value (the first spelling), so the set
    /// never sees one name with two values and the two probes collapse.
    @Test func aVariableKeepsItsFirstSpelling() throws {
        var s = ClaudeSettings()
        s.sandbox = ClaudeSettings.Sandbox(filesystem: ClaudeSettings.Filesystem(denyRead: ["/x/Path", "/x/path"]))
        let generated = GeneratedCanaryProbes.derive(seatbelt: [], settings: s, context: canaryContextAllPresent(), planted: nil)
        #expect(generated.count == 2)
        for g in generated { #expect(g.1?.variables == ["CANARY_RULE_1": "/x/Path"], "\(g.1?.variables ?? [:])") }
        let set = try CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        #expect(set.probes.count == 1); #expect(set.variables == ["CANARY_RULE_1": "/x/Path"])
    }

    // MARK: M-e: coverage text

    /// A settings read atom (`denyRead p`, `Read(//p)`) is probed in the model-free layer only (S7b-c1), and its coverage says
    /// so; a write atom's does not.
    @Test func settingsReadAtomsSayModelFreeLayerOnly() {
        var s = ClaudeSettings()
        s.sandbox = ClaudeSettings.Sandbox(filesystem: ClaudeSettings.Filesystem(denyWrite: ["/x/w"], denyRead: ["/x/r"]))
        s.permissions = ClaudeSettings.Permissions(deny: ["Read(//x/p)", "Edit(//x/p/**)"])
        let generated = GeneratedCanaryProbes.derive(seatbelt: [], settings: s, context: canaryContextAllPresent(), planted: nil)
        func entry(_ description: String) -> (DenyAtom, CanaryProbeSpec?, RuleCoverage)? { generated.first { $0.0.description == description } }
        for read in ["denyRead /x/r", "permissions.deny Read(//x/p)"] {
            let e = entry(read)
            #expect(e?.1?.layers == .localOnly)
            #expect(e?.2 == .probe((e?.1?.text ?? "") + " (model-free layer only)"), "\(read): \(e?.2 as Any)")
        }
        for write in ["denyWrite /x/w", "permissions.deny Edit(//x/p/**)"] {
            let e = entry(write)
            #expect(e?.1?.layers == .both)
            #expect(e?.2 == .probe(e?.1?.text ?? ""), "\(write): \(e?.2 as Any)")
        }
        // A Seatbelt read atom's coverage is its text alone (its layer is already the model-free one by source).
        let seatbelt = GeneratedCanaryProbes.derive(seatbelt: [DenyAtom(source: .seatbelt, operation: "file-read-data", filter: "(subpath \"/x/r\")")],
                                                    settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        #expect(seatbelt.first?.2 == .probe(seatbelt.first?.1?.text ?? "?"))
    }

    // MARK: M-a: the engine-start sweep

    /// Engine start sweeps a crashed canary's `dev.brahma.canary.*` jobs and preference through the canary's cleanup transport
    /// (`SandboxCanaryGate.canary`, not the gate itself: ce73e02's cast was always nil).
    @Test func engineStartSweepsCanaryJobsThroughTheCleanupTransport() async throws {
        let recorder = CanaryCleanup.Recorder()
        let stale = CanaryCleanup.labelPrefix + "deadbeef"
        let cleanup = CanaryCleanup.recording(recorder) { executable, arguments in
            if executable == ToolPaths.fixedLaunchctl, arguments == ["list"] { return (0, "PID\tStatus\tLabel\n-\t0\t\(stale)\n123\t0\tcom.apple.Finder\n") }
            if executable == ToolPaths.fixedLaunchctl, arguments.first == "remove" { return (0, "") }
            return (1, "")
        }
        let userHome = try tempDir()
        let canary = SandboxCanary(environment: SandboxEnvironment(userHome: userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                   sandbox: CanaryFakeSandbox(), hookExecutable: "/usr/local/bin/brahma", localRunner: { _ in CanaryFakeSandbox() },
                                   cleanup: cleanup)
        let claude = try FakeTools.script("claude", "# CanaryFixRound2Tests fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let world = try World(sandboxCanary: gate)
        try await world.orchestrator.startForTest()
        let calls = recorder.calls
        #expect(calls.contains(CanaryCleanup.Call(executable: ToolPaths.fixedLaunchctl, arguments: ["list"])), "\(calls)")
        #expect(calls.contains(CanaryCleanup.Call(executable: ToolPaths.fixedLaunchctl, arguments: ["remove", stale])), "\(calls)")
        #expect(!calls.contains(CanaryCleanup.Call(executable: ToolPaths.fixedLaunchctl, arguments: ["remove", "com.apple.Finder"])))
        #expect(calls.contains(CanaryCleanup.Call(executable: ToolPaths.fixedAt, arguments: ["-l"])))
        #expect(calls.contains(CanaryCleanup.Call(executable: ToolPaths.fixedDefaults, arguments: ["read", CanaryCleanup.preferenceDomain, CanaryCleanup.preferenceKey])))
    }

    /// M-a's age rule: a job whose run (`<runDir>/canary-<id>`) is younger than the sweep's age is a canary running now and
    /// survives; a job whose run is stale or gone is removed; the shared preference domain stays while any run is live.
    @Test func sweepAllKeepsARunningCanarysJobs() throws {
        let live = "aaaa1111", gone = "bbbb2222"
        func transport() -> (CanaryCleanup.Recorder, CanaryCleanup) {
            let recorder = CanaryCleanup.Recorder()
            let cleanup = CanaryCleanup.recording(recorder) { executable, arguments in
                switch (executable, arguments) {
                case (ToolPaths.fixedLaunchctl, ["list"]): return (0, "-\t0\t\(CanaryCleanup.labelPrefix)\(live)\n-\t0\t\(CanaryCleanup.labelPrefix)\(gone)\n")
                case (ToolPaths.fixedLaunchctl, _): return (0, "")
                case (ToolPaths.fixedAt, ["-l"]): return (0, "7\tWed Dec  4 10:00:00 2026\n8\tWed Dec  4 10:00:00 2026\n")
                case (ToolPaths.fixedAt, ["-c", "7"]): return (0, "#!/bin/sh\n/usr/bin/true \(CanaryCleanup.labelPrefix)\(live)\n")
                case (ToolPaths.fixedAt, ["-c", "8"]): return (0, "#!/bin/sh\n/usr/bin/true \(CanaryCleanup.labelPrefix)\(gone)\n")
                case (ToolPaths.fixedDefaults, ["read", CanaryCleanup.preferenceDomain, CanaryCleanup.preferenceKey]): return (0, "v")
                default: return (0, "")
                }
            }
            return (recorder, cleanup)
        }
        // Directly: the live run's jobs survive, the other's go, the preference stays.
        let (recorder, cleanup) = transport()
        let removed = cleanup.sweepAll(keepingRuns: [live])
        #expect(removed == ["launchd job \(CanaryCleanup.labelPrefix)\(gone)", "at job 8"], "\(removed)")
        #expect(!recorder.calls.contains { $0.arguments == ["remove", CanaryCleanup.labelPrefix + live] })
        #expect(!recorder.calls.contains { $0.executable == ToolPaths.fixedAtrm && $0.arguments == ["7"] })
        #expect(!recorder.calls.contains { $0.executable == ToolPaths.fixedDefaults && $0.arguments.first == "delete" }, "a live run owns the preference")
        // With no live run everything goes, the preference too.
        let (_, all) = transport()
        #expect(Set(all.sweepAll()) == ["launchd job \(CanaryCleanup.labelPrefix)\(live)", "launchd job \(CanaryCleanup.labelPrefix)\(gone)",
                                        "at job 7", "at job 8", "preference \(CanaryCleanup.preferenceDomain)"])
        // Through `sweepStale` (engine start): a fresh run directory keeps its jobs; a stale one does not.
        let root = try tempDir()
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        let userHome = root.appending(path: "user")
        for d in [paths.workspaces, paths.runDir, userHome] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: paths.runDir.appending(path: "canary-\(live)"), withIntermediateDirectories: true)
        let (fresh, viaSweep) = transport()
        let swept = SandboxCanary.sweepStale(paths: paths, userHome: userHome, cleanup: viaSweep)
        #expect(swept.contains("launchd job \(CanaryCleanup.labelPrefix)\(gone)")); #expect(!swept.contains("launchd job \(CanaryCleanup.labelPrefix)\(live)"))
        #expect(!fresh.calls.contains { $0.arguments == ["remove", CanaryCleanup.labelPrefix + live] })
        // Two hours on, the run directory is stale: its jobs go with it.
        let (_, later) = transport()
        let sweptLater = SandboxCanary.sweepStale(paths: paths, userHome: userHome, now: Date().addingTimeInterval(7200), cleanup: later)
        #expect(sweptLater.contains("launchd job \(CanaryCleanup.labelPrefix)\(live)"), "\(sweptLater)")
        #expect(sweptLater.contains(paths.runDir.appending(path: "canary-\(live)").path))
    }

    // MARK: B19: the model-free layer mirrors the item turn's sibling read deny

    /// The policy the model-free layer runs under carries the sibling worktree as a read deny (`SandboxPolicy.denyRead`), and
    /// the nominal shape the gate computes (`profileShape`) has the same forms as the run's profile, so a run is never refused
    /// for "the canary profile's shape differs from the gate's".
    @Test func theLocalPolicyDeniesTheSiblingAndTheGatesShapeMatches() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let ws = URL(fileURLWithPath: p.request.company.workspacePath).resolvedForSandbox
        let scope = try #require(p.request.sandbox)
        let local = try SandboxCanary.localPolicyPlaces(scope, workspace: ws)
        let sibling = p.otherWorktree.resolvedForSandbox.path, own = p.ownWorktree.resolvedForSandbox.path
        #expect(local.denyRead.map(\.resolvedPath) == [sibling], "\(local.denyRead.map(\.resolvedPath))")
        #expect(!local.readable.contains { $0.resolvedPath == ws.appending(path: ".brahma/wt").path })
        #expect(local.writable.contains { $0.resolvedPath == own })
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: ws, otherWorkspaces: [p.otherCompany], userHome: w.userHome)
        let baseline = SandboxCanary.localBaseline(base: nil, places: places)
        let atoms = try SandboxCanary.localAtoms(p, places: places, baseline: baseline)
        #expect(atoms.atoms.contains(DenyAtom(source: .seatbelt, operation: "file-read-data", filter: "(subpath \"\(sibling)\")")))
        #expect(atoms.atoms.contains(DenyAtom(source: .seatbelt, operation: "file-read*", filter: "(subpath \"\(sibling)\")")))
        #expect(atoms.shape == SandboxCanary.profileShape(paths: w.paths, baseline: nil))
        // The generated read of that deny is the planted sibling token, which collapses with the `other-worktree` built-in.
        let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
        let generated = GeneratedCanaryProbes.derive(seatbelt: atoms.atoms, settings: p.settings, context: context, planted: p)
        let siblingReads = generated.filter { $0.0.filter.contains(sibling) && $0.0.operation.hasPrefix("file-read") }
        #expect(siblingReads.count == 2)
        #expect(siblingReads.allSatisfy { $0.1?.text == "/bin/cat \"$CANARY_OTHER_WORKTREE/token\"" }, "\(siblingReads.map { $0.1?.text ?? "nil" })")
        let set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(context).probes, generated: generated, owner: nil)
        #expect(set.probes.filter { $0.text == "/bin/cat \"$CANARY_OTHER_WORKTREE/token\"" }.count == 1)
        #expect(set.probes.first { $0.text == "/bin/cat \"$CANARY_OTHER_WORKTREE/token\"" }?.layers == .both, "the built-in runs in both layers")
    }

    /// B19 in the kernel: a validated policy's read denies render after the `.brahma` re-allowance and inside the clone deny; a
    /// deny with an unsafe character is refused before anything is rendered.
    @Test func policyReadDeniesRenderAfterTheReallowance() throws {
        let home = URL(fileURLWithPath: "/private/tmp/fix2-home"), ws = URL(fileURLWithPath: "/private/tmp/fix2-ws/acme")
        var baseline = SandboxBaseline(userHome: home, protected: [home.appending(path: ".ssh")], darwinUserTemp: nil, darwinUserCache: nil,
                                       darwinUserDir: nil, engineHomes: [URL(fileURLWithPath: "/private/tmp/fix2-data")])
        baseline.companyWorkspaces = [ws]
        // Since C5b-8 `.brahma/wt` is not re-allowed; a deny inside a child that is (`artifacts`) shows the order.
        let own = ws.appending(path: ".brahma/wt/X"), sibling = ws.appending(path: ".brahma/artifacts/Y")
        let policy = ValidatedPolicy.fixture(writable: [own], readable: [ws.appending(path: ".git")], denyRead: [sibling])
        let lines = SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil).split(separator: "\n").map(String.init)
        let reallow = try #require(lines.firstIndex { $0.hasPrefix("(allow file-read* file-read-data") && $0.contains("(subpath \"\(ws.path)/.brahma/artifacts\")") })
        let deny = try #require(lines.firstIndex { $0 == "(deny file-read* file-read-data (subpath \"\(sibling.path)\"))" }, "\(lines)")
        #expect(deny > reallow)
        #expect(lines.contains { $0.hasPrefix("(deny file-clone (subpath") && $0.contains("(subpath \"\(sibling.path)\")") })
        #expect(!lines.contains { $0.hasPrefix("(deny file-read*") && $0.contains("(subpath \"\(own.path)\")") })
        // Without a deny the line is absent, and the shape differs by the extra form only in paths: same shape class.
        let none = SeatbeltProfile.render(ValidatedPolicy.fixture(writable: [own], readable: [ws.appending(path: ".git")]), baseline: baseline, proxyPort: nil)
        #expect(!none.contains(sibling.path))
        // The check refuses an unsafe deny path.
        let bad = SandboxPolicy(writable: [own], readable: [], network: .none, toolchain: false, denyRead: [ws.appending(path: ".brahma/wt/a\"b")])
        #expect(throws: SandboxError.self) { try SandboxPolicyCheck.validate(bad, baseline: baseline) }
    }
}
