import Foundation

/// The engine service's state, as `Welcome`, `EngineStatusReport` and the state stream carry it (Plan R Task 14).
public enum ServiceState: Codable, Equatable, Sendable {
    case starting
    case doctoring
    case recovering
    case running
    case suspended(reason: String)
    /// Another process holds the engine lock (ruling 13); the service retries on an awake-time backoff (1 s doubling to
    /// 30 s). Not an unclean start, and never leads to `crashLoop`.
    case waitingForLock(pid: Int32?)
    case draining
    case stopping
    case stopped
    case failed(String)
    case crashLoop

    /// One line for the owner. The reason and failure texts come from the service and are shown through the app's and the
    /// CLI's gated display paths, like any text read off the socket.
    public var summary: String {
        switch self {
        case .starting: "starting"
        case .doctoring: "checking the setup"
        case .recovering: "recovering"
        case .running: "running"
        case .suspended(let reason): "suspended (\(reason))"
        case .waitingForLock(let pid): pid.map { "waiting for engine lock (pid \($0))" } ?? "waiting for engine lock"
        case .draining: "draining"
        case .stopping: "stopping"
        case .stopped: "stopped"
        case .failed(let why): "failed: \(why)"
        case .crashLoop: "stopped after repeated crashes"
        }
    }

    /// The states in which no engine runs and requests that need one are not served (`RequestPolicy.unhealthy`).
    public var isUnhealthy: Bool {
        switch self {
        case .crashLoop, .failed, .waitingForLock: true
        case .starting, .doctoring, .recovering, .running, .suspended, .draining, .stopping, .stopped: false
        }
    }
}
