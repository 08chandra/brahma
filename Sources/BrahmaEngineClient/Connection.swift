import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety
import BrahmaFoundation

/// Where the engine service listens and what its lock records (Plan R Task 14; the service writes both, Task 15). The paths
/// themselves are `BrahmaPaths`' (`serviceSocket`, `serviceLock`, `runDir`), the one source of truth.
public enum EngineSocket {
    /// Final review F4: the one sentence for a data home whose socket path does not fit (the service refuses it before it
    /// starts; the app says it at once, without starting anything).
    public static func tooLong(path: String) -> String {
        "the engine socket \(path) is \(path.utf8.count) bytes long, and macOS allows at most \(LocalSocket.maxPathBytes); "
            + "set BRAHMA_HOME to a shorter data home"
    }

    /// The socket's and the lock's names in the run directory (`WireTests` pins them to `BrahmaPaths`').
    public static var socketName: String { "engine.sock" }
    public static var lockName: String { "service.lock" }

    /// `<home>/run`: the service's private (0700) run directory.
    public static func runDirectory(_ paths: BrahmaPaths) -> URL { paths.runDir }
    /// `<home>/run/engine.sock`.
    public static func socket(_ paths: BrahmaPaths) -> URL { paths.serviceSocket }
    /// `<home>/run/service.lock`.
    public static func lock(_ paths: BrahmaPaths) -> URL { paths.serviceLock }
}

/// What `<home>/run/service.lock` records while the service holds it: its pid and the process's start time (ruling 16). A
/// client sends an owner proof only to the pid recorded here.
public struct ServiceLockRecord: Codable, Equatable, Sendable {
    public var pid: Int32
    public var startTime: Double

    public init(pid: Int32, startTime: Double) {
        self.pid = pid
        self.startTime = startTime
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// The record of the service running now: read (`read`), and trusted only while its lock is held (a non-blocking shared
    /// `flock` of the file fails) and the process at the recorded pid started exactly when the record says (`ProcessTable`'s
    /// start time, from the kernel's process info). A stale record (no holder, or a pid reused by another process) is nil:
    /// no proof is sent to whoever answers then (SVC-4 security review).
    package static func live(_ paths: BrahmaPaths) -> ServiceLockRecord? {
        guard let record = read(paths), lockIsHeld(paths),
              let process = ProcessTable.entry(record.pid), process.start == record.startTime else { return nil }
        return record
    }

    /// Whether some process holds `service.lock` (a shared non-blocking `flock` fails with `EWOULDBLOCK`). The file is
    /// opened without following a link; a missing or refused file is not held.
    static func lockIsHeld(_ paths: BrahmaPaths) -> Bool {
        let opened: (fd: Int32, st: stat)?
        do {
            let run = try EngineFiles.openAnchored(paths.runDir)
            opened = try EngineFiles.openFile(in: run, relative: paths.serviceLock.lastPathComponent, flags: O_RDONLY)
        } catch {
            return false
        }
        guard let opened else { return false }
        defer { _ = closeDescriptor(opened.fd) }
        if flock(opened.fd, LOCK_SH | LOCK_NB) == 0 {
            flock(opened.fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// The record, read without following a link; nil when it is missing or does not read. Not proof of a live service:
    /// `live` is.
    public static func read(_ paths: BrahmaPaths) -> ServiceLockRecord? {
        guard let data = EngineFiles.readNoFollow(paths.serviceLock, under: paths.home, limit: 4096) else { return nil }
        do { return try JSONDecoder().decode(ServiceLockRecord.self, from: data) } catch { return nil }
    }
}

public enum EngineClientError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No engine socket: no service runs (callers that can work without one do, `EngineSuspension`).
    case notListening(path: String)
    /// A socket is there but refused the connection (a dead engine's, or a busy one). Not a license to work without the
    /// service: only `EngineLock` says whether an engine runs.
    case notAccepting(path: String)
    /// The socket could not be used (the kernel's `LocalSocket` refusal, as text: its type is the package's own).
    case socket(String)
    /// The process that answered is not the service recorded in `service.lock`; no proof is sent to it.
    case untrustedPeer(String)
    /// The connection ended.
    case closed
    case timedOut
    case protocolMismatch(engine: Int, client: Int)
    case unexpected(String)

    public var description: String {
        switch self {
        case .notListening(let path): "nothing is listening at \(path)"
        case .notAccepting(let path): "the engine socket \(path) refused the connection"
        case .socket(let why): why
        case .untrustedPeer(let why): "the engine socket is answered by an unexpected process: \(why)"
        case .closed: "the engine closed the connection"
        case .timedOut: "the engine did not answer in time"
        case .protocolMismatch(let engine, let client): "the engine speaks protocol \(engine), this speaks \(client)"
        case .unexpected(let what): "unexpected answer from the engine: \(what)"
        }
    }
}

extension EngineClientError {
    init(_ refusal: LocalSocketError) {
        switch refusal {
        case .notListening(let path): self = .notListening(path: path)
        case .notAccepting(let path): self = .notAccepting(path: path)
        case .peerNotOurs, .peerNotExpected: self = .untrustedPeer(refusal.description)
        default: self = .socket(refusal.description)
        }
    }
}

/// The client's reconnect backoff: 0.1 s doubling to 5 s, reset on success (Global Constraints).
package struct ReconnectBackoff: Sendable {
    package static let initial: Duration = .milliseconds(100)
    package static let maximum: Duration = .seconds(5)
    /// The wait before the next attempt; nil after a success.
    package private(set) var pending: Duration?

    package init() {}

    package mutating func failed() {
        pending = pending.map { min($0 * 2, Self.maximum) } ?? Self.initial
    }

    package mutating func succeeded() { pending = nil }
}

/// Requests in and responses out, shared by both clients.
enum RequestCodec {
    /// `request` as the envelope `id`, signed with `ownerKey` over the connection's `nonce` when one is given.
    static func envelope<R: WireRequest>(_ request: R, id: UInt64, ownerKey: Data?, nonce: Data) throws -> Envelope {
        let body = try Envelope.bodyOf(request)
        var proof: String?
        if let ownerKey {
            proof = OwnerProof.make(key: ownerKey, nonce: nonce, type: R.type, id: id, body: try Envelope.canonicalBytes(body))
                .base64EncodedString()
        }
        return Envelope(id: id, kind: .request, type: R.type, body: body, proof: proof)
    }

    /// The response to `R`, or the refusal it carries.
    static func response<R: WireRequest>(_ envelope: Envelope, to _: R.Type) throws -> R.Response {
        guard envelope.kind == .response else { throw EngineClientError.unexpected("\(envelope.kind) \(envelope.type)") }
        if envelope.type == WireError.type { throw try envelope.decode(WireError.self) }
        return try envelope.decode(R.Response.self)
    }

    /// The `Welcome` that answers a `Hello`, checked for the protocol.
    static func welcome(_ envelope: Envelope) throws -> Welcome {
        // A Welcome of another wire version: its body is that version's; the version is all there is to report.
        guard envelope.v == WireProtocol.version else {
            throw EngineClientError.protocolMismatch(engine: envelope.v, client: WireProtocol.version)
        }
        let welcome = try response(envelope, to: Hello.self)
        guard welcome.protocol == WireProtocol.version else {
            throw EngineClientError.protocolMismatch(engine: welcome.protocol, client: WireProtocol.version)
        }
        // A proof over a short nonce could be replayed on another connection that drew the same one.
        guard welcome.nonce.count >= OwnerProof.minNonceBytes else {
            throw EngineClientError.unexpected("a Welcome whose nonce is \(welcome.nonce.count) bytes")
        }
        return welcome
    }
}

/// One socket to the engine: framed writes (whole frames, one at a time, each within `writeLimit`) and blocking framed reads.
/// Reads come from one thread at a time (the async client's reader thread, or the synchronous client's caller).
package final class WireConnection: @unchecked Sendable {
    package let fd: Int32
    /// Held for as long as a frame goes out; `shutDown` never waits for it.
    private let writing = NSLock()
    /// The two flags, and whatever uses the descriptor's number beside the reader and the writer. Held only for a moment.
    private let state = NSLock()
    private var isShutDown = false
    private var isClosed = false
    private var buffer = Data()
    private let writeLimit: Duration
    private let writes = DispatchQueue(label: "brahma-engine-client-writes")

    /// The socket never blocks a call on it: a write that found no room waits in `poll`, against its frame's limit (a
    /// blocking `write` starts its own timeout again with every byte the other side takes).
    private init(fd: Int32, writeLimit: Duration) {
        self.fd = fd
        self.writeLimit = writeLimit
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    /// The service's side of a connection `LocalSocket.accept` returned (Task 15): the same framing, the same write limit.
    package static func accepted(_ fd: Int32, writeLimit: Duration = sendTimeout) -> WireConnection {
        WireConnection(fd: fd, writeLimit: writeLimit)
    }

    /// A frame that did not go out whole in this long (awake time) means the other side stopped reading, or reads too slowly:
    /// the connection is given up.
    package static let sendTimeout: Duration = .seconds(5)

    /// Connects (`LocalSocket.connect`: the run directory and the entry checked, the answering process this user's and the
    /// one `service.lock` records, checked at connect and never re-read). A proof is only ever sent on such a connection.
    static func connect(_ paths: BrahmaPaths) throws -> WireConnection {
        let expected = ServiceLockRecord.live(paths)?.pid
        let fd: Int32
        do throws(LocalSocketError) {
            let socketURL = paths.serviceSocket
            fd = try LocalSocket.connect(runDir: socketURL.deletingLastPathComponent().path, name: socketURL.lastPathComponent,
                                         expectedServerPid: expected)
        } catch {
            throw EngineClientError(error)
        }
        return WireConnection(fd: fd, writeLimit: sendTimeout)
    }

    /// Writes one whole frame. Any failure (the limit, a reset, `shutDown` meanwhile) shuts the connection down: a frame is
    /// never continued after part of it went out (SVC-4 security review).
    package func write(_ envelope: Envelope) throws {
        let frame = try Framing.encode(envelope)
        try writing.withLock {
            let deadline = AwakeTime.deadline(after: writeLimit)
            var sent = 0
            while sent < frame.count {
                // `close` waits for this write, so the number is still this connection's.
                guard !state.withLock({ isShutDown }) else { throw EngineClientError.closed }
                let n = frame.withUnsafeBytes { raw in
                    #if canImport(Darwin)
                    Darwin.write(fd, raw.baseAddress! + sent, frame.count - sent)   // the socket has SO_NOSIGPIPE
                    #else
                    Glibc.send(fd, raw.baseAddress! + sent, frame.count - sent, Int32(MSG_NOSIGNAL))
                    #endif
                }
                if n > 0 { sent += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN || errno == EWOULDBLOCK, waitForRoom(until: deadline) { continue }
                shutDown()
                throw EngineClientError.closed
            }
        }
    }

    /// Waits until the socket may take more, or is shut down (the next write then fails); false once `deadline` passed.
    private func waitForRoom(until deadline: SuspendingClock.Instant) -> Bool {
        while true {
            let left = AwakeTime.now.duration(to: deadline)
            guard left > .zero else { return false }
            var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&poller, 1, Self.milliseconds(left))
            if ready > 0 { return true }
            if ready < 0, errno != EINTR { return false }
        }
    }

    private static func milliseconds(_ d: Duration) -> Int32 {
        Int32(clamping: max(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000, 1))
    }

    /// `write` on this connection's own serial queue (never on the caller's thread: an actor never blocks on a socket), then
    /// `done` with the error, if any. Frames go out in the order they were queued.
    func enqueue(_ envelope: Envelope, done: @escaping @Sendable ((any Error)?) -> Void = { _ in }) {
        writes.async { [self] in
            do {
                try write(envelope)
                done(nil)
            } catch {
                done(error)
            }
        }
    }

    /// The next frame; nil when the engine closed the connection. Throws `timedOut` once `deadline` (awake time) passes.
    package func read(until deadline: SuspendingClock.Instant?) throws -> Envelope? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let envelope = try Framing.decode(from: &buffer) { return envelope }
            var timeout: Int32 = -1
            if let deadline {
                let left = AwakeTime.now.duration(to: deadline)
                guard left > .zero else { throw EngineClientError.timedOut }
                timeout = Self.milliseconds(left)
            }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, timeout)
            if ready < 0 {
                if errno == EINTR { continue }
                throw EngineClientError.closed
            }
            if ready == 0 { continue }   // the deadline is checked at the top
            #if canImport(Darwin)
            let n = Darwin.read(fd, &chunk, chunk.count)
            #else
            let n = Glibc.read(fd, &chunk, chunk.count)
            #endif
            if n == 0 { return nil }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw EngineClientError.closed
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    /// Wakes a blocked reader and a write in progress (which then fails) and stops further writes; the descriptor stays open
    /// until `close`. Never waits: the service calls it on its actor and under its server's lock.
    package func shutDown() {
        state.withLock {
            guard !isShutDown else { return }
            isShutDown = true
            _ = shutdownSocket(fd)
        }
    }

    /// Closes the descriptor once (call it from the thread that reads, or when nothing reads). It ends a write in progress
    /// and waits for that one to leave, so none goes on with a number the system has handed out again.
    package func close() {
        shutDown()
        writing.withLock {
            state.withLock {
                guard !isClosed else { return }
                isClosed = true
                _ = closeDescriptor(fd)
            }
        }
    }

    /// `body` with the descriptor, which stays this connection's meanwhile; nil once it is closed. `body` must not block.
    package func withOpenDescriptor<T>(_ body: (Int32) -> T?) -> T? {
        state.withLock { isClosed ? nil : body(fd) }
    }
}

private func closeDescriptor(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    Darwin.close(fd)
    #else
    Glibc.close(fd)
    #endif
}

private func shutdownSocket(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    Darwin.shutdown(fd, SHUT_RDWR)
    #else
    Glibc.shutdown(fd, Int32(SHUT_RDWR))
    #endif
}

/// Runs `body` on a thread of its own (blocking socket work never occupies a cooperative thread).
func onOwnThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
        let thread = Thread {
            do { continuation.resume(returning: try body()) } catch { continuation.resume(throwing: error) }
        }
        thread.name = "brahma-engine-client"
        thread.start()
    }
}

/// Review B3: the owner stopped the engine service (`Shutdown`, a SIGTERM/SIGINT/SIGHUP: `brahma engine stop`, the app's
/// Stop, ⌥ Quit, launchd's bootout): `<run>/service.owner-stopped`, written by the service as its stop begins and removed when
/// it next starts. The app never starts again a service the owner stopped; one that went any other way (a crash, a `busy`
/// exit, `brahma engine kill`) it starts again.
public enum OwnerStopMarker {
    public static let name = "service.owner-stopped"

    /// Whether the marker is there (read without following a link; a run directory that cannot be read: not there).
    public static func exists(_ paths: BrahmaPaths) -> Bool {
        do { return try EngineFiles.openAnchored(paths.runDir).status(of: name) != nil } catch { return false }
    }
}
