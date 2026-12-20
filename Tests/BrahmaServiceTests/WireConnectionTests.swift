import Foundation
import Testing
@testable import BrahmaEngineClient
@testable import BrahmaService
import BrahmaCore
@testable import BrahmaSafety

/// What a client that does not read, or hardly reads, can hold up (the SVC-10 reading for waits without a bound).
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct WireConnectionTests {
    /// A connection and the other side's descriptor. A long `limit` shows that something else than the limit ended a write.
    static func pair(limit: Duration) throws -> (wire: WireConnection, peer: Int32) {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        for fd in fds {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return (WireConnection.accepted(fds[0], writeLimit: limit), fds[1])
    }

    /// Far more than a socket holds.
    static func big(_ id: UInt64 = 1) -> Envelope {
        Envelope(id: id, kind: .response, type: "Big", body: .string(String(repeating: "x", count: 900_000)))
    }

    /// Whether `write` failed, once it ended; it runs on a thread of its own.
    static func write(_ envelope: Envelope, to wire: WireConnection) -> Recorder<Bool> {
        let failed = Recorder<Bool>()
        Thread { do { try wire.write(envelope); failed.append(false) } catch { failed.append(true) } }.start()
        return failed
    }

    /// The other side has bytes of the frame, and the write has not ended: it waits for room.
    static func stuck(_ failed: Recorder<Bool>, _ peer: Int32) async throws {
        try await eventually {
            var waiting: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            return getsockopt(peer, SOL_SOCKET, SO_NREAD, &waiting, &size) == 0 && waiting > 0
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(failed.values.isEmpty)
    }

    /// Nobody reads: `shutDown` returns at once all the same, and the write in progress fails; so does every later one.
    @Test func shutDownNeverWaitsForAWrite() async throws {
        let (wire, peer) = try Self.pair(limit: .seconds(100))
        defer { close(peer) }
        let failed = Self.write(Self.big(), to: wire)
        try await Self.stuck(failed, peer)
        let began = AwakeTime.uptime()
        wire.shutDown()
        #expect(AwakeTime.uptime() - began < 5)
        try await eventually { failed.values == [true] }
        #expect(throws: EngineClientError.closed) { try wire.write(Self.big(2)) }
        wire.close()
    }

    /// `close` ends a write in progress too, and closes the descriptor only after it; nothing uses the number after that.
    @Test func closeEndsAWriteFirst() async throws {
        let (wire, peer) = try Self.pair(limit: .seconds(100))
        defer { close(peer) }
        let failed = Self.write(Self.big(), to: wire)
        try await Self.stuck(failed, peer)
        #expect(wire.withOpenDescriptor { $0 } == wire.fd)
        let began = AwakeTime.uptime()
        try await onOwnThread { wire.close() }
        #expect(AwakeTime.uptime() - began < 5)
        try await eventually { failed.values == [true] }
        #expect(wire.withOpenDescriptor { $0 } == nil)
        wire.close()
        #expect(throws: EngineClientError.closed) { try wire.write(Self.big(2)) }
    }

    /// A reader that takes a little now and then does not keep a write alive: the limit is the whole frame's.
    @Test func aSlowReaderDoesNotExtendAWrite() async throws {
        let (wire, peer) = try Self.pair(limit: .seconds(2))
        let failed = Self.write(Self.big(), to: wire), took = Recorder<Int>(), began = AwakeTime.uptime()
        let reading = Thread {
            var chunk = [UInt8](repeating: 0, count: 4096)   // the whole frame at this pace: about a minute
            while failed.values.isEmpty {
                took.append(read(peer, &chunk, chunk.count))
                Thread.sleep(forTimeInterval: 0.25)
            }
            close(peer)
        }
        reading.start()
        try await eventually(.seconds(40)) { failed.values == [true] }
        #expect(AwakeTime.uptime() - began < 30)
        #expect(took.values.filter { $0 > 0 }.count > 2, "it did read: \(took.values)")
        wire.close()
    }

    /// Answers every request with a frame no socket holds.
    struct Verbose: ServiceRequestHandling {
        let handled = Counter()
        func hello(_ hello: Hello, envelope: Envelope, connection: ServiceConnection) async -> (answer: Envelope, keep: Bool) {
            // Greeted, or the server ends the connection at its `helloTimeout` and every write with it.
            connection.greet(.init(role: hello.role, peer: PeerIdentity(uid: getuid(), pid: getpid(), pidVersion: 0), buildMismatch: false,
                                   start: 0, ancestors: []))
            return (Envelope(id: envelope.id, kind: .response, type: "Hi", body: .null), true)
        }
        func handle(_ envelope: Envelope, connection: ServiceConnection) async -> Envelope? {
            connection.send(WireConnectionTests.big(envelope.id))
            handled.next()
            return nil
        }
        func closed(_ connection: ServiceConnection) async {}
    }

    /// The server's stop waits for all clients at once, within one limit: some that never read, one that takes a little now
    /// and then, and one that reads, whose answer still arrives whole.
    @Test func stopHasOneLimitForAllClients() async throws {
        let home = try Scratch.homeDir(), run = home.appending(path: "run")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let server = IPCServer(listener: try LocalSocket.listen(runDir: run.path, name: "engine.sock"), handler: Verbose(),
                               writeLimit: .seconds(100))
        server.start()
        func client() throws -> WireConnection {
            let wire = WireConnection.accepted(try LocalSocket.connect(runDir: run.path, name: "engine.sock", expectedServerPid: getpid()))
            try wire.write(try RequestCodec.envelope(Hello(role: .cli, build: nil, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
            return wire
        }
        func ask(_ wire: WireConnection) throws { try wire.write(try RequestCodec.envelope(StatusRequest(), id: 2, ownerKey: nil, nonce: Data())) }
        let deaf = try (0..<6).map { _ in try client() }, slow = try client(), reader = try client()
        for wire in deaf + [slow] { try ask(wire) }
        // Each has part of its answer, and the rest waits for room.
        for wire in deaf + [slow] {
            try await eventually {
                var waiting: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                return getsockopt(wire.fd, SOL_SOCKET, SO_NREAD, &waiting, &size) == 0 && waiting > 4096
            }
        }
        let stopped = Recorder<Double>()
        Thread {
            var chunk = [UInt8](repeating: 0, count: 4096)
            while stopped.values.isEmpty {
                _ = read(slow.fd, &chunk, chunk.count)
                Thread.sleep(forTimeInterval: 0.25)
            }
        }.start()
        // The reader's answer is on its way when the stop begins.
        let hi = try await onOwnThread { try reader.read(until: AwakeTime.deadline(after: .seconds(30))) }
        #expect(hi?.type == "Hi")
        try ask(reader)
        try await eventually {
            var waiting: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            return getsockopt(reader.fd, SOL_SOCKET, SO_NREAD, &waiting, &size) == 0 && waiting > 0
        }
        let began = AwakeTime.uptime()
        Thread { server.stop(limit: .seconds(2)); stopped.append(AwakeTime.uptime() - began) }.start()
        let answer = try await onOwnThread { try reader.read(until: AwakeTime.deadline(after: .seconds(30))) }
        #expect(answer == Self.big(2), "the one that reads has its whole answer")
        try await eventually(.seconds(60)) { !stopped.values.isEmpty }
        let took = try #require(stopped.values.first)
        #expect(took > 1.9 && took < 30, "one limit in all, whatever a single write may take: \(took) s")
        for wire in deaf + [slow, reader] { wire.close() }
    }

    /// The service itself: an owner's Shutdown is answered, and the service ends, beside a subscriber that never reads.
    @Test func shutdownIsAnsweredBesideADeafSubscriber() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let deaf = try WireConnection.connect(h.paths)
        try deaf.write(try RequestCodec.envelope(Hello(role: .app, build: h.build, pid: getpid()), id: 1, ownerKey: nil, nonce: Data()))
        try deaf.write(try RequestCodec.envelope(Subscribe(streams: [.state]), id: 2, ownerKey: nil, nonce: Data()))
        let core = h.service.core
        try await eventuallyAsync { await core.subscribers.count == 1 }
        for (_, subscriber) in await core.subscribers { subscriber.connection.send(Self.big()) }
        let began = AwakeTime.uptime()
        #expect(try await h.stop() == 0)
        #expect(AwakeTime.uptime() - began < 30)
        deaf.close()
    }

    /// The tests' own waits end with their task, so a time limit ends the test and not only reports it.
    @Test func theTestsWaitsEndWhenCancelled() async throws {
        let signal = Signal(), dialog = DialogLock(), ended = Counter()
        let waits = [Task { await signal.wait(); ended.next() }, Task { await dialog.waitForWaiter(); ended.next() }]
        try await Task.sleep(for: .milliseconds(100))
        #expect(ended.value == 0)
        waits.forEach { $0.cancel() }
        try await eventually { ended.value == 2 }
        let late = Task { await signal.wait(); ended.next() }
        late.cancel()   // before or after it waits
        try await eventually { ended.value == 3 }
        signal.fire()
        await signal.wait()
    }

    /// A frame larger than the socket's buffers arrives whole, in pieces the other side takes in its own time.
    @Test func aBigFrameArrivesWhole() async throws {
        let (wire, peer) = try Self.pair(limit: .seconds(60))
        let other = WireConnection.accepted(peer)
        let failed = Self.write(Self.big(7), to: wire)
        let got = try await onOwnThread { try other.read(until: AwakeTime.deadline(after: .seconds(60))) }
        #expect(got == Self.big(7))
        try await eventually { failed.values == [false] }
        wire.close()
        other.close()
    }
}
