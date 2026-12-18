import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 16, Review Focus 5 and spec §10 row 12 (3): a provider key never leaves the vault and the gateway's memory. One
/// gateway turn of an api-key company runs through the real `ClaudeProcessRunner` with `scripts/fake-claude.sh` as `claude`
/// (it calls the gateway with `curl`, reading `ANTHROPIC_BASE_URL`/`ANTHROPIC_API_KEY` as claude does, and records its argv
/// and environment), in front of a `FakeUpstream` (no network). Then `KeyLeakScan` looks for the key everywhere a turn leaves
/// something. Process tier: it spawns the fake and binds the gateway's loopback port.
@Suite(.scratch, .serialized, .processTier) struct GatewayKeyLeakTests {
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
        /// The gateway's HTTP status for the turn's own token after the turn ended (Ruling 84: "401").
        var tokenAfterTurn: String
        /// The turn's `CLAUDE_CODE_TMPDIR` (its private temp under `/private/tmp/b-<uid>`), scanned.
        var claudeTmp: String?
    }

    /// The value of `name` in the fake's recorded environment (the first turn's).
    static func recorded(_ name: String, in record: String) -> String? {
        record.split(separator: "\n").first { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    /// Ruling 84: the shared temp places a turn could write, scoped to this run. A turn-private directory (the turn's
    /// `CLAUDE_CODE_TMPDIR` under `/private/tmp/b-<uid>`, a `TMPDIR` that is not this test process's own) is scanned whole; in a
    /// shared one (this process's `TMPDIR`, `/private/tmp/b-<uid>`, `/tmp/claude-tool-results`) the entries named after this
    /// run's agent, session or turns, and (Ruling 90) every entry changed since the turn began (`since`, by modification
    /// time), so a file the turn wrote under any name is read; the user's older files are never read.
    static func tempRoots(record: String, markers: [String], since: Date) -> [URL] {
        var roots: [URL] = []
        let own = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path  // raw-temp-api: read-only, to tell the shared temp from a turn-private one
        func selected(_ dir: String) -> [URL] { Self.selected(in: dir, markers: markers, since: since) }
        if let tmp = recorded("CLAUDE_CODE_TMPDIR", in: record) { roots.append(URL(fileURLWithPath: tmp)) }
        roots += selected(SandboxEnvironment.defaultClaudeTmpRoot.path)  // raw-temp-api: read-only scan of the engine's shared claude temp root
        if let tmp = recorded("TMPDIR", in: record) {
            let path = URL(fileURLWithPath: tmp).resolvingSymlinksInPath().path
            // raw-temp-api: read-only scan of the shared system temp the turn may have written
            if path == own || path == "/private/tmp" || path == "/tmp" { roots += selected(path) } else { roots.append(URL(fileURLWithPath: path)) }
        }
        roots += selected("/tmp/claude-tool-results")  // raw-temp-api: read-only scan of claude's shared tool-results temp
        return roots
    }

    /// The entries of the shared place `dir` the scan reads: named after a marker, or a regular file (not a directory: a
    /// shared place's directories are other programs' — `/private/tmp/claude-501`, build trees — and change all the time)
    /// changed since `since`.
    static func selected(in dir: String, markers: [String], since: Date) -> [URL] {
        let base = URL(fileURLWithPath: dir).resolvingSymlinksInPath()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        return names.map { base.appending(path: $0) }.filter { entry in
            let name = entry.lastPathComponent
            if markers.contains(where: { !$0.isEmpty && name.contains($0) }) { return true }
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { return false }
            return values?.contentModificationDate.map { $0 >= since } ?? false
        }
    }

    /// The gateway's HTTP status for a Messages request with `token`.
    static func gatewayStatus(baseURL: String, token: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "-m", "10", "--noproxy", "*", "-o", "/dev/null", "-w", "%{http_code}", "-X", "POST",
                       (baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL) + "/v1/messages",
                       "-H", "x-api-key: \(token)", "-H", "anthropic-version: 2023-06-01", "-H", "content-type: application/json",
                       "--data", #"{"model":"claude-sonnet-5-5","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}"#]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        TestReap.wait(p, limit: TestReap.runLimit)
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    /// One gateway turn of an api-key Sandboxed company whose key is `key`; returns what the scan found. Sandboxed because the
    /// real runner compiles a Workspace/Full gateway turn only with its shell prefix in the owner's real cache area
    /// (`GatewayShellPrefix.area`, X1-42), which a test must not write; the gateway config dir, token and environment are the
    /// same on every profile.
    static func turn(key: String, leak: Bool, upstream401: Bool = false) async throws -> Outcome {
        // Ruling 90: shared temp entries changed from here on are the turn's to scan (one second back: coarse mtimes).
        let began = Date().addingTimeInterval(-1)
        let root = try tempDir()
        let dbDir = root.appending(path: "db")
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let store = try Store(path: dbDir.appending(path: "brahma.sqlite").path, migrations: .apply)
        let vault = MemoryVault()
        // Ruling 84: a provider that refuses the key and echoes it in its error body.
        let refused = FakeUpstream.json(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key: "#
                                        + key + #""}}"#)
        let upstream = FakeUpstream([upstream401 ? refused : ok])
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
        // The engine's own claude temp root (`/private/tmp/b-<uid>`), so the turn has the private temp a real one has.
        let world = try World(store: store, vault: vault, gateway: gateway, runner: runner,
                              claudeTmpRoot: SandboxEnvironment.defaultClaudeTmpRoot)
        world.orchestrator.logSink = { log.append($0) }
        try await world.orchestrator.startForTest()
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
        let recorded = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
        // Ruling 84: the turn's own token is refused once the turn ended.
        var tokenAfterTurn = "no token recorded"
        if let token = Self.recorded("ANTHROPIC_API_KEY", in: recorded), let base = Self.recorded("ANTHROPIC_BASE_URL", in: recorded) {
            tokenAfterTurn = try Self.gatewayStatus(baseURL: base, token: token)
        }
        await world.orchestrator.shutdown(bound: .seconds(10))

        let turns = (try? world.turns(eng)) ?? []
        let markers = [eng.id, eng.sessionId] + turns.map(\.id)
        let claudeTmp = Self.recorded("CLAUDE_CODE_TMPDIR", in: recorded)
        defer {
            // The turn's private temp (named for this test's workspace) goes with the test.
            if let claudeTmp, URL(fileURLWithPath: claudeTmp).deletingLastPathComponent().path == SandboxEnvironment.defaultClaudeTmpRoot.path {
                try? FileManager.default.removeItem(atPath: claudeTmp)
            }
        }
        let hits = KeyLeakScan.scan(home: world.paths.home, runDir: world.paths.runDir, db: store, needle: key,
                                    roots: [world.paths.workspaces, world.userHome, dbDir] + Self.tempRoots(record: recorded, markers: markers, since: began),
                                    extra: ["the fake's recorded argv and environment": recorded, "the engine log": log.text])
        let sawKey = upstream.requests.contains { $0.headers.values.contains { $0.contains(key) } }
        return Outcome(hits: hits, upstreamSawKey: sawKey, record: recorded, outcome: turns.last?.outcome,
                       log: log.text + "\nturn summary: " + (turns.last?.summary ?? "none"), tokenAfterTurn: tokenAfterTurn,
                       claudeTmp: claudeTmp)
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
        #expect(o.tokenAfterTurn == "401", "the turn's token after the turn: \(o.tokenAfterTurn)")
        #expect(o.claudeTmp?.hasPrefix(SandboxEnvironment.defaultClaudeTmpRoot.path + "/") == true, "\(o.claudeTmp ?? "no CLAUDE_CODE_TMPDIR")")
    }

    /// Ruling 84: a provider that refuses the key with a 401 whose body echoes it: the echo reaches no transcript (the fake keeps
    /// the gateway's reply in its session file), no log, no column, nowhere.
    @Test(.timeLimit(.minutes(4))) func anUpstream401EchoingTheKeyLeavesItNowhere() async throws {
        let key = Self.randomKey()
        let o = try await Self.turn(key: key, leak: false, upstream401: true)
        #expect(o.upstreamSawKey, "the request reached the provider on the company's key")
        #expect(o.record.contains("gateway-reply:") && o.record.contains("authentication_error"), "\(o.record.suffix(600))")
        #expect(o.hits.isEmpty, "the key was found: \(o.hits)")
        #expect(o.tokenAfterTurn == "401", "the turn's token after the turn: \(o.tokenAfterTurn)")
    }

    /// The scan's positive control: the same turn with a deliberately broken compile that puts the key in the turn's
    /// environment is caught (in the fake's recorded environment).
    @Test(.timeLimit(.minutes(4))) func scanFindsAKeyPutInTheEnvironment() async throws {
        let key = Self.randomKey()
        let o = try await Self.turn(key: key, leak: true)
        #expect(o.hits.contains("the fake's recorded argv and environment"), "\(o.hits)")
    }

    /// Ruling 90: in a shared temp place, an entry the turn wrote under a name the scan cannot predict is selected by its
    /// modification time; an older one is not read.
    @Test func sharedTempEntriesSelectedByModificationTime() throws {
        let shared = try tempDir()
        let fresh = shared.appending(path: "unpredictable-name.txt"), old = shared.appending(path: "owners-old-file.txt")
        try Data("x".utf8).write(to: fresh)
        try Data("y".utf8).write(to: old)
        let then = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(-60)], ofItemAtPath: old.path)
        // A directory changed since then is another program's, not selected by time.
        try FileManager.default.createDirectory(at: shared.appending(path: "someones-build"), withIntermediateDirectories: true)
        let named = shared.appending(path: "x-agent-zzz-y")
        try Data("z".utf8).write(to: named)
        try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(-60)], ofItemAtPath: named.path)
        let selected = Self.selected(in: shared.path, markers: ["agent-zzz"], since: then).map(\.lastPathComponent).sorted()
        #expect(selected == ["unpredictable-name.txt", "x-agent-zzz-y"], "\(selected)")
    }

    /// Ruling 90 (gzip carry): a gzip file holding the key is found; a gzip file that does not decode, and a zstd file, are
    /// unscannable (a hit); a clean gzip file is not a hit.
    @Test func scanDecodesCompressedFiles() throws {
        let key = Self.randomKey()
        let root = try tempDir()
        let home = root.appending(path: "home"), run = root.appending(path: "run")
        for d in [home, run] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        func gzip(_ text: String) throws -> Data {
            let deflated = try (Data(text.utf8) as NSData).compressed(using: .zlib) as Data
            return Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03]) + deflated + Data(repeating: 0, count: 8)
        }
        try gzip("clean text, nothing here").write(to: home.appending(path: "clean.gz"))
        #expect(KeyLeakScan.scan(home: home, runDir: run, db: try Store.inMemory(), needle: key).isEmpty)
        try gzip("session \(key) end").write(to: home.appending(path: "leak.gz"))
        try Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03, 0xff, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0]).write(to: run.appending(path: "broken.gz"))
        try Data([0x28, 0xb5, 0x2f, 0xfd, 1, 2, 3]).write(to: run.appending(path: "x.zst"))
        let hits = KeyLeakScan.scan(home: home, runDir: run, db: try Store.inMemory(), needle: key)
        #expect(hits.contains { $0.hasPrefix("file ") && $0.hasSuffix("leak.gz (compressed)") }, "\(hits)")
        #expect(hits.contains { $0.hasPrefix("unscannable ") && $0.hasSuffix("broken.gz") }, "\(hits)")
        #expect(hits.contains { $0.hasPrefix("unscannable ") && $0.hasSuffix("x.zst") }, "\(hits)")
        #expect(!hits.contains { $0.contains("clean.gz") }, "\(hits)")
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
        // Ruling 84: base64 at each of the three offsets, and any 16-character piece.
        for offset in 0..<3 {
            let encoded = (Data(repeating: 0x7a, count: offset) + Data(key.utf8) + Data("tail".utf8)).base64EncodedString()
            let found = KeyLeakScan.scan(home: home, runDir: run, db: try Store.inMemory(), needle: key, extra: ["b64": "Authorization: Basic \(encoded)"])
            #expect(found.contains("b64"), "base64 at offset \(offset) not found: \(encoded)")
        }
        let piece = String(Array(key)[20..<36])
        #expect(KeyLeakScan.scan(home: home, runDir: run, db: try Store.inMemory(), needle: key, extra: ["piece": "…\(piece)…"]).contains("piece"))
        #expect(KeyLeakScan.scan(home: home, runDir: run, db: try Store.inMemory(), needle: key,
                                 extra: ["short": String(piece.prefix(15))]).contains("short") == false)
    }
}
