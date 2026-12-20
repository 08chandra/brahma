import Foundation
import Testing
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore

/// A change source whose reads fail while the test says so (the file went away under it: a restore).
final class FailingChangeSource: ChangeSource, @unchecked Sendable {
    struct Gone: Error {}
    private let lock = NSLock()
    private var failVersion = false, failRead = false, closed = false
    private let event: ChangedEvent

    init(epoch: String) {
        event = ChangedEvent(epoch: epoch, seqs: Dictionary(uniqueKeysWithValues: Topic.allCases.map { ($0, Int64(0)) }))
    }

    var isClosed: Bool { lock.withLock { closed } }
    func fail(version: Bool = false, read: Bool = false) { lock.withLock { failVersion = version; failRead = read } }

    /// Always 1: a fresh connection to another file answers the same number as the one before it.
    func dataVersion() throws -> Int64 {
        if lock.withLock({ failVersion }) { throw Gone() }
        return 1
    }
    func read() throws -> ChangedEvent {
        if lock.withLock({ failRead }) { throw Gone() }
        return event
    }
    func close() throws { lock.withLock { closed = true } }
}

/// Final review, a mutation that survived: after a read that failed the feed must let its source go (closed: a restore's
/// openers check finds nothing open) and open and read the next one in full, even when that one's `data_version` is the
/// number last seen.
extension ChangeFeedTests {
    @Test func aFailedReadDropsTheSourceAndTheNextOneIsReadInFull() {
        let first = FailingChangeSource(epoch: "e1"), second = FailingChangeSource(epoch: "e2")
        let clock = ManualAwakeClock()
        let feed = ChangeFeed(clock: clock, trigger: .manual)
        let opens = Counter()
        feed.setSource { opens.next() == 1 ? first : second }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()
        #expect(sent.events.map(\.epoch) == ["e1"] && opens.value == 1)
        clock.advance(by: .seconds(10))   // past the coalescing window: the next event is sent at once

        first.fail(version: true)
        #expect(feed.check() == nil, "a failed read is no event and no error")
        #expect(first.isClosed, "the source that failed is closed at once")
        #expect(opens.value == 1)
        // The next check opens again. The new source answers the version last seen: it is read all the same.
        let event = feed.check()
        #expect(opens.value == 2)
        #expect(event?.epoch == "e2")
        #expect(sent.events.map(\.epoch) == ["e1", "e2"])
        #expect(!second.isClosed)
        withExtendedLifetime(key) {}
    }

    /// The same when `data_version` answered and the counters' read failed.
    @Test func aFailedCountersReadDropsTheSourceToo() {
        let first = FailingChangeSource(epoch: "e1"), second = FailingChangeSource(epoch: "e2")
        let feed = ChangeFeed(clock: ManualAwakeClock(), trigger: .manual)
        let opens = Counter()
        first.fail(read: true)
        feed.setSource { opens.next() == 1 ? first : second }
        let key = Key(), sent = Sent()
        feed.subscribe(ObjectIdentifier(key)) { sent.append($0) }
        feed.check()
        #expect(sent.events.isEmpty && first.isClosed)
        feed.check()
        #expect(opens.value == 2 && sent.events.map(\.epoch) == ["e2"])
        withExtendedLifetime(key) {}
    }
}
