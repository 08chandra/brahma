import Foundation
import BrahmaCore
import BrahmaEngineClient

/// What the IPC server hands its connections' requests to (the service's actor).
protocol ServiceRequestHandling: Sendable {
    /// The answer to a connection's `Hello` (a `Welcome`, or the refusal that closes it), and whether the connection stays.
    func hello(_ hello: Hello, envelope: Envelope, connection: ServiceConnection) async -> (answer: Envelope, keep: Bool)
    /// The answer to one request; nil when it is dropped without one.
    func handle(_ envelope: Envelope, connection: ServiceConnection) async -> Envelope?
    func closed(_ connection: ServiceConnection) async
}

private extension Duration {
    /// This duration in `DispatchTime`'s nanoseconds.
    var uptimeNanoseconds: UInt64 { UInt64(components.seconds) * 1_000_000_000 + UInt64(components.attoseconds / 1_000_000_000) }
}

/// One client's connection (spec §6.4.4): the nonce its proofs are made over, what its `Hello` said and who sent it (read
/// once, then and only then), the request ids it used, its nudge allowance, and a serial queue for everything written to it
/// (answers and events stay in order, and a slow client never blocks the service's actor).
final class ServiceConnection: @unchecked Sendable {
    struct Greeted: Sendable {
        var role: ClientRole
        var peer: PeerIdentity
        var buildMismatch: Bool
        /// The peer pid's start time and its ancestry, read right after the peer at `Hello` (the SVC-5 security re-check):
        /// every later request is refused once the pid's start time differs (`PeerAuth.samePeer`).
        var start: Double
        var ancestors: [Int32]
    }

    let wire: WireConnection
    let nonce = OwnerProof.newNonce()
    private let lock = NSLock()
    private var _greeted: Greeted?
    private var lastId: UInt64?
    private var nudges: [Duration] = []
    private var inFlight = 0
    /// When a request last started or ended here (uptime nanoseconds), and whether the connection stays open however long it
    /// is idle (an event subscription): the idle close (`IPCServer.idleTimeout`).
    private var lastActive = DispatchTime.now().uptimeNanoseconds
    private var keptOpen = false
    private let opened = DispatchTime.now().uptimeNanoseconds
    private var proved = false
    private var closed = false
    private let outbound = DispatchQueue(label: "brahma.engine.connection")

    init(wire: WireConnection) { self.wire = wire }

    var greeted: Greeted? { lock.withLock { _greeted } }
    func greet(_ greeted: Greeted) { lock.withLock { _greeted = greeted } }

    /// Whether `id` is new on this connection: ids only go up, so a request (and its proof) is good once (`replayedIdRefused`).
    func admit(id: UInt64) -> Bool {
        lock.withLock {
            if let lastId, id <= lastId { return false }
            lastId = id
            return true
        }
    }

    /// Whether one more request may be handled now (at most `IPCServer.maxInFlight` at once on a connection, SVC-5 review
    /// fix 4); each admitted one ends with `finished()`.
    func admitInFlight() -> Bool {
        lock.withLock {
            guard inFlight < IPCServer.maxInFlight else { return false }
            inFlight += 1
            lastActive = DispatchTime.now().uptimeNanoseconds
            return true
        }
    }

    func finished() {
        lock.withLock {
            inFlight -= 1
            lastActive = DispatchTime.now().uptimeNanoseconds
        }
    }

    /// Exempts the connection from the idle close (an event subscription, a suspend's holder).
    func keepOpenWhileIdle() { lock.withLock { keptOpen = true } }

    /// Whether a request on this connection carried an owner proof that the service checked (a request whose row needs none
    /// never counts, whatever its `proof` field says). Only such a connection is never closed to make room.
    var isProved: Bool { lock.withLock { proved } }
    func markProved() { lock.withLock { proved = true } }

    /// When something last happened here, for a connection with no checked proof that has been open for at least `grace`; nil
    /// for one that must not be closed to make room.
    func evictable(grace: Duration) -> UInt64? {
        lock.withLock {
            guard !proved, DispatchTime.now().uptimeNanoseconds &- opened >= grace.uptimeNanoseconds else { return nil }
            return lastActive
        }
    }

    /// Whether the connection ended (`markClosed`, as its reader sees the end): a request that waited and lands after it does
    /// nothing (`ServiceCore.dropped`), but for a stop.
    var isClosed: Bool { lock.withLock { closed } }
    func markClosed() { lock.withLock { closed = true } }

    /// Whether nothing happened here for `timeout` (nothing in flight, not kept open).
    func isIdle(for timeout: Duration) -> Bool {
        lock.withLock {
            guard !keptOpen, inFlight == 0 else { return false }
            let idle = DispatchTime.now().uptimeNanoseconds &- lastActive
            return idle >= timeout.uptimeNanoseconds
        }
    }

    /// Whether a nudge at awake time `now` is within `RequestPolicy.nudgesPerSecond`; the rest are dropped.
    func admitNudge(now: Duration) -> Bool {
        lock.withLock {
            nudges.removeAll { now - $0 >= .seconds(1) }
            guard nudges.count < RequestPolicy.nudgesPerSecond else { return false }
            nudges.append(now)
            return true
        }
    }

    /// Writes `envelope` after everything sent before it; a write that fails gives the connection up.
    func send(_ envelope: Envelope) {
        outbound.async { [wire] in
            do { try wire.write(envelope) } catch { wire.shutDown() }
        }
    }

    /// Writes `envelope`, then ends the connection.
    func sendAndClose(_ envelope: Envelope) {
        outbound.async { [wire] in
            do { try wire.write(envelope) } catch { wire.shutDown() }
            wire.shutDown()
        }
    }

    /// Ends the connection now (a stop; the reader wakes). A write still queued then fails.
    func shutDown() { wire.shutDown() }

    /// Ends the connection once every write queued so far went out (or failed): a refusal sent just before is never lost.
    func shutDownAfterWrites() {
        outbound.async { [wire] in wire.shutDown() }
    }

    /// Waits until every write queued so far went out or failed (a later one finds the connection shut down).
    func drain() { outbound.sync {} }

    /// Has `group` wait for the same.
    func afterWrites(in group: DispatchGroup) { outbound.async(group: group) {} }
}

/// The service's socket server: an accept loop on a thread of its own (`LocalSocket.accept`, retried on `EINTR` and
/// `ECONNABORTED`), one reader thread per connection, and one task per connection that takes its frames in order: the
/// first must be `Hello`; after it, each request id must be new, and each request is then handled in a task of its own, so
/// a long one (`LoadSecrets` behind a Keychain dialog) never holds up a `StatusRequest`.
final class IPCServer: @unchecked Sendable {
    private let listener: Int32
    private let handler: any ServiceRequestHandling
    private let lock = NSLock()
    private var stopping = false
    private var connections: [ObjectIdentifier: ServiceConnection] = [:]
    private let acceptDone = DispatchSemaphore(value: 0)
    /// How often the accept loop looks at `stopping` while nobody connects.
    static let pollMilliseconds: Int32 = 100
    /// SVC-5 review fix 4: a connection that says no `Hello` in this long is closed; at most `maxConnections` at once (one
    /// more is closed as soon as it is accepted); at most `maxInFlight` requests handled at once per connection (one more
    /// is refused).
    static let helloTimeout: Duration = .seconds(5)
    static let maxConnections = 32
    static let maxInFlight = 8
    /// Connections with no checked owner proof share `maxConnections` less these: past that, one more closes the one of them
    /// that did nothing for longest, so none keeps its slot for good (by asking for `status` now and then, or by subscribing)
    /// and the owner's `Shutdown` and the app still get in.
    static let reservedForProved = 4
    /// How long a connection is safe from being closed to make room: time enough for its `Hello` and its first proof.
    private let grace: Duration
    /// SVC-5 fix-check: a greeted connection idle this long is closed (`EngineServiceConfig.connectionIdleTimeout`), so idle
    /// connections cannot fill `maxConnections` and lock the owner out.
    private let idleTimeout: Duration
    /// How long one frame to a client may take (tests: longer than the stop's limit).
    private let writeLimit: Duration
    /// The accept loop's pause after a failure that may last (tests count it).
    private let pause: @Sendable () -> Void

    init(listener: Int32, handler: any ServiceRequestHandling, idleTimeout: Duration = .seconds(60), grace: Duration = IPCServer.helloTimeout,
         writeLimit: Duration = WireConnection.sendTimeout, pause: @escaping @Sendable () -> Void = { usleepOnThread(milliseconds: 50) }) {
        self.listener = listener
        self.handler = handler
        self.idleTimeout = idleTimeout
        self.grace = grace
        self.writeLimit = writeLimit
        self.pause = pause
    }

    /// Looks at `connection` every `idleTimeout` while it is open, and closes it once it is idle that long.
    private func watchIdle(_ connection: ServiceConnection) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(idleTimeout.uptimeNanoseconds))) { [weak self] in
            guard let self else { return }
            let open = self.lock.withLock { !self.stopping && self.connections[ObjectIdentifier(connection)] != nil }
            guard open else { return }
            if connection.isIdle(for: self.idleTimeout) {
                connection.shutDown()
            } else {
                self.watchIdle(connection)
            }
        }
    }

    func start() {
        let thread = Thread { [self] in
            acceptLoop()
            acceptDone.signal()
        }
        thread.name = "brahma.engine.accept"
        thread.start()
    }

    /// Stops accepting, ends every connection and closes the listener (the caller removes the socket's name). What was
    /// answered goes out first (a `Shutdown`'s `Ack`): on every connection at once, and within `limit` in all, so clients that
    /// do not read hold up neither the others' answers nor the stop. What is left then is dropped.
    func stop(limit: Duration = IPCServer.stopLimit) {
        let deadline = DispatchTime.now() + .nanoseconds(Int(limit.uptimeNanoseconds))
        let open: [ServiceConnection] = lock.withLock {
            stopping = true
            return Array(connections.values)
        }
        let accepting = acceptDone.wait(timeout: deadline) == .timedOut
        let writes = DispatchGroup()
        open.forEach { $0.afterWrites(in: writes) }
        _ = writes.wait(timeout: deadline)
        open.forEach { $0.shutDown() }
        if !accepting { close(listener) }   // never under the accept loop: the number could be handed out again
    }

    /// The longest `stop` waits, for everything (launchd's own limit is `LaunchAgentPlist.exitTimeOut`).
    static let stopLimit: Duration = .seconds(5)

    /// Whether a failed accept says nothing about the next one: EINTR, EAGAIN, and a client that left before it was taken
    /// (ECONNABORTED, or EINVAL from the accepted socket's `SO_NOSIGPIPE`, SVC-9 fix-check N2: a pause for each client of a
    /// burst that left would leave the live ones waiting, and refused, behind them). Anything else, EINVAL from `accept`
    /// itself too, is retried after a pause, so a shortage of descriptors, or a listener gone bad, does not spin.
    static func retriesAtOnce(_ error: LocalSocketError) -> Bool {
        guard case .system(let operation, let code) = error else { return false }
        return [EINTR, ECONNABORTED, EAGAIN, EWOULDBLOCK].contains(code) || (operation == "SO_NOSIGPIPE" && code == EINVAL)
    }

    private var isStopping: Bool { lock.withLock { stopping } }

    private func acceptLoop() {
        while !isStopping {
            var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Self.pollMilliseconds)
            if ready <= 0 { continue }   // a timeout, or EINTR: look at `stopping` again
            let fd: Int32
            do throws(LocalSocketError) {
                fd = try LocalSocket.accept(listener)
            } catch {
                if !Self.retriesAtOnce(error) { pause() }
                continue
            }
            // The listener is blocking; the accepted socket is not (`WireConnection`): reads and writes wait in `poll`.
            let connection = ServiceConnection(wire: WireConnection.accepted(fd, writeLimit: writeLimit))
            enum Admission { case added, full, stopping }
            let admission: Admission = lock.withLock {
                guard !stopping else { return .stopping }
                makeRoom()
                guard connections.count < Self.maxConnections else { return .full }
                connections[ObjectIdentifier(connection)] = connection
                return .added
            }
            switch admission {
            case .stopping:
                connection.wire.close()
                return
            case .full:
                connection.wire.close()
                continue
            case .added:
                serve(connection)
            }
        }
    }

    /// Closes connections without a checked proof while they hold more than their share (`reservedForProved`). Under `lock`.
    private func makeRoom() {
        while connections.values.filter({ !$0.isProved }).count >= Self.maxConnections - Self.reservedForProved {
            guard let idlest = Self.idlest(of: Array(connections.values), grace: grace) else { return }
            connections.removeValue(forKey: ObjectIdentifier(idlest))   // its reader closes the descriptor
            idlest.shutDown()
        }
    }

    /// The connection of `candidates` to close when room is needed: no checked proof, past its grace, quiet for longest.
    private static func idlest(of candidates: [ServiceConnection], grace: Duration) -> ServiceConnection? {
        candidates.compactMap { c in c.evictable(grace: grace).map { (c, $0) } }.min { $0.1 < $1.1 }?.0
    }

    /// Closes the one of `candidates` that did nothing for longest (`idlest`); nil when none may be closed.
    func closeIdlest(of candidates: [ServiceConnection]) -> ServiceConnection? {
        guard let idlest = Self.idlest(of: candidates, grace: grace) else { return nil }
        lock.withLock { _ = connections.removeValue(forKey: ObjectIdentifier(idlest)) }
        idlest.shutDown()
        return idlest
    }

    private func serve(_ connection: ServiceConnection) {
        let (frames, continuation) = AsyncStream<Envelope>.makeStream()
        // The reader thread alone closes the descriptor, once it no longer reads it and every queued write went out (or
        // failed), so a descriptor number the system hands out again is never read or written by this connection.
        let reader = Thread { [weak self] in
            while true {
                let envelope: Envelope?
                do { envelope = try connection.wire.read(until: nil) } catch { envelope = nil }   // malformed or oversize: closed
                guard let envelope else { break }
                continuation.yield(envelope)
            }
            // At once, not when the service next looks: a request of this client may be waiting to act.
            connection.markClosed()
            continuation.finish()
            self?.forget(connection)
        }
        reader.name = "brahma.engine.connection"
        reader.start()
        // No `Hello` within `helloTimeout`: the connection ends (the reader wakes and closes it).
        let helloDeadline = DispatchTime.now() + .milliseconds(Int(Self.helloTimeout.components.seconds) * 1000)
        DispatchQueue.global().asyncAfter(deadline: helloDeadline) {
            if connection.greeted == nil { connection.shutDown() }
        }
        let handler = self.handler
        Task.detached {
            var greeted = false
            for await envelope in frames {
                guard envelope.kind == .request else { connection.shutDown(); break }
                if !greeted {
                    // A client of another wire version: told so, in this version's words, and the connection ends.
                    if envelope.type == Hello.type, envelope.v != WireProtocol.version {
                        connection.sendAndClose(Self.refusal(to: envelope, .protocolMismatch(engine: WireProtocol.version, client: envelope.v)))
                        break
                    }
                    guard envelope.type == Hello.type, let hello = Self.decodeHello(envelope) else { connection.shutDown(); break }
                    let (answer, keep) = await handler.hello(hello, envelope: envelope, connection: connection)
                    guard keep else { connection.sendAndClose(answer); break }
                    connection.send(answer)
                    greeted = true
                    self.watchIdle(connection)
                    _ = connection.admit(id: envelope.id)
                    continue
                }
                guard connection.admit(id: envelope.id) else {
                    connection.send(Self.refusal(to: envelope, .refused("that request id was already used on this connection")))
                    continue
                }
                // Strict decoding (SVC-4 security review): a body with a key its request type does not know is refused.
                guard Self.bodyIsStrict(envelope) else {
                    connection.send(Self.refusal(to: envelope, .refused("malformed request")))
                    continue
                }
                guard connection.admitInFlight() else {
                    connection.send(Self.refusal(to: envelope, .refused("too many requests at once on this connection")))
                    continue
                }
                Task.detached {
                    if let answer = await handler.handle(envelope, connection: connection) { connection.send(answer) }
                    connection.finished()
                }
            }
            connection.shutDownAfterWrites()   // after the last answer went out; wakes the reader, which closes
            await handler.closed(connection)
        }
    }

    /// How many connections are open (tests).
    var openConnections: Int { lock.withLock { connections.count } }

    private func forget(_ connection: ServiceConnection) {
        lock.withLock { _ = connections.removeValue(forKey: ObjectIdentifier(connection)) }
        connection.drain()
        connection.wire.close()
    }

    private static func decodeHello(_ envelope: Envelope) -> Hello? {
        do { return try envelope.decodeStrict(Hello.self) } catch { return nil }
    }

    /// Whether the request's body reads strictly as its type (`Envelope.decodeStrict`). A type this build does not know
    /// passes here: the policy table refuses it.
    static func bodyIsStrict(_ envelope: Envelope) -> Bool {
        guard let type = WireMessages.requestTypes.first(where: { $0.type == envelope.type }) else { return true }
        func reads<T: WireRequest>(_ t: T.Type) -> Bool {
            do {
                _ = try envelope.decodeStrict(t)
                return true
            } catch {
                return false
            }
        }
        return reads(type)
    }

    static func refusal(to request: Envelope, _ error: WireError) -> Envelope {
        let body: JSONValue
        do { body = try Envelope.bodyOf(error) } catch { body = .null }
        return Envelope(id: request.id, kind: .response, type: WireError.type, body: body)
    }
}

/// A short pause on a plain thread (never a cooperative one).
private func usleepOnThread(milliseconds: Int) {
    Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
}
