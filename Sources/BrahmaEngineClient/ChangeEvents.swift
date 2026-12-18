import Foundation

extension EngineClient {
    /// The database's change counters as the service pushes them (Plan P Task 6, POL-2; the `changes` stream): the current
    /// counters first, then a `ChangedEvent` whenever a topic moved, at most one every `ChangeFeed.coalesce` (100 ms). Topic
    /// ids and counters only, never data; the reader reloads what depends on `ChangedEvent.moved(since:)`. Needs no owner
    /// proof. Kept across reconnects like every subscription (the service sends the counters again on each one, so nothing
    /// that moved meanwhile is missed); ends when the client is closed, or at once with a service that does not serve the
    /// stream (an older build: its Welcome does not list `WireCapability.changes`), while the client's other subscriptions
    /// go on without it (`events`). A reader keeps its own fallback poll and safety refresh for the times there is no stream. Nothing is
    /// pushed while the engine is suspended, stopped or failed (it has no store open): a connected, silent stream is not
    /// proof that nothing changed; the state stream says which state the engine is in.
    public func changes() -> AsyncStream<ChangedEvent> {
        let events = self.events([.changes])
        let (stream, continuation) = AsyncStream.makeStream(of: ChangedEvent.self, bufferingPolicy: .bufferingNewest(16))
        let relay = Task {
            for await event in events {
                if case .changed(let changed) = event { continuation.yield(changed) }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in relay.cancel() }
        return stream
    }
}
