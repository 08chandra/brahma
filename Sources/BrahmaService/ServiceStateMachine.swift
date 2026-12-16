import Foundation
import BrahmaEngineClient

/// The service's lifecycle (spec §6.4.5), with the moves it allows:
///
/// ```
/// starting ─► doctoring ─► recovering ─► running ─► stopping ─► stopped
///    │            │  └► waitingForLock ─┘    │ (suspended, draining: Task 16)
///    │            └► failed ─(recheck)─► doctoring
///    └► crashLoop ─(recheck)─► doctoring
/// ```
///
/// `failed` and `crashLoop` keep IPC up and run no engine; every state can go to `stopping`. A move the table does not
/// allow is a programming error: it is refused (the state stays) and reported to the caller, which logs it.
struct ServiceStateMachine: Sendable {
    private(set) var state: ServiceState = .starting

    enum Kind: Hashable, Sendable {
        case starting, doctoring, recovering, running, suspended, waitingForLock, draining, stopping, stopped, failed, crashLoop

        init(_ state: ServiceState) {
            switch state {
            case .starting: self = .starting
            case .doctoring: self = .doctoring
            case .recovering: self = .recovering
            case .running: self = .running
            case .suspended: self = .suspended
            case .waitingForLock: self = .waitingForLock
            case .draining: self = .draining
            case .stopping: self = .stopping
            case .stopped: self = .stopped
            case .failed: self = .failed
            case .crashLoop: self = .crashLoop
            }
        }
    }

    static let allowed: [Kind: Set<Kind>] = [
        .starting: [.doctoring, .failed, .crashLoop, .stopping],
        .doctoring: [.recovering, .waitingForLock, .failed, .stopping],
        .waitingForLock: [.waitingForLock, .recovering, .failed, .stopping],
        .recovering: [.running, .failed, .stopping],
        .running: [.stopping, .draining, .suspended, .failed],
        .suspended: [.recovering, .waitingForLock, .stopping],
        .draining: [.stopping],
        .failed: [.doctoring, .failed, .stopping],
        .crashLoop: [.doctoring, .stopping],
        .stopping: [.stopped],
        .stopped: [],
    ]

    /// Moves to `next`; false (and no move) when the table does not allow it.
    mutating func move(to next: ServiceState) -> Bool {
        guard Self.allowed[Kind(state), default: []].contains(Kind(next)) else { return false }
        state = next
        return true
    }
}
