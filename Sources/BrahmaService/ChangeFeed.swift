import Foundation
import BrahmaCore
import BrahmaEngineClient

/// What the change feed reads (Plan P Task 6, POL-2): `ChangeWatch`, the read-only connection of its own on the Store's file;
/// tests pass a fake.
package protocol ChangeSource: AnyObject, Sendable {
    /// `PRAGMA data_version` on this source's connection: equal from one call to the next exactly when nobody committed.
    func dataVersion() throws -> Int64
    /// The epoch and every topic's counter (`changeEpoch`, `changeTopic`).
    func read() throws -> ChangedEvent
    /// Releases the database file (a restore's openers check must find nothing open).
    func close() throws
}

extension ChangeWatch: ChangeSource {}

/// When the feed checks: on its own timer (awake time) while anyone subscribes, or only when a test calls `check()`.
package enum ChangeFeedTrigger: Sendable {
    case timer(Duration)
    case manual
}

/// The service's change feed (Plan P Task 6, POL-2; spec §5.5). While at least one connection subscribes to the `changes`
/// stream, it checks `PRAGMA data_version` every `checkInterval` of awake time (a check that finds it unmoved reads nothing),
/// reads the change counters when it moved, and sends each subscriber the counters (`ChangedEvent`: topic ids and counters,
/// never data) whenever they differ from what that subscriber was last sent. Per subscriber it sends at most one event per
/// `coalesce`: a change goes out at once, and the changes within the next `coalesce` go out together, as one event with the
/// final counters, at the first check after it. A new subscriber gets the current counters at the next check.
///
/// The source follows the service's Store (`setSource`): opened lazily on the first check that needs it, closed (and the
/// counters read in full again from the next one) whenever the Store is closed or replaced: a suspend, a restore's reopen, a
/// stop. While there is none (no engine Store), nothing is sent; clients keep their own safety refresh.
package final class ChangeFeed: @unchecked Sendable {
    /// Pinned numbers (plan P, Global Constraints).
    package static let checkInterval: Duration = .milliseconds(100)
    package static let coalesce: Duration = .milliseconds(100)

    private struct Subscriber {
        let send: @Sendable (ChangedEvent) -> Void
        var sent: ChangedEvent?
        var sentAt: Duration?
    }

    private let lock = NSLock()
    private let clock: any AwakeClock
    private let trigger: ChangeFeedTrigger
    private let coalesce: Duration
    private var opener: (@Sendable () throws -> any ChangeSource)?
    private var source: (any ChangeSource)?
    private var lastVersion: Int64?
    private var current: ChangedEvent?
    private var subscribers: [ObjectIdentifier: Subscriber] = [:]
    private var loop: Task<Void, Never>?
    private var stopped = false
    /// Closes that failed (a statement still alive); the connection then closes when its last reference goes.
    private var closeFailures = 0

    package init(clock: any AwakeClock, trigger: ChangeFeedTrigger = .timer(ChangeFeed.checkInterval),
                 coalesce: Duration = ChangeFeed.coalesce) {
        self.clock = clock
        self.trigger = trigger
        self.coalesce = coalesce
    }

    /// The source to read from now on (nil: none). The current one is closed at once; the next check opens the new one and
    /// reads it in full.
    package func setSource(_ open: (@Sendable () throws -> any ChangeSource)?) {
        lock.withLock {
            closeSourceLocked()
            lastVersion = nil
            opener = stopped ? nil : open
        }
    }

    /// Sends `send` the counters from the next check on (replacing an earlier subscription under the same `id`).
    package func subscribe(_ id: ObjectIdentifier, send: @escaping @Sendable (ChangedEvent) -> Void) {
        lock.withLock {
            guard !stopped else { return }
            subscribers[id] = Subscriber(send: send, sent: nil, sentAt: nil)
            startLoopLocked()
        }
    }

    package func unsubscribe(_ id: ObjectIdentifier) {
        lock.withLock { _ = subscribers.removeValue(forKey: id) }
    }

    package var subscriberCount: Int { lock.withLock { subscribers.count } }

    /// Whether the timer loop runs now (tests).
    package var isChecking: Bool { lock.withLock { loop != nil } }

    /// The end (the service stops): no more checks or sends, the source closed.
    package func stop() {
        lock.withLock {
            stopped = true
            loop?.cancel()
            loop = nil
            subscribers = [:]
            closeSourceLocked()
            opener = nil
        }
    }

    /// One check: with no subscriber, nothing (not even `data_version` is read). Otherwise the counters are read when
    /// `data_version` moved (or the source is new), and each subscriber whose last event differs from them, and whose last
    /// send is `coalesce` old, is sent them. Returns the counters when this check read new ones, else nil.
    @discardableResult
    package func check() -> ChangedEvent? {
        lock.withLock {
            guard !stopped, !subscribers.isEmpty else { return nil }
            var fresh: ChangedEvent?
            if source == nil, let opener {
                do { source = try opener() } catch { source = nil }
                lastVersion = nil
            }
            if let open = source {
                do {
                    let version = try open.dataVersion()
                    if version != lastVersion || current == nil {
                        let read = try open.read()
                        lastVersion = version
                        if read != current {
                            current = read
                            fresh = read
                        }
                    }
                } catch {
                    // A read that failed (the file went away, a busy recovery): reopened and read in full next time.
                    closeSourceLocked()
                    lastVersion = nil
                }
            }
            guard let current else { return fresh }
            let now = clock.now
            for (id, subscriber) in subscribers where subscriber.sent != current {
                if let at = subscriber.sentAt, now - at < coalesce { continue }
                subscribers[id]?.sent = current
                subscribers[id]?.sentAt = now
                subscriber.send(current)   // a connection's send only queues the write
            }
            return fresh
        }
    }

    private func closeSourceLocked() {
        guard let open = source else { return }
        source = nil
        do { try open.close() } catch { closeFailures += 1 }
    }

    /// The timer loop, while anyone subscribes (`.timer` only). Ends itself when the last subscriber goes, atomically with
    /// `subscribe`, which starts a new one.
    private func startLoopLocked() {
        guard case .timer(let interval) = trigger, loop == nil, !stopped else { return }
        let clock = self.clock
        loop = Task.detached { [weak self] in
            while !Task.isCancelled {
                guard let self, self.continueLoop() else { return }
                self.check()
                do { try await clock.sleep(until: clock.now + interval) } catch { return }
            }
        }
    }

    private func continueLoop() -> Bool {
        lock.withLock {
            guard !stopped, !subscribers.isEmpty else {
                loop = nil
                return false
            }
            return true
        }
    }
}

extension ChangeFeed {
    /// Reads `store`'s file from now on (its `ChangeWatch`), or nothing while there is no Store (the service's engine is
    /// closed: suspended, stopped, failed).
    package func follow(_ store: Store?) {
        guard let store else {
            setSource(nil)
            return
        }
        setSource { try store.openChangeWatch() }
    }

    /// `event` as the event envelope a subscriber is sent (nil if it cannot be encoded, which a `ChangedEvent` always can).
    package static func envelope(_ event: ChangedEvent) -> Envelope? {
        do {
            return Envelope(id: 0, kind: .event, type: ServiceEvent.type, body: try Envelope.bodyOf(ServiceEvent.changed(event)))
        } catch {
            return nil
        }
    }
}
