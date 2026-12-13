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

    /// `loopbackHTTP` (Plan S Task S9, spec §6.4.4): at most 20 requests per call, 10 s each, the call at most 210 s (its
    /// wall, `forOp`); a request body at most 64 KiB; response headers at most 16 KiB; at most `bodyKept` UTF-8 bytes of a
    /// body kept (S9-R2; `SmokeRequest.bodyKept`, characters, pinned equal by a test) and at most 4 × that many bytes read.
    public enum LoopbackHTTP {
        public static let maxRequests = 20
        public static let requestTimeout: Duration = .seconds(10)
        public static let requestBodyBytes = 65_536
        public static let headerBytes = 16_384
        public static let bodyKept = 4096
        public static let bodyRead = 4 * bodyKept
        /// The longest request target.
        public static let pathBytes = 2048
        /// The longest `Content-Type` kept (bytes).
        public static let headerValueBytes = 1024
    }

    /// `worktreeDiff` (Plan S Task S10, spec §6.4.4): at most 2000 changed paths (C1a's `maxDiffFiles`), 100 000 untracked
    /// entries considered, a patch of 5000 lines, 8 MiB of any git output, an index of 64 MiB, 200 MiB of changed files'
    /// bytes (C1a's `maxDiffBytes`); FSIZE 64 MiB (`forOp`). A changed path is at most 4096 bytes; the literal pathspecs of a
    /// patch that leaves files out (C5b) at most 200 000 bytes (else the whole patch is taken).
    public enum WorktreeDiff {
        public static let maxFiles = 2000
        public static let maxUntracked = 100_000
        public static let maxPatchLines = 5000
        public static let maxOutputBytes = 8 << 20
        public static let maxIndexBytes = 64 << 20
        public static let maxChangedBytes = 200 << 20
        public static let pathBytes = 4096
        public static let maxPathspecBytes = 200_000
    }

    /// `worktreeStatus` (Plan S Task S10, spec §6.4.4): each git output at most 1 MiB (past it: dirty).
    public enum WorktreeStatus {
        public static let maxOutputBytes = 1 << 20
    }

    /// `worktreeCommit` (Plan S Task S10b, spec §6.4.4): ≤ 2000 changed paths, ≤ 200 MiB of changed bytes, 3a's 1000 paths
    /// left out (`maxUnsafeAdds`), a pack ≤ 256 MiB, 8 MiB of any listing.
    public enum WorktreeCommit {
        public static let maxPaths = 2000
        public static let maxChangedBytes = 200 << 20
        public static let maxRefusals = 1000
        public static let maxPackBytes = 256 << 20
        public static let maxListingBytes = 8 << 20
    }

    /// `stageCopy` (Plan S Task S11, spec §6.4.4): a folder walk visits at most 2000 entries, 32 levels deep; an OpenAPI file
    /// is at most 2 MiB (`BackendAdapter.openapiMaxBytes`, pinned equal by a test). 4a's `ArtifactPolicy` caps the rest.
    public enum StageCopy {
        public static let maxEntries = 2000
        public static let maxDepth = 32
        public static let openapiBytes = 2_097_152
    }

    /// The limits of `op` (spec §6.4.4's time column). S8 owns `selftest`'s; the rest are the spec's values, which the task
    /// implementing each op (S9–S12, S9b, S10b) re-pins with its caps.
    public static func forOp(_ op: HelperOp) -> Op {
        switch op {
        case .worktreeDiff, .worktreeStatus: return Op(wall: .seconds(10), fileSize: 64 * mebibyte)
        case .worktreeCommit: return Op(wall: .seconds(60), fileSize: 256 * mebibyte)
        case .loopbackHTTP: return Op(wall: .seconds(210), fileSize: 8 * mebibyte)
        // S9b fix round 1: every request of a full round at its curl's longest run (`HTTPSProbeOp.requestWorstCase`), with
        // 30 s to spare (310 s), so the wall never ends a round that is within its own bounds.
        case .httpsProbe:
            return Op(wall: HTTPSProbeOp.requestWorstCase * LoopbackHTTP.maxRequests + .seconds(30), fileSize: 8 * mebibyte)
        // S11: FSIZE is the largest per-kind artifact cap (a video's, `ArtifactPolicy.maxVideoBytes`).
        case .stageCopy: return Op(wall: .seconds(60), fileSize: Int64(ArtifactPolicy.maxVideoBytes))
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
    /// `loopbackHTTP`'s overhead beyond the server's own time, per call, p95 (Plan S Task S9; spec §9.2: ≤ 60 ms).
    public static let loopbackHTTPOverhead: Duration = .milliseconds(60)
    /// `worktreeDiff` of a 10 000-file worktree with a few changes, and of a 1 000-file one; `worktreeStatus` of 10 000 files
    /// (Plan S Task S10; spec §9.2: ≤ 400 ms, ≤ 120 ms, ≤ 150 ms p95).
    public static let worktreeDiff10k: Duration = .milliseconds(400)
    public static let worktreeDiff1k: Duration = .milliseconds(120)
    public static let worktreeStatus10k: Duration = .milliseconds(150)
    /// `worktreeCommit` of a 10 000-file worktree with a few changes, p95 (Plan S Task S10b; spec §9.2: ≤ 600 ms).
    public static let worktreeCommit10k: Duration = .milliseconds(600)
    /// `stageCopy` of a 20 MB file, copied, hashed and handed back, p95 (Plan S Task S11; spec §9.2: ≤ 400 ms).
    public static let stageCopy20MB: Duration = .milliseconds(400)
}
