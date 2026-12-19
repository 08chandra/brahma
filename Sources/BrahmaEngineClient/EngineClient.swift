import Foundation
import BrahmaFoundation
import BrahmaSafety

/// The async client of the engine service (Plan R Task 14): the app's and `brahma engine …`'s. One connection at a time; a
/// dedicated reader thread feeds every frame, in order, to the actor, which matches responses to their requests by id and
/// hands events to `events(_:ownerKey:)` subscribers. While anyone is subscribed, a lost connection is re-made with the
/// reconnect backoff (0.1 s doubling to 5 s, reset on success) and the subscription sent again. Call `close()` when done.
/// Writes go out on the connection's own queue (`WireConnection.enqueue`), never on the actor; the owner key is never kept:
/// each call is handed it, and a subscription asks its `ownerKey` provider each time it subscribes.
public actor EngineClient {
    public nonisolated let paths: BrahmaPaths
    public nonisolated let role: ClientRole
    public nonisolated let build: BuildStamp?
    public static let defaultTimeout: Duration = .seconds(10)

    public private(set) var welcome: Welcome?
    private var connection: WireConnection?
    private var generation = 0
    private var nextId: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<Envelope, any Error>] = [:]
    private var subscribers: [UUID: AsyncStream<ServiceEvent>.Continuation] = [:]
    /// The streams each subscriber asked for (only to end the `changes`-only ones when an older engine refuses that stream).
    private var subscriberStreams: [UUID: Set<EventStream>] = [:]
    private var subscription: (streams: Set<EventStream>, ownerKey: (@Sendable () -> Data?)?)?
    private var backoff = ReconnectBackoff()
    private var reconnecting: Task<Void, Never>?
    private var connecting: Task<Welcome, any Error>?
    private var isClosed = false

    public init(paths: BrahmaPaths, role: ClientRole, build: BuildStamp?) {
        self.paths = paths
        self.role = role
        self.build = build
    }

    /// Connects and says `Hello` (once; later calls return the same `Welcome` while the connection lasts, and calls made
    /// while a connect is in flight wait for that one instead of opening a second connection).
    @discardableResult
    public func connect() async throws -> Welcome {
        if let welcome, connection != nil { return welcome }
        if let connecting { return try await connecting.value }
        let attempt = Task { try await self.openAndGreet() }
        connecting = attempt
        defer { connecting = nil }
        return try await attempt.value
    }

    private func openAndGreet() async throws -> Welcome {
        guard !isClosed else { throw EngineClientError.closed }
        let c = try WireConnection.connect(paths)
        generation += 1
        connection = c
        welcome = nil
        nextId = 1
        startReader(c, generation: generation)
        do {
            let hello = try RequestCodec.envelope(Hello(role: role, build: build, pid: getpid()), id: takeId(), ownerKey: nil, nonce: Data())
            let w = try RequestCodec.welcome(try await roundTrip(hello, on: c, timeout: Self.defaultTimeout))
            welcome = w
            backoff.succeeded()
            return w
        } catch {
            c.shutDown()
            if connection === c { connection = nil }
            throw error
        }
    }

    public func status(timeout: Duration = defaultTimeout) async throws -> EngineStatusReport {
        try await send(StatusRequest(), timeout: timeout)
    }

    /// Sends `request` and waits for its response. With `ownerKey`, the request carries the owner proof; every connection
    /// was checked at connect to be answered by the service `service.lock` names.
    public func send<R: WireRequest>(_ request: R, ownerKey: Data? = nil, timeout: Duration = defaultTimeout) async throws -> R.Response {
        let (c, envelope) = try await prepare(request, ownerKey: ownerKey)
        return try RequestCodec.response(try await roundTrip(envelope, on: c, timeout: timeout), to: R.self)
    }

    /// Ruling R-R2 (for REL-5's `UpgradeHolding`): holds the engine (nothing new starts; running turns finish) while an update
    /// waits, for `leaseSeconds` of awake time (clamped to 60–600 by the service); sent again with the same `holder`
    /// (`HoldForUpgrade.newHolder()`, one per hold), it renews the lease.
    public func holdForUpgrade(ownerKey: Data, holder: String, leaseSeconds: Int = 600, timeout: Duration = defaultTimeout) async throws -> HoldStatus {
        try await send(HoldForUpgrade(leaseSeconds: leaseSeconds, holder: holder), ownerKey: ownerKey, timeout: timeout)
    }

    /// Ends `holder`'s update hold (no other holder's, no other reason); no hold standing is not an error.
    public func releaseHold(ownerKey: Data, holder: String, timeout: Duration = defaultTimeout) async throws -> HoldStatus {
        try await send(ReleaseHold(holder: holder), ownerKey: ownerKey, timeout: timeout)
    }

    /// Asks for a tick soon; nothing answers a nudge.
    public func nudge() async throws {
        let (c, envelope) = try await prepare(Nudge(), ownerKey: nil)
        c.enqueue(envelope)
    }

    /// The service's events on `streams` (a log stream needs the owner key, which `ownerKey` is asked for each time the
    /// subscription is sent, so the key is never held here). Subscriptions add up: every stream gets every subscribed event.
    /// Kept across reconnects; ends when the client is closed, or when the service refuses the subscription. One exception:
    /// `changes` (Plan P Task 6) is asked for only from an engine whose Welcome lists it (`WireCapability.changes`), and
    /// dropped too when an engine refuses it the way an older build does (`isUnknownStreamRefusal`); the rest is subscribed
    /// without it, and only the subscribers that asked for nothing else end. Any other refusal ends every stream.
    public func events(_ streams: Set<EventStream>, ownerKey: (@Sendable () -> Data?)? = nil) -> AsyncStream<ServiceEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: ServiceEvent.self, bufferingPolicy: .bufferingNewest(256))
        guard !isClosed else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        subscribers[id] = continuation
        subscriberStreams[id] = streams
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        subscription = ((subscription?.streams ?? []).union(streams), ownerKey ?? subscription?.ownerKey)
        Task { await self.subscribeOrRetry() }
        return stream
    }

    /// Ends the connection, every subscription and every wait.
    public func close() {
        isClosed = true
        reconnecting?.cancel()
        reconnecting = nil
        connection?.shutDown()
        connection = nil
        welcome = nil
        for continuation in subscribers.values { continuation.finish() }
        subscribers = [:]
        subscriberStreams = [:]
        failPending(EngineClientError.closed)
    }

    // MARK: Internals

    private func takeId() -> UInt64 {
        defer { nextId += 1 }
        return nextId
    }

    private func prepare<R: WireRequest>(_ request: R, ownerKey: Data?) async throws -> (WireConnection, Envelope) {
        let w = try await self.connect()
        guard let c = connection else { throw EngineClientError.closed }
        return (c, try RequestCodec.envelope(request, id: takeId(), ownerKey: ownerKey, nonce: w.nonce))
    }

    private func roundTrip(_ envelope: Envelope, on c: WireConnection, timeout: Duration) async throws -> Envelope {
        let id = envelope.id
        let timer = Task { [weak self] in
            do { try await AwakeTime.sleep(for: timeout) } catch { return }
            await self?.expire(id)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Envelope, any Error>) in
            pending[id] = continuation
            c.enqueue(envelope) { [weak self] error in
                guard let error else { return }
                Task { await self?.writeFailed(id, error) }
            }
        }
    }

    private func writeFailed(_ id: UInt64, _ error: any Error) { pending.removeValue(forKey: id)?.resume(throwing: error) }

    private func expire(_ id: UInt64) { pending.removeValue(forKey: id)?.resume(throwing: EngineClientError.timedOut) }

    private func failPending(_ error: EngineClientError) {
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }

    /// One reader thread per connection, feeding an ordered stream the actor drains; it closes the descriptor when done.
    private func startReader(_ c: WireConnection, generation: Int) {
        let (frames, sink) = AsyncStream.makeStream(of: Envelope.self)
        let thread = Thread {
            while true {
                let envelope: Envelope?
                do { envelope = try c.read(until: nil) } catch { break }
                guard let envelope else { break }
                sink.yield(envelope)
            }
            c.close()
            sink.finish()
        }
        thread.name = "brahma-engine-client-reader"
        thread.start()
        Task { [weak self] in
            for await envelope in frames {
                guard let self else { return }
                await self.deliver(envelope, generation: generation)
            }
            await self?.connectionEnded(generation: generation)
        }
    }

    private func deliver(_ envelope: Envelope, generation: Int) {
        guard generation == self.generation else { return }
        switch envelope.kind {
        case .response:
            pending.removeValue(forKey: envelope.id)?.resume(returning: envelope)
        case .event:
            let event: ServiceEvent
            do { event = try envelope.decode(ServiceEvent.self) } catch { return }   // an event this build does not know
            for continuation in subscribers.values { continuation.yield(event) }
        case .request:
            return
        }
    }

    private func connectionEnded(generation: Int) {
        guard generation == self.generation else { return }
        connection = nil
        welcome = nil
        failPending(.closed)
        if !subscribers.isEmpty { scheduleReconnect() }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        subscriberStreams.removeValue(forKey: id)
        if subscribers.isEmpty { subscription = nil }
    }

    private func subscribeOrRetry() async {
        guard var s = subscription, !isClosed else { return }
        do {
            // Plan P Task 6: `changes` is asked for only from an engine that lists it in its Welcome. One that does not
            // (an older build) would refuse the whole Subscribe; the others are asked for without it, and only the
            // subscribers of nothing but `changes` end.
            if s.streams.contains(.changes), !(try await self.connect()).serves(WireCapability.changes) {
                dropChangesStream()
                guard let rest = subscription, !isClosed else { return }
                s = rest
            }
            _ = try await send(Subscribe(streams: s.streams), ownerKey: s.streams.contains(.log) ? s.ownerKey?() : nil)
        } catch let error as WireError {
            // The fallback: an engine that listed `changes` and still refuses it the way an older build does.
            if s.streams.contains(.changes), Self.isUnknownStreamRefusal(error) {
                dropChangesStream()
                await subscribeOrRetry()
                return
            }
            // Refused (a log stream without the owner's proof, say): asking again changes nothing; the streams end.
            for continuation in subscribers.values { continuation.finish() }
            subscribers = [:]
            subscriberStreams = [:]
            subscription = nil
        } catch {
            scheduleReconnect()
        }
    }

    /// How an engine that cannot read a stream in a Subscribe refuses it: its strict body check (`IPCServer.bodyIsStrict`,
    /// which every build since SVC-4 runs first) answers "malformed request"; a request it has no policy row for answers
    /// "the engine does not know that request". Any other refusal is not about the stream.
    static func isUnknownStreamRefusal(_ error: WireError) -> Bool {
        guard case .refused(let why) = error else { return false }
        return why == "malformed request" || why == "the engine does not know that request"
    }

    /// Takes `changes` out of the subscription: a subscriber of it alone ends, one of more streams keeps the rest.
    private func dropChangesStream() {
        for (id, streams) in subscriberStreams where streams.contains(.changes) {
            let rest = streams.subtracting([.changes])
            if rest.isEmpty {
                subscriberStreams.removeValue(forKey: id)
                subscribers.removeValue(forKey: id)?.finish()
            } else {
                subscriberStreams[id] = rest
            }
        }
        if subscribers.isEmpty {
            subscription = nil
        } else if let s = subscription {
            subscription = (s.streams.subtracting([.changes]), s.ownerKey)
        }
    }

    private func scheduleReconnect() {
        guard !isClosed, reconnecting == nil, !subscribers.isEmpty else { return }
        backoff.failed()
        let wait = backoff.pending ?? ReconnectBackoff.initial
        reconnecting = Task { [weak self] in
            do { try await AwakeTime.sleep(for: wait) } catch { return }
            await self?.reconnectNow()
        }
    }

    private func reconnectNow() async {
        reconnecting = nil
        guard !isClosed, !subscribers.isEmpty else { return }
        await subscribeOrRetry()
    }
}
