import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import BrahmaEngineClient
import BrahmaFoundation
import BrahmaSafety

/// A one-connection engine service in this process (Plan R Task 14 tests): listens at `<home>/run/engine.sock` (0700 run
/// directory), records `lockPid` in `service.lock`, answers `Hello` with a `Welcome` carrying its nonce and every other request
/// with what `answer` returns (responses and events, in order; nothing for none).
final class FakeService: @unchecked Sendable {
    let paths: BrahmaPaths
    let nonce = Data((0..<32).map { UInt8(255 - $0) })
    let stamp = BuildStamp(version: "0.2.0", build: "dev")
    /// What the Welcome lists (`Welcome.capabilities`); nil, as from an engine that predates the list, by default.
    let capabilities: [String]?
    private let listener: Int32
    private let lockFd: Int32
    private let lock = NSLock()
    private var log: [Envelope] = []
    private let done = DispatchSemaphore(value: 0)
    var received: [Envelope] { lock.withLock { log } }

    /// `lockPid` and `startTime` (default: that process's real start) are what `service.lock` records; `holdLock: false`
    /// leaves the file unlocked, as a dead service leaves it.
    init(lockPid: Int32 = getpid(), startTime: Double? = nil, holdLock: Bool = true, capabilities: [String]? = nil,
         answer: @escaping @Sendable (FakeService, Envelope) -> [Envelope] = { _, _ in [] }) throws {
        self.capabilities = capabilities
        let home = try Scratch.homeDir()
        paths = BrahmaPaths(home: home, workspaces: home.appending(path: "workspaces", directoryHint: .isDirectory))
        let run = EngineSocket.runDirectory(paths)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let lockFile = run.appending(path: EngineSocket.lockName)
        try ServiceLockRecord(pid: lockPid, startTime: startTime ?? ProcessTable.entry(lockPid)?.start ?? 0).encoded().write(to: lockFile)
        lockFd = holdLock ? open(lockFile.path, O_RDONLY | O_CLOEXEC) : -1
        if holdLock { #expect(flock(lockFd, LOCK_EX | LOCK_NB) == 0) }
        listener = try LocalSocket.listen(runDir: run.path, name: EngineSocket.socketName)
        let thread = Thread { [self] in serve(answer) }
        thread.start()
    }

    /// Waits for the served connection to end (the client closed it), then stops listening.
    func finish() {
        _ = done.wait(timeout: .now() + 30)
        close(listener)
        if lockFd >= 0 { close(lockFd) }
    }

    func reply(to request: Envelope, _ message: some Encodable, type: String) -> Envelope {
        Envelope(id: request.id, kind: .response, type: type, body: (try? Envelope.bodyOf(message)) ?? .null)
    }

    private func serve(_ answer: @Sendable (FakeService, Envelope) -> [Envelope]) {
        defer { done.signal() }
        let fd: Int32
        do { fd = try LocalSocket.accept(listener) } catch { return }
        defer { close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return }
            buffer.append(contentsOf: chunk[0..<n])
            while let envelope = (try? Framing.decode(from: &buffer)) ?? nil {
                lock.withLock { log.append(envelope) }
                let out = envelope.type == Hello.type
                    ? [reply(to: envelope, Welcome(build: stamp, schemaVersion: "v1", engineId: "e-test", state: .running, nonce: nonce,
                                            capabilities: capabilities), type: Welcome.type)]
                    : answer(self, envelope)
                for response in out {
                    guard let frame = try? Framing.encode(response) else { continue }
                    _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, frame.count) }
                }
            }
        }
    }
}

/// `EngineClient` and `SyncEngineClient` against a real socket (Plan R Task 14).
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct EngineClientLoopbackTests {
    static let key = Data("the owner's key".utf8)
    static let report = EngineStatusReport(state: .running, pid: getpid(), build: BuildStamp(version: "0.2.0", build: "dev"),
                                           startedAt: Date(timeIntervalSince1970: 1_800_000_000), installer: .loaded)

    /// Answers status, a proved `Recheck` (`ownerProofRequired` when the proof does not verify) and `Subscribe` (an `Ack`,
    /// then one state event).
    static func standard(_ service: FakeService, _ request: Envelope) -> [Envelope] {
        switch request.type {
        case StatusRequest.type:
            return [service.reply(to: request, report, type: StatusRequest.type)]
        case Recheck.type:
            let proof = request.proof.flatMap { Data(base64Encoded: $0) } ?? Data()
            let body = (try? Envelope.canonicalBytes(request.body)) ?? Data()
            guard OwnerProof.verify(proof: proof, key: key, nonce: service.nonce, type: request.type, id: request.id, body: body) else {
                return [service.reply(to: request, WireError.ownerProofRequired, type: WireError.type)]
            }
            return [service.reply(to: request, Ack(), type: Recheck.type)]
        case Subscribe.type:
            return [service.reply(to: request, Ack(), type: Subscribe.type),
                    Envelope(id: 0, kind: .event, type: ServiceEvent.type, body: (try? Envelope.bodyOf(ServiceEvent.state(.draining))) ?? .null)]
        default:
            return []
        }
    }

    @Test func helloStatusAndEvents() async throws {
        let service = try FakeService(answer: Self.standard)
        let client = EngineClient(paths: service.paths, role: .app, build: BuildStamp(version: "0.2.0", build: "dev"))
        let welcome = try await client.connect()
        #expect(welcome.engineId == "e-test" && welcome.nonce == service.nonce && welcome.state == .running)
        #expect(try await client.status() == Self.report)
        let events = await client.events([.state])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .state(.draining))
        await client.close()
        service.finish()
        let hello = try #require(service.received.first)
        #expect(hello.type == Hello.type && hello.id == 1)
        #expect(try hello.decode(Hello.self) == Hello(role: .app, build: BuildStamp(version: "0.2.0", build: "dev"), pid: getpid()))
    }

    /// The proof verifies at the service; request ids only grow on a connection.
    @Test func ownerProofVerifiesAndIdsIncrease() async throws {
        let service = try FakeService(answer: Self.standard)
        let client = EngineClient(paths: service.paths, role: .cli, build: nil)
        _ = try await client.send(Recheck(), ownerKey: Self.key)
        _ = try await client.status()
        _ = try await client.send(Recheck(), ownerKey: Self.key)
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(Recheck(), ownerKey: Data("wrong".utf8)) }
        await client.close()
        service.finish()
        let ids = service.received.map(\.id)
        #expect(ids == [1, 2, 3, 4, 5])
        #expect(service.received.filter { $0.type == StatusRequest.type }.allSatisfy { $0.proof == nil }, "no proof where none is asked")
    }

    /// The answering process is not the one `service.lock` names (or no lock record is readable): the connection is refused
    /// at connect, before any request, proved or not, goes out.
    @Test func noRequestToAProcessTheLockDoesNotName() async throws {
        let service = try FakeService(lockPid: 1, answer: Self.standard)
        let client = EngineClient(paths: service.paths, role: .cli, build: nil)
        // launchd's start time is readable or not to this user: the record is live (pid 1 expected) or not (none expected).
        let expected: Int32? = ProcessTable.entry(1) == nil ? nil : 1
        let refused = EngineClientError.untrustedPeer(LocalSocketError.peerNotExpected(pid: getpid(), expected: expected).description)
        await #expect(throws: refused) { try await client.send(Recheck(), ownerKey: Self.key) }
        await client.close()
        service.finish()
        #expect(service.received.isEmpty)
    }

    /// SVC-4 security review: a record is trusted only while its lock is held and the process at its pid started when it
    /// says. A stale record naming a live process (this one, another start time), or an unlocked one, sends nothing.
    @Test func staleLockRecordNoConnection() async throws {
        for service in [try FakeService(lockPid: getpid(), startTime: 12_345, answer: Self.standard),
                        try FakeService(holdLock: false, answer: Self.standard)] {
            #expect(ServiceLockRecord.read(service.paths) != nil)
            #expect(ServiceLockRecord.live(service.paths) == nil)
            let client = EngineClient(paths: service.paths, role: .cli, build: nil)
            let refused = EngineClientError.untrustedPeer(LocalSocketError.peerNotExpected(pid: getpid(), expected: nil).description)
            await #expect(throws: refused) { try await client.send(Recheck(), ownerKey: Self.key) }
            await client.close()
            service.finish()
            #expect(service.received.isEmpty)
        }
        let live = try FakeService(answer: Self.standard)
        #expect(ServiceLockRecord.live(live.paths) == ServiceLockRecord.read(live.paths))
        let client = EngineClient(paths: live.paths, role: .cli, build: nil)
        #expect(try await client.status() == Self.report)
        await client.close()
        live.finish()
    }

    @Test func noLockRecordNoConnection() async throws {
        let service = try FakeService(answer: Self.standard)
        try FileManager.default.removeItem(at: EngineSocket.runDirectory(service.paths).appending(path: EngineSocket.lockName))
        let client = EngineClient(paths: service.paths, role: .cli, build: nil)
        let refused = EngineClientError.untrustedPeer(LocalSocketError.peerNotExpected(pid: getpid(), expected: nil).description)
        await #expect(throws: refused) { try await client.status() }
        await client.close()
        service.finish()
        #expect(service.received.isEmpty)
    }

    /// Requests made together before any connection share one connection and one `Hello`.
    @Test func concurrentFirstRequestsShareOneConnection() async throws {
        let service = try FakeService(answer: Self.standard)
        let client = EngineClient(paths: service.paths, role: .cli, build: nil)
        async let a = client.status()
        async let b = client.status()
        async let c = client.connect()
        let (ra, rb, rc) = try await (a, b, c)
        #expect(ra == Self.report && rb == Self.report && rc.engineId == "e-test")
        await client.close()
        service.finish()
        #expect(service.received.filter { $0.type == Hello.type }.count == 1)
        #expect(service.received.map(\.id).sorted() == [1, 2, 3])
    }

    @Test func unansweredRequestTimesOut() async throws {
        let service = try FakeService()
        let client = EngineClient(paths: service.paths, role: .cli, build: nil)
        await #expect(throws: EngineClientError.timedOut) { try await client.status(timeout: .milliseconds(300)) }
        await client.close()
        service.finish()
    }

    @Test func nothingListening() async throws {
        let home = try Scratch.homeDir()
        let paths = BrahmaPaths(home: home, workspaces: home.appending(path: "workspaces", directoryHint: .isDirectory))
        let run = EngineSocket.runDirectory(paths)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let client = EngineClient(paths: paths, role: .cli, build: nil)
        let socket = run.appending(path: EngineSocket.socketName).path
        await #expect(throws: EngineClientError.notListening(path: socket)) { try await client.connect() }
        #expect(throws: EngineClientError.notListening(path: socket)) {
            try SyncEngineClient(paths: paths, role: .suspender, build: nil)
        }
    }

    @Test func syncClientRoundTrip() throws {
        let service = try FakeService(answer: Self.standard)
        let client = try SyncEngineClient(paths: service.paths, role: .suspender, build: nil)
        #expect(client.welcome.nonce == service.nonce)
        #expect(try client.send(StatusRequest(), timeout: .seconds(10)) == Self.report)
        _ = try client.send(Recheck(), ownerKey: Self.key, timeout: .seconds(10))
        try client.sendOnly(Nudge())
        client.close()
        service.finish()
        #expect(service.received.map(\.type) == [Hello.type, StatusRequest.type, Recheck.type, Nudge.type])
        #expect(service.received.map(\.id) == [1, 2, 3, 4])
        #expect(try service.received[0].decode(Hello.self).build == nil, "a suspender sends no stamp")
    }
}
