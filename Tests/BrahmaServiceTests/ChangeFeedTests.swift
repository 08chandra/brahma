import Foundation
import Testing
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore

/// A change source the tests drive: a version they bump by hand, counters they set, and a count of reads.
final class FakeChangeSource: ChangeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var version: Int64 = 1
    private var event: ChangedEvent
    private(set) var reads = 0
    private(set) var closed = false

    /// Runs inside each `read()`, before it answers (a test holds a read here).
    let duringRead: (@Sendable () -> Void)?

    init(epoch: String = "e1", duringRead: (@Sendable () -> Void)? = nil) {
        self.duringRead = duringRead
        event = ChangedEvent(epoch: epoch, seqs: Dictionary(uniqueKeysWithValues: Topic.allCases.map { ($0, Int64(0)) }))
    }

    var readCount: Int { lock.withLock { reads } }
    var isClosed: Bool { lock.withLock { closed } }

    /// A commit by another connection: `topic` moves by one.
    func write(_ topic: Topic) {
        lock.withLock {
            version += 1
            event.seqs[topic, default: 0] += 1
        }
    }

    func dataVersion() throws -> Int64 { lock.withLock { version } }
    func read() throws -> ChangedEvent {
        duringRead?()
        return lock.withLock { reads += 1; return event }
    }
    func close() throws { lock.withLock { closed = true } }
}

/// What a subscriber was sent.
final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ChangedEvent] = []
    var events: [ChangedEvent] { lock.withLock { items } }
    func append(_ event: ChangedEvent) { lock.withLock { items.append(event) } }
}

/// Plan P Task 6 (POL-2; spec §5.5): the service's change feed, driven by hand (`ChangeFeedTrigger.manual`, a manual clock).
@Suite(.scratch, .timeLimit(.minutes(1)))
struct ChangeFeedTests {
    final class Key {}

    static func feed(_ source: FakeChangeSource, clock: ManualAwakeClock = ManualAwakeClock()) -> ChangeFeed {
        let feed = ChangeFeed(clock: clock, trigger: .manual)
        feed.setSource { source }
        return feed
    }

    @Test func unchangedDataVersionReadsNothing() {
        let source = FakeChangeSource()
        let feed = Self.feed(source)
        // No subscriber: nothing is read at all.
        #expect(feed.check() == nil && source.readCount == 0)
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        #expect(feed.check() != nil && source.readCount == 1)
        for _ in 0..<5 { #expect(feed.check() == nil) }
        #expect(source.readCount == 1, "data_version did not move: the counters are not read again")
        source.write(.work)
        #expect(feed.check()?.seqs[.work] == 1 && source.readCount == 2)
        withExtendedLifetime(key) {}
    }

    @Test func externalWritePushesTopics() throws {
        // The real source: a read-only connection of its own on a file database, and a write through a second Store (another
        // process, as far as the database can tell).
        let path = try tempDir().appending(path: "brahma.sqlite").path
        let store = try Store(path: path, migrations: .apply)
        let other = try Store(path: path, migrations: .refuseIfPending)
        let clock = ManualAwakeClock()
        let feed = ChangeFeed(clock: clock, trigger: .manual)
        feed.setSource { try store.openChangeWatch() }
        defer { feed.stop() }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()
        let first = try #require(sent.events.first)
        #expect(first == (try store.changeSeqs()))
        try other.writer.write { db in
            try db.execute(sql: "INSERT INTO gatewayUnpriced (provider, model, at) VALUES ('p', 'm', ?)", arguments: [Date()])
        }
        clock.advance(by: .seconds(1))
        feed.check()
        #expect(sent.events.count == 2)
        #expect(sent.events.last?.moved(since: first) == [.usage])
        withExtendedLifetime(key) {}
    }

    @Test func coalescesBursts() {
        let source = FakeChangeSource()
        let clock = ManualAwakeClock()
        let feed = Self.feed(source, clock: clock)
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()   // the current counters, at once
        #expect(sent.events.count == 1)
        // Fifty writes within the next 100 ms, each seen by a check: nothing more goes out inside the window.
        for _ in 0..<50 {
            clock.advance(by: .milliseconds(1))
            source.write(.work)
            feed.check()
        }
        #expect(sent.events.count == 1)
        // The first check after the window sends one event with the final counters.
        clock.advance(by: .milliseconds(50))
        feed.check()
        #expect(sent.events.count == 2)
        #expect(sent.events.last?.seqs[.work] == 50)
        // Quiet since: the next change goes out at once (leading edge).
        clock.advance(by: .milliseconds(500))
        source.write(.inbox)
        feed.check()
        #expect(sent.events.count == 3 && sent.events.last?.seqs[.inbox] == 1)
        // Nothing new: nothing sent.
        clock.advance(by: .seconds(1))
        feed.check()
        #expect(sent.events.count == 3)
        withExtendedLifetime(key) {}
    }

    @Test func subscriberGetsCurrentSeqsOnSubscribe() {
        let source = FakeChangeSource()
        let clock = ManualAwakeClock()
        let feed = Self.feed(source, clock: clock)
        let a = Key(), b = Key(), sentA = Sent(), sentB = Sent()
        feed.subscribe(ObjectIdentifier(a)) { sentA.append($0) }
        source.write(.agents)
        feed.check()
        clock.advance(by: .seconds(1))
        feed.subscribe(ObjectIdentifier(b)) { sentB.append($0) }
        feed.check()
        #expect(sentB.events.map { $0.seqs[.agents] } == [1], "the newcomer gets the counters as they stand")
        #expect(sentA.events.count == 1, "the first subscriber already has them: nothing again")
        feed.unsubscribe(ObjectIdentifier(a))
        source.write(.agents)
        clock.advance(by: .seconds(1))
        feed.check()
        #expect(sentA.events.count == 1 && sentB.events.count == 2)
        withExtendedLifetime((a, b)) {}
    }

    /// The source follows the Store: closed with it, reopened and read in full with the next; the same counters again send
    /// nothing, a new epoch (a restore) sends at once.
    @Test func sourceFollowsTheStore() {
        let first = FakeChangeSource()
        let clock = ManualAwakeClock()
        let feed = Self.feed(first, clock: clock)
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()
        #expect(sent.events.count == 1)
        feed.setSource(nil)
        #expect(first.isClosed, "closed at once (a suspend, a restore)")
        clock.advance(by: .seconds(1))
        #expect(feed.check() == nil && sent.events.count == 1)
        let same = FakeChangeSource()
        feed.setSource { same }
        feed.check()
        #expect(same.readCount == 1 && sent.events.count == 1, "read in full; unchanged counters are not sent again")
        let restored = FakeChangeSource(epoch: "e2")
        feed.setSource { restored }
        feed.check()
        #expect(same.isClosed && sent.events.count == 2 && sent.events.last?.epoch == "e2")
        feed.stop()
        #expect(restored.isClosed && feed.subscriberCount == 0)
        withExtendedLifetime(key) {}
    }

    /// A source that cannot be opened (no Store yet) or fails a read is retried at the next check, never an error.
    @Test func unopenableSourceRetried() {
        let source = FakeChangeSource()
        let clock = ManualAwakeClock()
        let feed = ChangeFeed(clock: clock, trigger: .manual)
        let attempts = Counter()
        feed.setSource {
            struct NotYet: Error {}
            if attempts.next() < 3 { throw NotYet() }
            return source
        }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()
        feed.check()
        #expect(sent.events.isEmpty)
        feed.check()
        #expect(sent.events.count == 1 && attempts.value == 3)
        withExtendedLifetime(key) {}
    }

    /// A check reads without holding the feed's lock: while a read is held (a busy database), subscribing, unsubscribing and
    /// replacing the source return at once, and what the held read returns, from a source no longer current, is dropped.
    @Test func readsOutsideTheLock() {
        let inRead = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let slow = FakeChangeSource(epoch: "old") {
            inRead.signal()
            release.wait()
        }
        let feed = ChangeFeed(clock: ManualAwakeClock(), trigger: .manual)
        feed.setSource { slow }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        let checkedResult = Sent(), checkDone = DispatchSemaphore(value: 0)
        Thread {
            if let event = feed.check() { checkedResult.append(event) }
            checkDone.signal()
        }.start()
        inRead.wait()
        // The read is held: none of these waits for it.
        let other = Key()
        feed.subscribe(ObjectIdentifier(other)) { _ in }
        feed.unsubscribe(ObjectIdentifier(other))
        let fresh = FakeChangeSource(epoch: "new")
        feed.setSource { fresh }
        release.signal()
        checkDone.wait()
        #expect(checkedResult.events.isEmpty, "the stale read is dropped")
        #expect(slow.isClosed, "the source opened for it, replaced meanwhile, is closed by the check that opened it")
        #expect(sent.events.isEmpty)
        feed.check()
        #expect(sent.events.map(\.epoch) == ["new"])
        withExtendedLifetime(key) {}
    }

    /// A suspend (`setSource(nil)`) during an open in progress: it returns only once what that open made is closed (the
    /// check that opened it finds the source replaced and closes it before reading), so a restore's openers check right
    /// after finds nothing open. The opener holds until the feed's generation moved, i.e. until `setSource(nil)` began.
    @Test func noSourceWaitsForAnOpenInProgress() {
        let slow = FakeChangeSource(epoch: "slow")
        let inOpen = DispatchSemaphore(value: 0)
        let feed = ChangeFeed(clock: ManualAwakeClock(), trigger: .manual)
        feed.setSource {
            let before = feed.currentGeneration
            inOpen.signal()
            while feed.currentGeneration == before { sched_yield() }
            return slow
        }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        let checkedResult = Sent(), checkDone = DispatchSemaphore(value: 0)
        Thread {
            if let event = feed.check() { checkedResult.append(event) }
            checkDone.signal()
        }.start()
        inOpen.wait()
        feed.setSource(nil)
        #expect(slow.isClosed, "closed before setSource(nil) returned")
        checkDone.wait()
        #expect(checkedResult.events.isEmpty && sent.events.isEmpty, "nothing read from it, nothing sent")
        #expect(slow.readCount == 0)
        feed.check()
        #expect(sent.events.isEmpty, "no source now")
        withExtendedLifetime(key) {}
    }

    /// The timer loop runs only while anyone subscribes, and ends with the last subscriber.
    @Test func timerRunsOnlyWhileSubscribed() async {
        let source = FakeChangeSource()
        let clock = ManualAwakeClock()
        let feed = ChangeFeed(clock: clock, trigger: .timer(ChangeFeed.checkInterval))
        feed.setSource { source }
        #expect(!feed.isChecking)
        let key = Key()
        let (events, continuation) = AsyncStream.makeStream(of: ChangedEvent.self)
        feed.subscribe(ObjectIdentifier(key)) { continuation.yield($0) }
        #expect(feed.isChecking)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() != nil, "the first check runs at once")
        source.write(.events)
        // The loop sleeps one interval between checks: once it sleeps, advancing the clock past the interval wakes the next.
        func wakeTheLoop() async {
            while feed.isChecking {
                if clock.sleeperCount > 0 {
                    clock.advance(by: ChangeFeed.checkInterval)
                    return
                }
                await Task.yield()
            }
        }
        await wakeTheLoop()
        #expect(await iterator.next()?.seqs[.events] == 1)
        feed.unsubscribe(ObjectIdentifier(key))
        await wakeTheLoop()
        while feed.isChecking { await Task.yield() }
        #expect(source.readCount == 2, "no read after the last subscriber left")
        feed.stop()
        withExtendedLifetime(key) {}
    }

    /// Wire and policy: a `changes` subscription needs no proof, is for the app and the CLI, and is served under a build
    /// mismatch, when unhealthy and while suspended, like the state stream; with the log it falls under the log row.
    @Test func changesStreamPolicy() throws {
        func row(_ streams: Set<EventStream>) throws -> RequestPolicy.Row? {
            RequestPolicy.row(for: Envelope(id: 1, kind: .request, type: Subscribe.type, body: try Envelope.bodyOf(Subscribe(streams: streams))))
        }
        let changes = try #require(try row([.changes]))
        #expect(changes.key == .subscribeChanges && changes.proof == .none && changes.roles == [.app, .cli])
        #expect(changes.underBuildMismatch == .served && changes.whenUnhealthy == .served && changes.whileSuspended == .served)
        #expect(try row([.state, .changes])?.key == .subscribeChanges)
        #expect(try row([.log, .changes])?.key == .subscribeLog)
        // The event round-trips as an event envelope.
        let event = ServiceEvent.changed(ChangedEvent(epoch: "e", seqs: [.work: 2]))
        let envelope = Envelope(id: 0, kind: .event, type: ServiceEvent.type, body: try Envelope.bodyOf(event))
        #expect(try envelope.decode(ServiceEvent.self) == event)
    }
}
