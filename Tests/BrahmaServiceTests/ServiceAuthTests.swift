import Testing
import Foundation
import BrahmaModel
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Who may ask the service what (spec §6.4.4, D-R11 items 3–5; ruling 12's table).
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct ServiceAuthTests {
    @Test func mutationWithoutProofRefused() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let client = h.client()
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(Shutdown(mode: .now)) }
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(Shutdown(mode: .now), ownerKey: Data("not the key".utf8)) }
        #expect(try await client.status().state == .running)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// Item 4: a peer descending from a running turn's leader is refused even with the owner's proof (here the test process
    /// itself is named a leader). `status` still answers.
    @Test func peerUnderTurnLeaderRefused() async throws {
        let h = try ServiceHarness()
        var deps = h.deps()
        deps.turnLeaders = { _, _ in [getpid()] }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let client = h.client()
        await #expect(throws: WireError.self) { try await client.send(Recheck(), ownerKey: h.ownerKey) }
        do {
            _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        } catch let refusal as WireError {
            #expect("\(refusal)".contains("inside an agent turn"))
        }
        #expect(try await client.status().state == .running)
        await client.close()
        await h.service.shutdown(exitCode: 0)
    }

    /// Ruling 21: with the Store closed (`failed`), the leaders come from the turn records alone, and leaders that cannot be
    /// read refuse every request that needs a proof (fail closed).
    @Test func peerUnderTurnLeaderRefusedWhileStoreClosed() async throws {
        let h = try ServiceHarness()
        let storeSeen = Counter(), unreadable = Counter()
        var deps = h.deps(doctor: { _ in failingReport })
        deps.turnLeaders = { _, store in
            if store != nil { storeSeen.next() }
            if unreadable.value > 0 { throw UnsafeEngineFile(path: "turns", problem: "cannot be listed") }
            return [getpid()]
        }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let client = h.client()
        await #expect(throws: WireError.self) { try await client.send(Recheck(), ownerKey: h.ownerKey) }
        unreadable.next()
        do {
            _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
            Issue.record("a Recheck passed with unreadable turn leaders")
        } catch let refusal as WireError {
            #expect("\(refusal)".contains("can't read which agent turns are running"))
        }
        #expect(try await client.status().state.isUnhealthy)
        #expect(storeSeen.value == 0, "the open Store is never read while the engine is not running")
        await client.close()
        await h.service.shutdown(exitCode: 0)
    }

    @Test func wrongUidRefused() async throws {
        let h = try ServiceHarness()
        var deps = h.deps()
        deps.peer = FakePeer(uid: getuid() + 1)
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let client = h.client()
        do {
            _ = try await client.status()
            Issue.record("a peer of another user was served")
        } catch let refusal as WireError {
            #expect(refusal == .refused("the engine serves only its own user"))
        }
        await client.close()
        await h.service.shutdown(exitCode: 0)
    }

    @Test func statusNeedsNoProof() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        for role in [ClientRole.app, .cli, .suspender] {
            let client = h.client(role: role)
            #expect(try await client.status().state == .running)
            await client.close()
        }
        #expect(try await h.stop() == 0)
    }

    /// A request id is good once per connection: a repeated (or lower) id is refused, whatever its proof.
    @Test func replayedIdRefused() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let wire = try WireConnection.connect(h.paths)
        defer { wire.close() }
        try wire.write(try RequestCodec.envelope(Hello(role: .app, build: h.build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
        let welcome = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10)))))
        let recheck = try RequestCodec.envelope(Recheck(), id: 5, ownerKey: h.ownerKey, nonce: welcome.nonce)
        try wire.write(recheck)
        _ = try RequestCodec.response(try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10)))), to: Recheck.self)
        for replay in [recheck, try RequestCodec.envelope(Recheck(), id: 4, ownerKey: h.ownerKey, nonce: welcome.nonce)] {
            try wire.write(replay)
            let answer = try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10))))
            #expect(throws: WireError.refused("that request id was already used on this connection")) {
                try RequestCodec.response(answer, to: Recheck.self)
            }
        }
        #expect(try await h.stop() == 0)
    }

    /// SVC-4 security review (strict decoding): a request whose body has a key its type does not know is refused, even
    /// with a good proof over that body; nothing runs.
    @Test func unknownBodyKeyRefused() async throws {
        let h = try ServiceHarness()
        let loads = Counter()
        var deps = h.deps()
        deps.loadSecrets = { _, _ in loads.next() }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let wire = try WireConnection.connect(h.paths)
        defer { wire.close() }
        try wire.write(try RequestCodec.envelope(Hello(role: .app, build: h.build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
        let welcome = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10)))))
        let body = JSONValue.object(["interactive": .bool(false), "andAlso": .string("more")])
        let proof = OwnerProof.make(key: h.ownerKey, nonce: welcome.nonce, type: LoadSecrets.type, id: 2,
                                    body: try Envelope.canonicalBytes(body)).base64EncodedString()
        try wire.write(Envelope(id: 2, kind: .request, type: LoadSecrets.type, body: body, proof: proof))
        let answer = try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10))))
        #expect(throws: WireError.refused("malformed request")) { try RequestCodec.response(answer, to: LoadSecrets.self) }
        #expect(loads.value == 0)
        #expect(try await h.stop() == 0)
    }

    /// SVC-4 fix-check: a `Hello` of another wire version is answered with `protocolMismatch`, then the connection ends.
    @Test func otherVersionHelloGetsProtocolMismatch() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let wire = try WireConnection.connect(h.paths)
        defer { wire.close() }
        try wire.write(Envelope(v: WireProtocol.version + 1, id: 1, kind: .request, type: Hello.type, body: .object(["future": .bool(true)])))
        let answer = try #require(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10))))
        #expect(answer.type == WireError.type)
        #expect(try answer.decode(WireError.self) == .protocolMismatch(engine: WireProtocol.version, client: WireProtocol.version + 1))
        #expect(try wire.read(until: AwakeTime.now.advanced(by: .seconds(10))) == nil, "then the connection ends")
        #expect(try await h.stop() == 0)
    }

    @Test func loadSecretsNeedsProof() async throws {
        let h = try ServiceHarness()
        let loads = Counter()
        var deps = h.deps()
        deps.loadSecrets = { _, _ in loads.next() }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let client = h.client()
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(LoadSecrets(interactive: true)) }
        #expect(loads.value == 0)
        _ = try await client.send(LoadSecrets(interactive: true), ownerKey: h.ownerKey)
        #expect(loads.value == 1)
        // Only the app loads secrets (ruling 12): the CLI's proof does not make it its request.
        let cli = h.client(role: .cli)
        await #expect(throws: WireError.self) { try await cli.send(LoadSecrets(interactive: false), ownerKey: h.ownerKey) }
        #expect(loads.value == 1)
        await cli.close()
        await client.close()
        #expect(try await h.stop() == 0)
    }

    @Test func logSubscribeNeedsProof() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let client = h.client()
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(Subscribe(streams: [.log])) }
        _ = try await client.send(Subscribe(streams: [.state]))   // the state stream needs none
        _ = try await client.send(Subscribe(streams: [.log, .state]), ownerKey: h.ownerKey)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    @Test func nudgeIsRateLimited() throws {
        let connection = ServiceConnection(wire: WireConnection.accepted(-1))
        let start = Duration.seconds(100)
        let first = (0..<RequestPolicy.nudgesPerSecond).map { connection.admitNudge(now: start + .milliseconds($0 * 10)) }
        #expect(first.allSatisfy { $0 })
        #expect(!connection.admitNudge(now: start + .milliseconds(500)), "past \(RequestPolicy.nudgesPerSecond) a second: dropped")
        #expect(connection.admitNudge(now: start + .milliseconds(1001)), "a second later there is room again")
    }

    /// Every row of `RequestPolicy.table` under every state, build and role: the verdict is the table's column.
    @Test func policyTableEnforced() {
        func expected(_ allowance: RequestPolicy.Allowance) -> PeerAuth.Verdict? {
            switch allowance {
            case .served, .notCompared: nil
            case .refused: .refuse(.refused(""))
            case .ignored: .ignore
            case .acknowledgedAtOnce: .acknowledgeAtOnce
            case .stacks, .sameHolderOnly, .deferredUntilResume, .renewalOnly: .serveUnder(allowance)
            }
        }
        func same(_ a: PeerAuth.Verdict, _ b: PeerAuth.Verdict) -> Bool {
            if case .refuse = a, case .refuse = b { return true }
            return a == b
        }
        let states: [ServiceState] = [.running, .doctoring, .failed("x"), .crashLoop, .waitingForLock(pid: 7), .suspended(reason: "r")]
        var checked = 0
        for row in RequestPolicy.table {
            for state in states {
                for mismatch in [false, true] {
                    for role in ClientRole.allCases {
                        for (present, proof) in [(false, false), (true, false), (true, true)] {
                            for underTurn in [false, true] {
                                var asked = false
                                let verdict = PeerAuth.decide(
                                    row: row, role: role, state: state, buildMismatch: mismatch, hasProof: present,
                                    notUnderTurn: { asked = true; return underTurn ? .failure(.refused("turn")) : .success(()) },
                                    proofOK: { asked = true; return proof })
                                let want: PeerAuth.Verdict
                                if !row.roles.contains(role) {
                                    want = .refuse(.refused(""))
                                } else if row.proof == .required, !present {
                                    // SVC-5 review fix 3: no proof at all is refused before anything is read.
                                    want = .refuse(.ownerProofRequired)
                                    #expect(!asked, "\(row.key): the leaders or the key were read for a request with no proof")
                                } else if row.proof == .required, underTurn {
                                    want = .refuse(.refused("turn"))
                                } else if row.proof == .required, !proof {
                                    want = .refuse(.ownerProofRequired)
                                } else if mismatch, let v = expected(row.underBuildMismatch) {
                                    want = v
                                } else if state.isUnhealthy, let v = expected(row.whenUnhealthy) {
                                    want = v
                                } else if case .suspended = state, let v = expected(row.whileSuspended) {
                                    want = v
                                } else {
                                    want = .serve
                                }
                                #expect(same(verdict, want), "\(row.key) \(state) mismatch=\(mismatch) \(role) present=\(present) proof=\(proof) turn=\(underTurn)")
                                if case .refuse(.ownerProofRequired) = want { #expect(verdict == want) }
                                checked += 1
                            }
                        }
                    }
                }
            }
        }
        #expect(checked == RequestPolicy.table.count * states.count * 2 * ClientRole.allCases.count * 6)
    }

    /// The client sends a proof only to the process `service.lock` names: a socket answered by another refuses at connect.
    @Test func clientRefusesForeignServer() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        // The record rewritten in place (the service keeps its lock on the same file) to name another process.
        let handle = try FileHandle(forWritingTo: h.paths.serviceLock)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: try ServiceLockRecord(pid: 1, startTime: 0).encoded())
        try handle.close()
        let client = h.client()
        do {
            _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
            Issue.record("a proof went to a process service.lock does not name")
        } catch let refusal as EngineClientError {
            if case .untrustedPeer = refusal {} else { Issue.record("refused as \(refusal)") }
        }
        await client.close()
        await h.service.shutdown(exitCode: 0)
    }

    /// The SVC-5 security re-check (a): the peer is held to the start time read at `Hello`; a pid whose start differs now (it
    /// exited and was reused, or the writer forked and exited) is refused. Turn ancestry is checked on the `Hello` snapshot
    /// and on today's chain.
    @Test func peerHeldToItsHelloStartTime() throws {
        let peer = PeerIdentity(uid: getuid(), pid: getpid(), pidVersion: 0)
        let start = try #require(ProcessTable.entry(getpid())?.start)
        func refused(_ now: (pid_t) -> Double?) -> Bool {
            if case .failure(.refused("the process that connected is gone")) = PeerAuth.samePeer(peer, start: start, now: now) { return true }
            return false
        }
        #expect(!refused { ProcessTable.entry($0)?.start })
        #expect(refused { _ in start + 1 }, "another process now has the pid")
        #expect(refused { _ in nil }, "the pid is gone")
        // A turn leader in the Hello's snapshot is refused even when today's chain no longer holds it (reparented).
        let leader: Int32 = 999_999
        if case .success = PeerAuth.notUnderTurn(peerPid: getpid(), helloAncestors: [getpid(), leader], leaders: { [leader] }) {
            Issue.record("the Hello's ancestry held a running turn's leader")
        }
        if case .failure = PeerAuth.notUnderTurn(peerPid: getpid(), helloAncestors: [getpid()], leaders: { [leader] }) {
            Issue.record("no leader in either chain")
        }
    }

    /// A first frame that nests deeper than the engine reads ends its connection, not the engine.
    @Test func deepFrameClosesOnlyItsConnection() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        for (open, close) in [(#"{"a":"#, "}"), ("[", "]")] {
            let socket = h.paths.serviceSocket
            let fd = try LocalSocket.connect(runDir: socket.deletingLastPathComponent().path, name: socket.lastPathComponent, expectedServerPid: getpid())
            let wire = WireConnection.accepted(fd)
            defer { wire.close() }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: WireTests.frame(nested: 500, open, close))
            let answer: Envelope? = try await onOwnThread { do { return try wire.read(until: AwakeTime.deadline(after: .seconds(20))) } catch EngineClientError.closed { return nil } }
            #expect(answer == nil, "closed without an answer")
        }
        let client = h.client()
        #expect(try await client.status().state == .running)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// SVC-5 review fix 4: a connection that says no `Hello` is closed after `IPCServer.helloTimeout`.
    @Test func silentConnectionClosedAfterHelloTimeout() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let wire = try WireConnection.connect(h.paths)
        defer { wire.close() }
        let closed: Envelope? = try await onOwnThread { try wire.read(until: AwakeTime.deadline(after: .seconds(30))) }
        #expect(closed == nil, "closed without an answer")
        #expect(try await h.stop() == 0)
    }

    /// SVC-5 review fix 4: at most `IPCServer.maxConnections` connections; one more is closed at once, and the service still
    /// answers once one goes.
    @Test func connectionsAreCapped() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        var open: [WireConnection] = []
        // The listen backlog (16) refuses a connect while that many wait to be accepted: that is not the cap, so it is tried
        // again.
        func connect() async throws -> WireConnection {
            let deadline = AwakeTime.uptime() + 30
            while true {
                do { return try WireConnection.connect(h.paths) } catch EngineClientError.notAccepting where AwakeTime.uptime() < deadline {
                    await Task.yield()
                }
            }
        }
        for _ in 0..<IPCServer.maxConnections { open.append(try await connect()) }
        // The service may close the connection past the cap before `connect` reads its peer (ENOTCONN): closed too.
        do {
            let extra = try await connect()
            defer { extra.close() }
            let answer: Envelope? = try await onOwnThread { try extra.read(until: AwakeTime.deadline(after: .seconds(4))) }
            #expect(answer == nil, "the connection past the cap was closed")
        } catch EngineClientError.socket(let why) where why.contains("not connected") {}
        // Those under it were admitted: one that says `Hello` is answered.
        let first = open.removeFirst()
        try first.write(try RequestCodec.envelope(Hello(role: .cli, build: nil, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
        let welcome: Envelope? = try await onOwnThread { try first.read(until: AwakeTime.deadline(after: .seconds(30))) }
        #expect(welcome != nil)
        first.close()
        open.forEach { $0.close() }
        await h.service.shutdown(exitCode: 0)
        #expect(await h.exitCode == 0)
    }

    /// Fix-check N2: clients that left before they were accepted cost no pause, so a live one behind them is served at once;
    /// EINVAL from `accept` itself still pauses (that listener accepts nothing: retried at once, it would spin).
    @Test func clientsThatLeftCostNoPause() async throws {
        struct Mute: ServiceRequestHandling {
            func hello(_ hello: Hello, envelope: Envelope, connection: ServiceConnection) async -> (answer: Envelope, keep: Bool) { (envelope, true) }
            func handle(_ envelope: Envelope, connection: ServiceConnection) async -> Envelope? { nil }
            func closed(_ connection: ServiceConnection) async {}
        }
        let home = try Scratch.homeDir(), run = home.appending(path: "run")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        func connect() throws -> Int32 { try LocalSocket.connect(runDir: run.path, name: "engine.sock", expectedServerPid: getpid()) }
        let listener = try LocalSocket.listen(runDir: run.path, name: "engine.sock")
        for _ in 0..<12 { close(try connect()) }
        let pauses = Recorder<Void>()
        let server = IPCServer(listener: listener, handler: Mute(), pause: { pauses.append(()) })
        let live = WireConnection.accepted(try connect())
        server.start()
        try live.write(try RequestCodec.envelope(Hello(role: .cli, build: nil, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
        let answer: Envelope? = try await onOwnThread { try live.read(until: AwakeTime.deadline(after: .seconds(30))) }
        #expect(answer != nil)
        #expect(pauses.values.isEmpty, "\(pauses.values.count) pauses for clients that had left")
        live.close()
        server.stop()

        #expect(IPCServer.retriesAtOnce(.system(operation: "SO_NOSIGPIPE", errno: EINVAL)))
        #expect(!IPCServer.retriesAtOnce(.system(operation: "accept", errno: EINVAL)))
        #expect(!IPCServer.retriesAtOnce(.system(operation: "SO_NOSIGPIPE", errno: EBADF)))
        #expect(!IPCServer.retriesAtOnce(.system(operation: "accept", errno: EMFILE)))
        #expect(IPCServer.retriesAtOnce(.system(operation: "accept", errno: ECONNABORTED)))
    }

    /// SVC-5 review fix 4: at most `IPCServer.maxInFlight` requests are handled at once on a connection; one more is refused.
    /// The requests are held in their owner check (the turn leaders' read, gated once the service runs): a second
    /// `LoadSecrets` is answered at once (review B5), so they cannot be what is held.
    @Test func inFlightRequestsAreBounded() async throws {
        let h = try ServiceHarness()
        let gate = HoldGate()
        var deps = h.deps()
        let leaders = deps.turnLeaders
        deps.turnLeaders = { paths, store in
            gate.pass()
            return try leaders(paths, store)
        }
        deps.loadSecrets = { _, _ in }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        gate.close()
        let wire = try WireConnection.connect(h.paths)
        defer { wire.close() }
        let key = h.ownerKey, build = h.build
        let refusal: Envelope? = try await onOwnThread {
            try wire.write(try RequestCodec.envelope(Hello(role: .app, build: build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
            let welcome = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.deadline(after: .seconds(10)))))
            for id in 2...(IPCServer.maxInFlight + 2) {
                try wire.write(try RequestCodec.envelope(LoadSecrets(interactive: false), id: UInt64(id), ownerKey: key, nonce: welcome.nonce))
            }
            return try wire.read(until: AwakeTime.deadline(after: .seconds(30)))
        }
        let first = try #require(refusal)
        #expect(first.id == UInt64(IPCServer.maxInFlight + 2), "the request past the bound is answered first")
        #expect(throws: WireError.refused("too many requests at once on this connection")) { _ = try RequestCodec.response(first, to: LoadSecrets.self) }
        gate.open()
        #expect(try await h.stop() == 0)
    }

    /// Review B5: one `LoadSecrets` at a time. A second one while the first waits (on a Keychain dialog) is answered at once
    /// with "already in progress"; once the first is done, the next one loads again.
    @Test func secondLoadSecretsWhileOneRunsIsRefused() async throws {
        let h = try ServiceHarness()
        let release = DispatchSemaphore(value: 0)
        let loads = Counter()
        var deps = h.deps()
        deps.loadSecrets = { _, _ in
            if loads.next() == 1 { release.wait() }
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let first = h.client(), second = h.client()
        let key = h.ownerKey
        let running = Task { try await first.send(LoadSecrets(interactive: true), ownerKey: key) }
        let deadline = AwakeTime.deadline(after: .seconds(10))
        while loads.value == 0, AwakeTime.now < deadline { await Task.yield() }
        try #require(loads.value == 1)
        await #expect(throws: WireError.refused(ServiceCore.loadSecretsInProgress)) {
            try await second.send(LoadSecrets(interactive: true), ownerKey: key)
        }
        release.signal()
        _ = try await running.value
        _ = try await second.send(LoadSecrets(interactive: true), ownerKey: key)
        #expect(loads.value == 2)
        #expect(try await h.stop() == 0)
    }

    /// Lets every caller through until `close`, then holds them until `open`.
    final class HoldGate: @unchecked Sendable {
        private let condition = NSCondition()
        private var closed = false
        func close() { condition.withLock { closed = true } }
        func open() { condition.withLock { closed = false; condition.broadcast() } }
        func pass() { condition.withLock { while closed { condition.wait() } } }
    }

    /// SVC-5 fix-check: at most `maxUnprovedSubscribers` event subscriptions without the owner's proof; one more is refused.
    @Test func unprovedSubscriptionsAreCapped() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionGrace = .seconds(600)   // past it one of these gives way instead: a busy machine took longer
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let build = h.build, n = ServiceCore.maxUnprovedSubscribers + 1
        var open: [WireConnection] = []
        for _ in 0..<n { open.append(try WireConnection.connect(h.paths)) }
        defer { open.forEach { $0.close() } }
        let wires = open
        let answers: [Envelope?] = try await onOwnThread {
            try wires.map { wire in
                try wire.write(try RequestCodec.envelope(Hello(role: .app, build: build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
                _ = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.deadline(after: .seconds(10)))))
                try wire.write(try RequestCodec.envelope(Subscribe(streams: [.state]), id: 2, ownerKey: nil, nonce: Data()))
                return try wire.read(until: AwakeTime.deadline(after: .seconds(10)))
            }
        }
        for answer in answers.dropLast() { _ = try RequestCodec.response(try #require(answer), to: Subscribe.self) }
        #expect(throws: WireError.refused("too many event subscriptions without the owner's proof")) {
            _ = try RequestCodec.response(try #require(answers.last ?? nil), to: Subscribe.self)
        }
        #expect(try await h.stop() == 0)
    }

    /// `n` greeted connections that each sent `request` with no valid proof, and what came back (nil: closed).
    private func greeted(_ n: Int, _ h: ServiceHarness, then request: some WireRequest, junkProof: Bool = false) async throws
        -> (wires: [WireConnection], answers: [Envelope?]) {
        let build = h.build
        var wires: [WireConnection] = [], answers: [Envelope?] = []
        for _ in 0..<n {
            let wire = try WireConnection.connect(h.paths)
            wires.append(wire)
            answers.append(try await onOwnThread {
                try wire.write(try RequestCodec.envelope(Hello(role: .app, build: build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
                _ = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.deadline(after: .seconds(10)))))
                var envelope = try RequestCodec.envelope(request, id: 2, ownerKey: nil, nonce: Data())
                if junkProof { envelope.proof = "AAAA" }
                try wire.write(envelope)
                return try wire.read(until: AwakeTime.deadline(after: .seconds(10)))
            })
        }
        return (wires, answers)
    }

    /// Final review A item 3: a `proof` on a subscription that needs none is not checked, so it does not count as proved.
    @Test func junkProofDoesNotEscapeTheSubscriptionCap() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionGrace = .seconds(600)
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let (wires, answers) = try await greeted(ServiceCore.maxUnprovedSubscribers + 1, h, then: Subscribe(streams: [.state]), junkProof: true)
        defer { wires.forEach { $0.close() } }
        for answer in answers.dropLast() { _ = try RequestCodec.response(try #require(answer), to: Subscribe.self) }
        #expect(throws: WireError.refused("too many event subscriptions without the owner's proof")) {
            _ = try RequestCodec.response(try #require(answers.last ?? nil), to: Subscribe.self)
        }
        #expect(try await h.stop() == 0)
    }

    /// Final review A item 3: more connections than there are slots, each kept alive with `StatusRequest`s and no proof, do
    /// not keep the owner out; and a connection whose proof was checked is never closed to make room for them.
    @Test func unprovedConnectionsGiveWayAndProvedOnesStay() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionGrace = .zero
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let owner = h.client()
        let before = try await owner.connect()
        _ = try await owner.send(Recheck(), ownerKey: h.ownerKey)
        let (wires, answers) = try await greeted(IPCServer.maxConnections * 2, h, then: StatusRequest())
        defer { wires.forEach { $0.close() } }
        #expect(answers.allSatisfy { $0 != nil }, "each was served in its turn")
        _ = try await owner.status()
        #expect(try await owner.connect().nonce == before.nonce, "the owner's connection was never closed")
        // Another owner's client, with every slot of the unproved share taken: `stop()` connects and sends `Shutdown`.
        #expect(try await h.stop() == 0)
        await owner.close()
    }

    /// The same for subscriptions: at the cap the one quiet for longest goes, and the new one is served.
    @Test func oldestUnprovedSubscriptionGivesWay() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionGrace = .zero
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let (wires, answers) = try await greeted(ServiceCore.maxUnprovedSubscribers + 1, h, then: Subscribe(streams: [.state]))
        defer { wires.forEach { $0.close() } }
        for answer in answers { _ = try RequestCodec.response(try #require(answer), to: Subscribe.self) }
        let first = wires[0]
        let end: Envelope? = try await onOwnThread { try first.read(until: AwakeTime.deadline(after: .seconds(10))) }
        #expect(end == nil, "the first one was closed")
        #expect(try await h.stop() == 0)
    }

    /// SVC-5 fix-check: a greeted connection that sends nothing for `connectionIdleTimeout` is closed (idle connections cannot
    /// fill the cap and lock the owner out); one with an event subscription stays open.
    @Test func idleGreetedConnectionClosedSubscriberKept() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionIdleTimeout = .milliseconds(300)
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let idle = try WireConnection.connect(h.paths), subscribed = try WireConnection.connect(h.paths)
        defer {
            idle.close()
            subscribed.close()
        }
        let build = h.build
        enum Outcome: Sendable, Equatable { case closed, frame, stillOpen }
        let (idleEnd, subscribedEnd): (Outcome, Outcome) = try await onOwnThread {
            for wire in [idle, subscribed] {
                try wire.write(try RequestCodec.envelope(Hello(role: .app, build: build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
                _ = try RequestCodec.welcome(try #require(try wire.read(until: AwakeTime.deadline(after: .seconds(10)))))
            }
            try subscribed.write(try RequestCodec.envelope(Subscribe(streams: [.state]), id: 2, ownerKey: nil, nonce: Data()))
            _ = try subscribed.read(until: AwakeTime.deadline(after: .seconds(10)))   // its Ack
            let idleEnd: Outcome = try idle.read(until: AwakeTime.deadline(after: .seconds(20))) == nil ? .closed : .frame
            // Several idle periods later the subscriber is still open: nothing arrives, and the read times out.
            let subscribedEnd: Outcome
            do {
                subscribedEnd = try subscribed.read(until: AwakeTime.deadline(after: .seconds(1))) == nil ? .closed : .frame
            } catch EngineClientError.timedOut {
                subscribedEnd = .stillOpen
            }
            return (idleEnd, subscribedEnd)
        }
        #expect(idleEnd == .closed, "the idle connection was closed")
        #expect(subscribedEnd == .stillOpen, "the subscription was kept open")
        #expect(try await h.stop() == 0)
    }
}
