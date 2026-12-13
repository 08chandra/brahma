import Foundation

/// Plan X6a Task 4: the engine-detected revert. Item L is reverted by a later landed item M when the stable patch-id of
/// `git diff <merged> <base>` of L (L's change undone) equals that of `git diff <base> <merged>` of M (M's change), and M
/// landed within `RevertDetector.window` of L. Partial reverts are found only through `revertOf` links.
public struct LandedRange: Equatable, Sendable {
    public var itemId: String
    public var key: String
    /// The commit the item's change starts from: the batch's base for its first request, else the previous candidate.
    public var base: String
    /// The candidate commit that carries the item (what `main` held after it).
    public var merged: String
    public var landedAt: Date

    public init(itemId: String, key: String, base: String, merged: String, landedAt: Date) {
        self.itemId = itemId; self.key = key; self.base = base; self.merged = merged; self.landedAt = landedAt
    }
}

/// Where patch-ids come from: the company's repository (`GitWorkspace`), or values in a test.
protocol PatchIdSource: Sendable {
    /// The stable patch-id of `git diff <from> <to>`, nil for an empty diff, each git call given at most `timeout` seconds.
    /// Throws `RevertScanStop` at a bound.
    func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String?
}

/// A bound the scan stopped at (the basis names it).
struct RevertScanStop: Error, Equatable {
    var bound: String
}

public struct RevertDetector: Sendable {
    public struct Limits: Equatable, Sendable {
        /// Landed items scanned per run at most.
        public var maxItems: Int
        /// Each git call at most this long (seconds).
        public var gitTimeout: TimeInterval
        /// Each git call's output at most this many bytes (git is killed past it).
        public var maxOutput: Int
        /// The whole scan at most this long (seconds), whatever the number of calls (fix round 1, should-fix 5).
        public var totalTime: TimeInterval

        public init(maxItems: Int = 2000, gitTimeout: TimeInterval = 10, maxOutput: Int = 8 << 20, totalTime: TimeInterval = 60) {
            self.maxItems = maxItems; self.gitTimeout = gitTimeout; self.maxOutput = maxOutput; self.totalTime = totalTime
        }
    }

    /// `10`, `0.5`: seconds as the basis states them.
    static func seconds(_ t: TimeInterval) -> String { String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), t) }

    /// The revert lookback: 14 days after landing.
    public static let window: TimeInterval = 14 * 86_400
    public static let limits = Limits()

    let source: any PatchIdSource
    let limits: Limits

    public init(git: GitWorkspace, limits: Limits = RevertDetector.limits) {
        self.init(source: git, limits: limits)
    }

    init(source: any PatchIdSource, limits: Limits = RevertDetector.limits) {
        self.source = source; self.limits = limits
    }

    /// The exact-inverse pairs among `landed` (any order), each reverted item once, with the bound the scan stopped at (nil
    /// when it covered everything). Patch-ids are computed once per run and cached for the run only.
    public func inversePairs(_ landed: [LandedRange]) throws -> (pairs: [(reverted: String, by: String)], stoppedAt: String?) {
        let ordered = landed.sorted { ($0.landedAt, $0.key) < ($1.landedAt, $1.key) }
        var scanned = ordered
        var stoppedAt: String?
        if ordered.count > limits.maxItems {
            scanned = Array(ordered.suffix(limits.maxItems))
            stoppedAt = "\(limits.maxItems) landed items"
        }
        var forward: [String: String?] = [:], inverse: [String: String?] = [:]
        let budget = RevertScanStop(bound: "the scan's \(Self.seconds(limits.totalTime)) s budget")
        // Awake time (`AwakeTime`): a Mac asleep mid-scan never spends the budget.
        let deadline = AwakeTime.uptime() + limits.totalTime
        /// One call, given the per-call time or what is left of the scan's budget, whichever is less.
        func patchId(_ from: String, _ to: String) throws -> String? {
            let left = deadline - AwakeTime.uptime()
            guard left > 0 else { throw budget }
            do {
                return try source.patchId(from: from, to: to, limits: limits, timeout: min(limits.gitTimeout, left))
            } catch let stop as RevertScanStop where left < limits.gitTimeout && stop.bound.hasPrefix("a git call over") {
                throw budget
            }
        }
        do {
            for range in scanned {
                forward[range.itemId] = try patchId(range.base, range.merged)
                inverse[range.itemId] = try patchId(range.merged, range.base)
            }
        } catch let stop as RevertScanStop {
            stoppedAt = stop.bound
            scanned = scanned.filter { forward[$0.itemId] != nil && inverse[$0.itemId] != nil }
        }
        let ids = Self.pair(scanned, forward: forward.compactMapValues { $0 }, inverse: inverse.compactMapValues { $0 })
        return (ids, stoppedAt)
    }

    /// Pure pairing: L is reverted by the first later M (landed after L, within `window` of L) whose forward patch-id equals
    /// L's inverse patch-id. An item is never its own revert; an empty diff (no patch-id) pairs with nothing.
    static func pair(_ ranges: [LandedRange], forward: [String: String], inverse: [String: String])
        -> [(reverted: String, by: String)] {
        let ordered = ranges.sorted { ($0.landedAt, $0.key) < ($1.landedAt, $1.key) }
        var pairs: [(reverted: String, by: String)] = []
        var used: Set<String> = []
        for (i, l) in ordered.enumerated() {
            guard let undo = inverse[l.itemId] else { continue }
            for m in ordered[(i + 1)...] where m.itemId != l.itemId && !used.contains(m.itemId) {
                guard m.landedAt.timeIntervalSince(l.landedAt) <= window else { break }
                if forward[m.itemId] == undo {
                    pairs.append((l.itemId, m.itemId))
                    used.insert(m.itemId)
                    break
                }
            }
        }
        return pairs
    }
}

extension GitWorkspace: PatchIdSource {
    /// `git diff --no-renames <from> <to> | git patch-id --stable` through the workspace's hardened `GitCommand`, each call
    /// bounded at the source (`runBounded`: git is killed past `limits.maxOutput` bytes or `timeout` seconds). An output or a
    /// call past its bound stops the scan.
    func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? {
        try Self.validRef(from); try Self.validRef(to)
        let slow = RevertScanStop(bound: "a git call over \(RevertDetector.seconds(timeout)) s")
        let started = AwakeTime.uptime()
        let args = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index", "--binary", from, to]
        let diff = try main.runBounded(args, maxOutput: limits.maxOutput, timeout: timeout)
        if diff.timedOut { throw slow }
        if diff.cut {
            let size = limits.maxOutput >= 1 << 20 ? "\(limits.maxOutput >> 20) MiB" : "\(limits.maxOutput) bytes"
            throw RevertScanStop(bound: "a diff over \(size)")
        }
        guard diff.status == 0 else {
            throw GitError.failed(command: args.joined(separator: " "), status: diff.status, stderr: String(diff.stderr.prefix(2000)))
        }
        guard !diff.stdout.isEmpty else { return nil }
        let left = timeout - (AwakeTime.uptime() - started)
        guard left > 0 else { throw slow }
        let id = try main.runBounded(["patch-id", "--stable"], maxOutput: 4096, timeout: left, stdin: diff.stdout)
        if id.timedOut { throw slow }
        guard id.status == 0, !id.cut else {
            throw GitError.failed(command: "patch-id --stable", status: id.status, stderr: String(id.stderr.prefix(2000)))
        }
        return id.text.split(separator: " ").first.map(String.init)
    }
}

/// X6a final review should-fix 4: patch-ids by commit pair, kept in memory for the process, so the MEASURE panel's reloads
/// (and a second `measure` in one process) run git only for landings they have not seen. A full commit id names its content,
/// so the patch-id of `git diff <from> <to>` never changes: only full ids (40 or 64 hex) are cached, results only (a stop or a
/// git error is never cached, so a bound or a refusal is met again). At `capacity` entries the cache starts over.
final class PatchIdCache: @unchecked Sendable {
    /// The process's cache, used by `Measure.report`.
    static let shared = PatchIdCache()

    let capacity: Int
    private let lock = NSLock()
    private var ids: [String: String?] = [:]

    init(capacity: Int = 50_000) { self.capacity = capacity }

    var count: Int { lock.withLock { ids.count } }

    static func key(from: String, to: String) -> String? {
        func full(_ s: String) -> Bool { (s.count == 40 || s.count == 64) && s.allSatisfy { $0.isHexDigit && !$0.isUppercase } }
        return full(from) && full(to) ? "\(from)>\(to)" : nil
    }

    /// The cached patch-id (itself nil for an empty diff), or nil when not cached.
    func lookup(_ key: String) -> String?? { lock.withLock { ids[key] } }

    func insert(_ key: String, _ id: String?) {
        lock.withLock {
            if ids.count >= capacity { ids.removeAll(keepingCapacity: true) }
            ids[key] = .some(id)
        }
    }
}

/// A `PatchIdSource` that asks `source` once per full commit pair (`PatchIdCache`).
struct CachedPatchIdSource: PatchIdSource {
    let source: any PatchIdSource
    let cache: PatchIdCache

    func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? {
        guard let key = PatchIdCache.key(from: from, to: to) else {
            return try source.patchId(from: from, to: to, limits: limits, timeout: timeout)
        }
        if let hit = cache.lookup(key) { return hit }
        let id = try source.patchId(from: from, to: to, limits: limits, timeout: timeout)
        cache.insert(key, id)
        return id
    }
}
