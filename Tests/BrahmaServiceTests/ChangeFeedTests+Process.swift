import Foundation
import Testing
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore

/// Plan P Task 6 (POL-2): the change feed in the in-process service, end to end over the socket. Real time and a real engine,
/// so process tier; the feed's logic is unit-tested in `ChangeFeedTests`.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct ChangeFeedProcessTests {
    static func insertUnpriced(_ store: Store, _ model: String) throws {
        try store.writer.write { db in
            try db.execute(sql: "INSERT INTO gatewayUnpriced (provider, model, at) VALUES ('p', ?, ?)", arguments: [model, Date()])
        }
    }

    /// The first event that `accepts`, from `changes`; the suite's time limit bounds the wait.
    static func next(_ changes: inout AsyncStream<ChangedEvent>.Iterator, where accepts: (ChangedEvent) -> Bool) async throws -> ChangedEvent {
        while true {
            let event = try #require(await changes.next(), "the changes stream ended")
            if accepts(event) { return event }
        }
    }

    /// An `EngineClient` subscribed to `changes` gets the counters at once, then an event when another connection (the
    /// harness's own Store, standing in for the CLI or an agent's `brahma mcp`) writes; past the idle close too, since a
    /// subscription is exempt from it.
    @Test func serviceStreamDeliversChanged() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionIdleTimeout = .seconds(1)
        h.start(h.deps(), config: config)
        try await h.waitFor { $0 == .running }
        let client = h.client()
        var changes = await client.changes().makeAsyncIterator()
        let first = try #require(await changes.next())
        #expect(first.epoch == (try h.store.changeSeqs()).epoch)
        #expect(Set(first.seqs.keys) == Set(Topic.allCases))
        // Twice the idle timeout with nothing sent by the client: the subscription keeps the connection.
        try await Task.sleep(for: .milliseconds(2500))
        try Self.insertUnpriced(h.store, "m1")
        let moved = try await Self.next(&changes) { ($0.seqs[.usage] ?? 0) > (first.seqs[.usage] ?? 0) }
        #expect(moved.epoch == first.epoch)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// Review Focus 2: a restore through the service (suspend, restore, resume) replaces the database; the subscriber gets
    /// the new epoch once the service reopens its Store, which tells it to reload everything.
    @Test func restoreThroughServicePushesNewEpoch() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let client = h.client()
        var changes = await client.changes().makeAsyncIterator()
        let first = try #require(await changes.next())
        let snapshot = try BackupService(paths: h.paths, writer: h.store.writer).snapshot(reason: .manual)
        let paths = h.paths
        _ = try await onOwnThread {
            let backups = BackupService(paths: paths)
            let plan = try backups.planRestore(snapshot: snapshot, date: nil) {
                EngineSuspension.probe(paths: $0, timeout: .seconds(2), checkInProcess: false)
            }
            return try backups.restore(plan)
        }
        try await h.waitFor { $0 == .running }
        let restored = try await Self.next(&changes) { $0.epoch != first.epoch }
        #expect(restored.epochChanged(since: first) && restored.moved(since: first) == Set(Topic.allCases))
        let reopened = try Store(path: paths.database.path, migrations: .apply)
        #expect(restored.epoch == (try reopened.changeSeqs()).epoch)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// The Subscribe an engine of a build before Plan P could read: its `EventStream` had `state` and `log` only.
    struct OlderSubscribe: Codable {
        enum Stream: String, Codable { case state, log }
        var streams: Set<Stream>
    }

    /// An engine of an older build, answering a Subscribe as it does: its strict body check (`IPCServer.bodyIsStrict`)
    /// cannot read a stream it does not know and refuses "malformed request"; else an `Ack` and one state event.
    static func olderEngine(_ service: FakeService, _ request: Envelope) -> [Envelope] {
        guard request.type == Subscribe.type else { return [] }
        guard (try? request.decodeStrict(OlderSubscribe.self)) != nil else {
            return [service.reply(to: request, WireError.refused("malformed request"), type: WireError.type)]
        }
        return [service.reply(to: request, Ack(), type: Subscribe.type),
                Envelope(id: 0, kind: .event, type: ServiceEvent.type, body: (try? Envelope.bodyOf(ServiceEvent.state(.running))) ?? .null)]
    }

    static func subscribes(_ service: FakeService) -> [Set<EventStream>] {
        service.received.filter { $0.type == Subscribe.type }.compactMap { try? $0.decode(Subscribe.self).streams }
    }

    /// A new client and an engine of an older build (its Welcome lists no capabilities): `changes` is never asked for; the
    /// changes stream ends, the state stream goes on.
    @Test func olderEngineEndsOnlyTheChangesStream() async throws {
        let service = try FakeService(answer: Self.olderEngine)
        let client = EngineClient(paths: service.paths, role: .app, build: service.stamp)
        var state = await client.events([.state]).makeAsyncIterator()
        var changes = await client.changes().makeAsyncIterator()
        #expect(await changes.next() == nil, "the changes stream ends")
        #expect(await state.next() == .state(.running), "the state stream does not")
        await client.close()
        service.finish()
        #expect(!Self.subscribes(service).isEmpty && Self.subscribes(service).allSatisfy { !$0.contains(.changes) },
                "decided from the Welcome: \(Self.subscribes(service))")
    }

    /// The fallback: an engine that lists `changes` yet refuses it the way an older build does. The Subscribe is sent again
    /// without it; only the changes stream ends.
    @Test func olderEngineRefusalDropsOnlyChanges() async throws {
        let service = try FakeService(capabilities: WireCapability.all, answer: Self.olderEngine)
        let client = EngineClient(paths: service.paths, role: .app, build: service.stamp)
        var state = await client.events([.state]).makeAsyncIterator()
        var changes = await client.changes().makeAsyncIterator()
        #expect(await changes.next() == nil, "the changes stream ends")
        #expect(await state.next() == .state(.running), "the state stream does not")
        await client.close()
        service.finish()
        #expect(Self.subscribes(service).contains { $0.contains(.changes) }, "it was asked for")
        #expect(Self.subscribes(service).last == [.state], "then the rest without it")
    }

    /// Any other refusal of a Subscribe naming `changes` is not retried: as before, every stream of it ends.
    @Test func otherRefusalIsNotRetried() async throws {
        let service = try FakeService(capabilities: WireCapability.all) { service, request in
            guard request.type == Subscribe.type else { return [] }
            return [service.reply(to: request, WireError.refused("too many event subscriptions without the owner's proof"),
                                  type: WireError.type)]
        }
        let client = EngineClient(paths: service.paths, role: .app, build: service.stamp)
        var events = await client.events([.state, .changes]).makeAsyncIterator()
        #expect(await events.next() == nil, "the whole subscription ends")
        await client.close()
        service.finish()
        #expect(Self.subscribes(service) == [[.state, .changes]], "sent once, not again without changes")
        #expect(!EngineClient.isUnknownStreamRefusal(.buildMismatch(engine: service.stamp, client: service.stamp)))
        #expect(!EngineClient.isUnknownStreamRefusal(.protocolMismatch(engine: 1, client: 2)))
        #expect(!EngineClient.isUnknownStreamRefusal(.ownerProofRequired))
        #expect(EngineClient.isUnknownStreamRefusal(.refused("malformed request")))
    }
}
