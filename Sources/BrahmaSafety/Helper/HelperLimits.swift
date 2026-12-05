import Foundation

/// The helper's pinned limits (Plan S Task S8, spec §6.4.3–§6.4.5): the wire caps, and per op the wall time on `AwakeTime`,
/// the CPU limit (the op's time plus 5 s) and the largest file it may write. `brahma-helper` sets its own rlimits from these
/// before it reads its request (`HelperServer.setLimits`), so no pre-exec hook is needed in `Spawn`.
public enum HelperLimits {
    /// The request on stdin (spec §6.4.3).
    public static let requestBytes = 65_536
    /// The response on stdout; one byte more and the helper is killed and the call fails.
    public static let responseBytes = 262_144
    /// Stderr kept for the engine's log (the rest is read and dropped).
    public static let stderrBytes = 16_384
    /// `RLIMIT_NOFILE`.
    public static let noFile = 256
    /// After SIGTERM at the wall time, how long before SIGKILL (spec §6.4.5 step 7).
    public static let killGrace: Duration = .seconds(1)
    /// How long the engine waits for a leader that would not die after SIGKILL before it gives up on it (never a success).
    public static let abandonAfter: Duration = .seconds(10)
    /// The longest path a request may carry, and the longest refusal detail.
    public static let pathBytes = 1024
    public static let detailBytes = 4096
    /// The most files one response may list.
    public static let maxFiles = 2000

    /// One op's limits.
    public struct Op: Sendable, Equatable {
        /// The wall time, on `AwakeTime`; past it SIGTERM, then SIGKILL `killGrace` later.
        public var wall: Duration
        /// `RLIMIT_CPU`: the op's time plus 5 s.
        public var cpuSeconds: Int
        /// `RLIMIT_FSIZE`: the largest file the op may write.
        public var fileSize: Int64

        public init(wall: Duration, fileSize: Int64) {
            self.wall = wall
            self.cpuSeconds = Int(wall.components.seconds) + 5
            self.fileSize = fileSize
        }
    }

    static let mebibyte: Int64 = 1 << 20

    /// The limits of `op` (spec §6.4.4's time column). S8 owns `selftest`'s; the rest are the spec's values, which the task
    /// implementing each op (S9–S12, S9b, S10b) re-pins with its caps.
    public static func forOp(_ op: HelperOp) -> Op {
        switch op {
        case .worktreeDiff, .worktreeStatus: return Op(wall: .seconds(10), fileSize: 64 * mebibyte)
        case .worktreeCommit: return Op(wall: .seconds(60), fileSize: 256 * mebibyte)
        case .loopbackHTTP, .httpsProbe: return Op(wall: .seconds(210), fileSize: 8 * mebibyte)
        case .stageCopy: return Op(wall: .seconds(60), fileSize: 200 * mebibyte)
        case .extractText: return Op(wall: .seconds(30), fileSize: 200 * mebibyte)
        case .selftest: return Op(wall: .seconds(5), fileSize: 1 * mebibyte)
        }
    }
}

/// The helper's performance budgets (spec §9.2), asserted by `HelperBenchTests` (`BRAHMA_BENCH=1`, release build).
public enum HelperBudgets {
    /// `selftest` round trip, p95: spawn under Seatbelt, request, response, sweep, cleanup.
    public static let selftest: Duration = .milliseconds(60)
    /// `selftest`'s peak resident size (spec §9.2: ≤ 64 MB), from the reap's `ru_maxrss` (S8 fix round 1, M2).
    public static let selftestPeakRSS = 64 << 20
}
