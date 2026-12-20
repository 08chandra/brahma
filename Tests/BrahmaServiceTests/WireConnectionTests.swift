import Foundation
import Testing
@testable import BrahmaEngineClient
@testable import BrahmaService
import BrahmaCore
@testable import BrahmaSafety

/// What a client that does not read, or hardly reads, can hold up (the SVC-10 reading for waits without a bound).
@Suite(.scratch, .timeLimit(.minutes(2)))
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
