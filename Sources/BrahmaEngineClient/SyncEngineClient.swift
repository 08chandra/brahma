import Foundation
import BrahmaFoundation
import BrahmaSafety

/// The blocking client (Plan R Task 14): one connection, I/O on the caller's thread, for callers that are not async
/// (`EngineSuspension`, Task 16; `brahma stop`'s nudge). Every read is bounded by a deadline in awake time.
public final class SyncEngineClient {
    public let paths: BrahmaPaths
    public let welcome: Welcome
    private let connection: WireConnection
    private var nextId: UInt64 = 1

    /// Connects and says `Hello`; throws when nothing listens (`.notListening`), on a protocol mismatch, or when no
    /// `Welcome` comes within `timeout`.
    public convenience init(paths: BrahmaPaths, role: ClientRole, build: BuildStamp?, timeout: Duration = .seconds(2)) throws {
        try self.init(paths: paths, role: role, build: build, timeout: timeout, pid: getpid())
    }

    /// `pid`: what the `Hello` says this process is. Tests only (a peer reading they inject says the same); the service
    /// refuses a `Hello` whose pid is not the connecting process's.
    package init(paths: BrahmaPaths, role: ClientRole, build: BuildStamp?, timeout: Duration, pid: Int32) throws {
        self.paths = paths
        connection = try WireConnection.connect(paths)
        do {
            let hello = try RequestCodec.envelope(Hello(role: role, build: build, pid: pid), id: 1, ownerKey: nil, nonce: Data())
            nextId = 2
            try connection.write(hello)
            welcome = try RequestCodec.welcome(try Self.response(to: 1, on: connection, until: AwakeTime.deadline(after: timeout)))
        } catch {
            connection.close()
            throw error
        }
    }

    deinit { connection.close() }

    /// Sends `request` (signed with `ownerKey` when given; the connection was checked to be the service's at connect) and
    /// waits up to `timeout` for its response.
    public func send<R: WireRequest>(_ request: R, ownerKey: Data? = nil, timeout: Duration) throws -> R.Response {
        let id = try write(request, ownerKey: ownerKey)
        return try RequestCodec.response(try Self.response(to: id, on: connection, until: AwakeTime.deadline(after: timeout)), to: R.self)
    }

    /// Sends `request` and does not wait for anything (`Nudge`).
    public func sendOnly<R: WireRequest>(_ request: R, ownerKey: Data? = nil) throws {
        _ = try write(request, ownerKey: ownerKey)
    }

    public func close() { connection.close() }

    private func write<R: WireRequest>(_ request: R, ownerKey: Data?) throws -> UInt64 {
        let id = nextId
        nextId += 1
        try connection.write(try RequestCodec.envelope(request, id: id, ownerKey: ownerKey, nonce: welcome.nonce))
        return id
    }

    /// The response with `id`; events and other responses before it are skipped.
    private static func response(to id: UInt64, on connection: WireConnection, until deadline: SuspendingClock.Instant) throws -> Envelope {
        while true {
            guard let envelope = try connection.read(until: deadline) else { throw EngineClientError.closed }
            if envelope.kind == .response, envelope.id == id { return envelope }
        }
    }
}
