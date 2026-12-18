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

    /// Guards the state below; never held across database I/O or a send (`check` snapshots under it, reads without it, then
    /// applies what it read under it again), so `setSource`, `subscribe` and `unsubscribe` (from the service's actor) never
    /// wait on a read's busy timeout.
    private let lock = NSLock()
    private let clock: any AwakeClock
    private let trigger: ChangeFeedTrigger
    private let coalesce: Duration
    private var opener: (@Sendable () throws -> any ChangeSource)?
    private var source: (any ChangeSource)?
    /// Moves on every `setSource` and on `stop`: a check that began before discards what it read (and closes what it opened).
    private var generation = 0
    /// One check at a time does I/O (a second one, overlapping, returns at once).
    private var checking = false
    private var lastVersion: Int64?
    private var current: ChangedEvent?
    private var subscribers: [ObjectIdentifier: Subscriber] = [:]
    private var loop: Task<Void, Never>?
    private var stopped = false
    /// Closes that failed (a statement still alive); the connection then closes when its last reference goes.
    private var closeFailures = 0
    /// Opens in progress (a check inside its opener, before what it opened is stored or closed). `setSource(nil)` and `stop`
    /// wait for them, so the file is closed when they return (a restore's openers check runs right after a suspend).
    private let opening = DispatchGroup()
    /// The longest `setSource(nil)` and `stop` wait for an open in progress: past `ChangeWatch`'s 1 s busy timeout.
    package static let openWait: DispatchTimeInterval = .seconds(2)

    /// The generation now (tests).
    package var currentGeneration: Int { lock.withLock { generation } }

    package init(clock: any AwakeClock, trigger: ChangeFeedTrigger = .timer(ChangeFeed.checkInterval),
                 coalesce: Duration = ChangeFeed.coalesce) {
        self.clock = clock
        self.trigger = trigger
        self.coalesce = coalesce
    }

    /// The source to read from now on (nil: none). The current one is closed at once (after a read in progress on it
    /// ends); the next check opens the new one and reads it in full. With nil, it returns once nothing of the old Store's is
    /// open: an open in progress (bounded by `openWait`) ends first, and the check that made it closes what it opened.
    package func setSource(_ open: (@Sendable () throws -> any ChangeSource)?) {
        let old = lock.withLock { () -> (any ChangeSource)? in
            generation += 1
            lastVersion = nil
            opener = stopped ? nil : open
            return takeSourceLocked()
        }
        close(old)
        if open == nil { _ = opening.wait(timeout: .now() + Self.openWait) }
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
        let old = lock.withLock { () -> (any ChangeSource)? in
            stopped = true
            generation += 1
            loop?.cancel()
            loop = nil
            subscribers = [:]
            opener = nil
            return takeSourceLocked()
        }
        close(old)
        _ = opening.wait(timeout: .now() + Self.openWait)
    }

    /// What a check read, outside the lock.
    private enum Reading {
        case unmoved
        case read(version: Int64, event: ChangedEvent)
        case failed
        case noSource
    }

    /// One check: with no subscriber, nothing (not even `data_version` is read). Otherwise the counters are read when
    /// `data_version` moved (or the source is new), and each subscriber whose last event differs from them, and whose last
    /// send is `coalesce` old, is sent them. Returns the counters when this check read new ones, else nil.
    @discardableResult
    package func check() -> ChangedEvent? {
        // 1. Under the lock: what to read from, and how much.
        let begun = lock.withLock { () -> (generation: Int, source: (any ChangeSource)?, opener: (@Sendable () throws -> any ChangeSource)?,
                                          lastVersion: Int64?, full: Bool)? in
            guard !stopped, !subscribers.isEmpty, !checking else { return nil }
            checking = true
            let opener = source == nil ? self.opener : nil
            if opener != nil { opening.enter() }
            return (generation, source, opener, lastVersion, current == nil)
        }
        guard let begun else { return nil }

        // 2. Without it: open (what was opened is stored at once, or closed at once if the source was replaced meanwhile),
        // `data_version`, and the counters when it moved.
        var src = begun.source
        var fresh = false
        if let opener = begun.opener {
            var opened: (any ChangeSource)?
            do { opened = try opener() } catch { opened = nil }
            if let new = opened {
                let stored = lock.withLock { () -> Bool in
                    guard begun.generation == generation, !stopped else { return false }
                    source = new
                    lastVersion = nil
                    return true
                }
                if stored {
                    src = new
                    fresh = true
                } else {
                    close(new)
                }
            }
            opening.leave()
        }
        let reading: Reading
        if let src {
            do {
                let version = try src.dataVersion()
                // A newly opened source has no last version: it is read in full.
                let last = fresh ? nil : begun.lastVersion
                reading = version != last || begun.full ? .read(version: version, event: try src.read()) : .unmoved
            } catch {
                reading = .failed
            }
        } else {
            reading = .noSource
        }

        // 3. Under the lock again: what was read applies only if the source is still the one read from.
        var toClose: [any ChangeSource] = []
        var toSend: [(@Sendable (ChangedEvent) -> Void, ChangedEvent)] = []
        let changed = lock.withLock { () -> ChangedEvent? in
            checking = false
            // Replaced meanwhile: `setSource` took (and closed) what was stored; the reading is of a source gone.
            guard begun.generation == generation, !stopped else { return nil }
            var changed: ChangedEvent?
            switch reading {
            case .read(let version, let event):
                lastVersion = version
                if event != current {
                    current = event
                    changed = event
                }
            case .failed:
                // A read that failed (the file went away, a busy recovery): reopened and read in full next time.
                if let old = takeSourceLocked() { toClose.append(old) }
                lastVersion = nil
            case .unmoved, .noSource:
                break
            }
            guard let current else { return changed }
            let now = clock.now
            for (id, subscriber) in subscribers where subscriber.sent != current {
                if let at = subscriber.sentAt, now - at < coalesce { continue }
                subscribers[id]?.sent = current
                subscribers[id]?.sentAt = now
                toSend.append((subscriber.send, current))
            }
            return changed
        }
        for old in toClose { close(old) }
        // Sent by the one check in progress, so in order per subscriber; a connection's send only queues the write.
        for (send, event) in toSend { send(event) }
        return changed
    }

    private func takeSourceLocked() -> (any ChangeSource)? {
        defer { source = nil }
        return source
    }

    private func close(_ old: (any ChangeSource)?) {
        guard let old else { return }
        do { try old.close() } catch { lock.withLock { closeFailures += 1 } }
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
