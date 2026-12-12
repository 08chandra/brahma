import Testing
import Foundation
import GRDB
@testable import BrahmaCore

/// Plan X1 Task 16, Review Focus 5 and spec §10 row 12 (3): a provider key never leaves the vault and the gateway's memory. One
/// gateway turn of an api-key company runs through the real `ClaudeProcessRunner` with `scripts/fake-claude.sh` as `claude`
/// (it calls the gateway with `curl`, reading `ANTHROPIC_BASE_URL`/`ANTHROPIC_API_KEY` as claude does, and records its argv
/// and environment), in front of a `FakeUpstream` (no network). Then `KeyLeakScan` looks for the key everywhere a turn leaves
/// something. Process tier: it spawns the fake and binds the gateway's loopback port.
@Suite(.scratch, .serialized) struct GatewayKeyLeakTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let ok = FakeUpstream.json(200, #"{"type":"message","usage":{"input_tokens":100,"output_tokens":20}}"#)

    /// `sk-test-` and 40 random characters, fresh per run.
    static func randomKey() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return "sk-test-" + String((0..<40).map { _ in alphabet.randomElement()! })
    }

    /// Wraps the real runner; `leak` (the positive control's deliberately broken compile) puts the key into the turn's
    /// environment.
    struct LeakingRunner: TurnRunning {
        let inner: ClaudeProcessRunner
        let leak: String?
        func run(_ request: TurnRequest) -> AsyncThrowingStream<StreamEvent, Error> {
            var r = request
            if let leak { r.secrets["LEAKED_PROVIDER_KEY"] = leak }
            return inner.run(r)
        }
        func waitForChildren() async { await inner.waitForChildren() }
        func waitForTurnProcesses(agentId: String, records: URL) async throws -> TurnLeftovers {
            try await inner.waitForTurnProcesses(agentId: agentId, records: records)
        }
    }

    struct Outcome {
        var hits: [String]
        var upstreamSawKey: Bool
        var record: String
        var outcome: TurnOutcome?
        var log: String
    }

    /// One gateway turn of an api-key Sandboxed company whose key is `key`; returns what the scan found. Sandboxed because the
    /// real runner compiles a Workspace/Full gateway turn only with its shell prefix in the owner's real cache area
    /// (`GatewayShellPrefix.area`, X1-42), which a test must not write; the gateway config dir, token and environment are the
    /// same on every profile.
    static func turn(key: String, leak: Bool) async throws -> Outcome {
        let root = try tempDir()
        let dbDir = root.appending(path: "db")
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let store = try Store(path: dbDir.appending(path: "brahma.sqlite").path)
        let vault = MemoryVault()
        let upstream = FakeUpstream([ok])
        let log = LogCapture()
        let meter = GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { Date() })
        let model = ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                                 isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                                 alert: ModelGateway.engineAlerts(store: store, log: { log.append($0 + "\n") }), upstream: upstream,
                                 vault: vault, meter: meter)
        let gateway = try EngineGateway.start(model)
        defer { gateway.gateway.stop() }
        let fake = repo.appending(path: "scripts/fake-claude.sh")
        let runner = LeakingRunner(inner: ClaudeProcessRunner(claudePath: fake.path, maxTurnDuration: .seconds(120)), leak: leak ? key : nil)
        let world = try World(store: store, vault: vault, gateway: gateway, runner: runner)
        world.orchestrator.logSink = { log.append($0) }
        try await world.orchestrator.start()
        let record = root.appending(path: "fake-claude.record")
        try FileManager.default.createDirectory(at: world.paths.home, withIntermediateDirectories: true)
        try "FAKE_CLAUDE_RECORD='\(record.path)'\n".write(to: world.paths.home.appending(path: "fake-claude.env"), atomically: true, encoding: .utf8)

        let c = try world.company("Acme", profile: .sandboxed)
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
        try vault.set(companyId: c.id, name: Provider.anthropicKeyName, value: key)
        try store.setBillingMode(.apiKey, companyId: c.id)
        let eng = try world.hire(c, "eng")
        try world.dm(c, eng)
        await world.orchestrator.tick()
        #expect(await eventually(within: 120) { ((try? world.turns(eng))?.last?.outcome).map { $0 != .inProgress } ?? false },
                "the gateway turn never ended")
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        await world.orchestrator.shutdown(bound: .seconds(10))

        let recorded = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
        let hits = KeyLeakScan.scan(home: world.paths.home, runDir: world.paths.runDir, db: store, needle: key,
                                    roots: [world.paths.workspaces, world.userHome, dbDir],
                                    extra: ["the fake's recorded argv and environment": recorded, "the engine log": log.text])
        let sawKey = upstream.requests.contains { $0.headers.values.contains { $0.contains(key) } }
        return Outcome(hits: hits, upstreamSawKey: sawKey, record: recorded, outcome: try world.turns(eng).last?.outcome,
                       log: log.text + "\nturn summary: " + ((try? world.turns(eng).last?.summary) ?? "none"))
    }

    /// A gateway turn leaves the key nowhere: not in the fake's environment or argv, any file under the data home (run dir,
    /// gateway config dir and its transcript), the workspace (the agent's home and lab), the owner's home (the gateway prefix
    /// area), the database's files or any text column of any table, nor the engine log. The provider did receive it (the
    /// turn really went through the gateway on the key).
    @Test(.timeLimit(.minutes(4))) func keyNowhereAfterTurn() async throws {
        let key = Self.randomKey()
        let o = try await Self.turn(key: key, leak: false)
        #expect(o.outcome == .succeeded, "\(o.outcome.map { "\($0)" } ?? "no turn"): \(o.log.suffix(2000))")
        #expect(o.record.contains("ANTHROPIC_BASE_URL=http://127.0.0.1:"), "the fake ran as a gateway turn: \(o.record.prefix(400))")
        #expect(o.upstreamSawKey, "the request reached the provider on the company's key")
        #expect(o.hits.isEmpty, "the key was found: \(o.hits)")
    }

    /// The scan's positive control: the same turn with a deliberately broken compile that puts the key in the turn's
    /// environment is caught (in the fake's recorded environment).
    @Test(.timeLimit(.minutes(4))) func scanFindsAKeyPutInTheEnvironment() async throws {
        let key = Self.randomKey()
        let o = try await Self.turn(key: key, leak: true)
        #expect(o.hits.contains("the fake's recorded argv and environment"), "\(o.hits)")
    }

    /// The scan itself: each place it covers is found, in the raw and the percent-encoded form.
    @Test func scanCoversFilesColumnsAndExtras() throws {
        let key = Self.randomKey()
        let root = try tempDir()
        let home = root.appending(path: "home"), run = root.appending(path: "run")
        for d in [home, run] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let store = try Store.inMemory()
        #expect(KeyLeakScan.scan(home: home, runDir: run, db: store, needle: key).isEmpty)
        try Data("x \(key) y".utf8).write(to: run.appending(path: "a.log"))
        try Data("q=\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)".utf8).write(to: home.appending(path: "b.txt"))
        let c = try store.createCompany(name: "Acme", goal: "goal \(key)", workspacesRoot: root.appending(path: "ws"))
        let hits = KeyLeakScan.scan(home: home, runDir: run, db: store, needle: key, extra: ["log": "line \(key)", "clean": "nothing"])
        #expect(hits.contains { $0.hasSuffix("a.log") } && hits.contains { $0.hasSuffix("b.txt") })
        #expect(hits.contains("db company.goal") && hits.contains("log") && !hits.contains("clean"), "\(hits) \(c.id)")
    }
}
