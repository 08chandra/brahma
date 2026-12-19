import Foundation

/// Ruling 12: what each request needs and when it is served, one row per request (and per stream for `Subscribe`). The
/// service enforces it (Task 15); `WireTests.everyRequestHasPolicyRow` pins that every request type has its rows and
/// every row exactly once.
public enum RequestPolicy {
    public enum Key: String, CaseIterable, Sendable {
        case hello, status, subscribeState, subscribeLog, subscribeChanges, nudge, recheck, loadSecrets, suspend, resume,
             shutdown, restartForUpgrade, holdForUpgrade, releaseHold
    }

    public enum Proof: Equatable, Sendable {
        case none
        /// No proof; at most one pending tick, at most `nudgesPerSecond` per connection, the rest dropped.
        case noneRateLimited
        case required
    }

    /// Served or not, by circumstance. `notCompared`: the request is never refused for a build mismatch (`.suspender`
    /// sends no stamp). `ignored`: dropped without an answer. `acknowledgedAtOnce`: answered at once, as no engine runs.
    /// `stacks`, `sameHolderOnly`, `deferredUntilResume`, `renewalOnly`: the suspend rules (ruling 13, R-R2).
    public enum Allowance: Equatable, Sendable {
        case served, refused, notCompared, ignored, acknowledgedAtOnce, stacks, sameHolderOnly, deferredUntilResume, renewalOnly
    }

    public struct Row: Equatable, Sendable {
        public let key: Key
        public let proof: Proof
        public let underBuildMismatch: Allowance
        /// In `crashLoop`, `failed` or `waitingForLock` (`ServiceState.isUnhealthy`).
        public let whenUnhealthy: Allowance
        public let whileSuspended: Allowance
        public let roles: Set<ClientRole>
    }

    public static let nudgesPerSecond = 4

    private static let all = Set(ClientRole.allCases)
    private static let owner: Set<ClientRole> = [.app, .cli]

    public static let table: [Row] = [
        Row(key: .hello, proof: .none, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served, roles: all),
        Row(key: .status, proof: .none, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served, roles: all),
        Row(key: .subscribeState, proof: .none, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served,
            roles: all),
        Row(key: .subscribeLog, proof: .required, underBuildMismatch: .refused, whenUnhealthy: .served, whileSuspended: .served,
            roles: owner),
        // Plan P Task 6 (POL-2): topic ids and counters only (no data), so no proof; served like the state stream, since a
        // `[.state, .changes]` subscription falls under this row and must not lose the state stream to a build mismatch.
        Row(key: .subscribeChanges, proof: .none, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served,
            roles: owner),
        Row(key: .nudge, proof: .noneRateLimited, underBuildMismatch: .refused, whenUnhealthy: .ignored, whileSuspended: .ignored,
            roles: owner),
        Row(key: .recheck, proof: .required, underBuildMismatch: .refused, whenUnhealthy: .served, whileSuspended: .refused,
            roles: owner),
        Row(key: .loadSecrets, proof: .required, underBuildMismatch: .refused, whenUnhealthy: .refused, whileSuspended: .refused,
            roles: [.app]),
        Row(key: .suspend, proof: .required, underBuildMismatch: .notCompared, whenUnhealthy: .acknowledgedAtOnce,
            whileSuspended: .stacks, roles: [.suspender]),
        Row(key: .resume, proof: .required, underBuildMismatch: .notCompared, whenUnhealthy: .acknowledgedAtOnce,
            whileSuspended: .sameHolderOnly, roles: [.suspender]),
        Row(key: .shutdown, proof: .required, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served,
            roles: owner),
        Row(key: .restartForUpgrade, proof: .required, underBuildMismatch: .served, whenUnhealthy: .served,
            whileSuspended: .deferredUntilResume, roles: owner),
        // The CLI too (fix-check after the SVC-9 review): `brahma engine install` waits for running turns under the hold. It
        // needs the same owner proof as `shutdown`, which the CLI already has.
        Row(key: .holdForUpgrade, proof: .required, underBuildMismatch: .served, whenUnhealthy: .served,
            whileSuspended: .renewalOnly, roles: owner),
        Row(key: .releaseHold, proof: .required, underBuildMismatch: .served, whenUnhealthy: .served, whileSuspended: .served,
            roles: owner),
    ]

    /// The rows a request type can fall under (three for `Subscribe`: by stream).
    public static func keys(forType type: String) -> [Key] {
        switch type {
        case Hello.type: [.hello]
        case StatusRequest.type: [.status]
        case Subscribe.type: [.subscribeState, .subscribeLog, .subscribeChanges]
        case Nudge.type: [.nudge]
        case Recheck.type: [.recheck]
        case LoadSecrets.type: [.loadSecrets]
        case Suspend.type: [.suspend]
        case Resume.type: [.resume]
        case Shutdown.type: [.shutdown]
        case RestartForUpgrade.type: [.restartForUpgrade]
        case HoldForUpgrade.type: [.holdForUpgrade]
        case ReleaseHold.type: [.releaseHold]
        default: []
        }
    }

    /// The row a request falls under: a `Subscribe` that asks for the log is the log row, else one that asks for the changes
    /// is the changes row. Nil for an unknown type or a body that does not read.
    public static func row(for envelope: Envelope) -> Row? {
        let key: Key?
        if envelope.type == Subscribe.type {
            let request: Subscribe
            do { request = try envelope.decodeStrict(Subscribe.self) } catch { return nil }
            key = request.streams.contains(.log) ? .subscribeLog
                : request.streams.contains(.changes) ? .subscribeChanges : .subscribeState
        } else {
            key = keys(forType: envelope.type).first
        }
        return key.flatMap { k in table.first { $0.key == k } }
    }
}
