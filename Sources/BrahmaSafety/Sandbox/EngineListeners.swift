import Foundation

/// The loopback ports the engine itself listens on right now (Plan S Task S9 fix round 1, Ruling S9-R1): every egress proxy
/// (`EgressProxy`), the dev host (`DevHostServer`) and the model gateway (`GatewayServer`) register their port when they
/// start listening and drop it when they stop. A preview may never name one as its literal port, and no preview request is
/// ever sent to one, so an agent's readiness, demo or smoke request can never read the engine's own services.
/// Lock-protected; a port registered twice (two listeners in turn) stays until both dropped it.
public enum EngineListeners {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [UInt16: Int] = [:]

    public static func register(_ port: UInt16) { lock.withLock { counts[port, default: 0] += 1 } }

    public static func unregister(_ port: UInt16) {
        lock.withLock {
            guard let n = counts[port] else { return }
            if n <= 1 { counts.removeValue(forKey: port) } else { counts[port] = n - 1 }
        }
    }

    /// Whether the engine listens on `port` now.
    public static func holds(_ port: Int) -> Bool {
        guard let p = UInt16(exactly: port) else { return false }
        return lock.withLock { counts[p] != nil }
    }
}
