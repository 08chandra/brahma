import Foundation
import BrahmaCore

/// The crash-loop guard (spec §6.4.8, Plan R Task 15): `<home>/run/service-starts` keeps the service's last starts, each
/// unclean until the process that recorded it exits in order.
///
/// - `record` appends an unclean entry for this process when `run()` reaches the engine (pre-run refusals are never
///   recorded, ruling 7), keeping the newest `keep`.
/// - `markClean` marks this process's entries clean, on every orderly exit (0, and 75 for an upgrade) and when the service
///   settles into a state that is not a crash (`failed`, `waitingForLock`).
/// - `isLooping` is true when at least `threshold` unclean starts younger than `window` (by the injected clock) came before
///   this one: five crashes in ten minutes, and the sixth start stays in `crashLoop`; and when the file cannot be read.
/// - `reset` forgets every start: only an owner-proved `Recheck` does it.
///
/// The file is read and written relative to its directory opened once without following a link (`EngineFiles`), and
/// replaced whole (a fresh name, then a rename over it).
public struct CrashLoopGuard {
    public static let threshold = 5
    public static let window: TimeInterval = 600
    public static let keep = 10

    struct Entry: Codable, Equatable {
        var pid: Int32
        var start: Date
        var clean: Bool
    }

    public static func record(start: Date, at url: URL) throws {
        var entries = try read(url)
        entries.append(Entry(pid: getpid(), start: start, clean: false))
        try write(Array(entries.suffix(keep)), to: url)
    }

    public static func markClean(at url: URL) throws {
        let me = getpid()
        let entries = try read(url)
        guard entries.contains(where: { $0.pid == me && !$0.clean }) else { return }
        try write(entries.map { $0.pid == me ? Entry(pid: $0.pid, start: $0.start, clean: true) : $0 }, to: url)
    }

    /// What the starts file says about this start (SVC-5 review fix 7).
    enum LoopCheck {
        case notLooping, looping
        /// The file is there and cannot be read: the caller fails closed (`crashLoop`, which a `Recheck` resets).
        case unreadable(any Error)
    }

    static func loopCheck(at url: URL, now: Date) -> LoopCheck {
        let entries: [Entry]
        do { entries = try read(url) } catch { return .unreadable(error) }
        var earlier = entries
        if let last = earlier.last, last.pid == getpid() { earlier.removeLast() }
        let recent = earlier.filter { !$0.clean && now.timeIntervalSince($0.start) < window && now.timeIntervalSince($0.start) >= -window }
        return recent.count >= threshold ? .looping : .notLooping
    }

    /// Unclean starts younger than `window` at `now`, this process's own newest entry left out. A file that cannot be read
    /// counts as looping (fail closed, SVC-5 review fix 7): the service logs it and stays in `crashLoop` until a `Recheck`.
    static func isLooping(at url: URL, now: Date) -> Bool {
        switch loopCheck(at: url, now: now) {
        case .notLooping: false
        case .looping, .unreadable: true
        }
    }

    public static func reset(at url: URL) throws {
        try write([], to: url)
    }

    // MARK: File

    static func read(_ url: URL) throws -> [Entry] {
        let top = try EngineFiles.openAnchored(url.deletingLastPathComponent())
        let name = url.lastPathComponent
        guard let data = try EngineFiles.readStaged(in: top, relative: [Array(name.utf8)], limit: 64 * 1024, shown: url.path) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode([Entry].self, from: data)
    }

    static func write(_ entries: [Entry], to url: URL) throws {
        let top = try EngineFiles.openAnchored(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try EngineFiles.replaceFile(in: top, relative: url.lastPathComponent, data: try encoder.encode(entries), mode: 0o600)
    }
}

/// "request refused" log lines (SVC-5 review fix 4): at most `perWindow` in each `window` of awake time; the rest are counted,
/// and the count is written with the first line of a later window, so a flood of refused requests cannot fill the log.
struct RefusalLogLimiter: Sendable {
    static let perWindow = 10
    static let window: Duration = .seconds(60)

    enum Decision: Equatable { case write(suppressedBefore: Int), suppress }

    private var windowStart: Duration?
    private var written = 0
    private var suppressed = 0

    mutating func admit(now: Duration) -> Decision {
        if let start = windowStart, now - start < Self.window {
            guard written < Self.perWindow else {
                suppressed += 1
                return .suppress
            }
            written += 1
            return .write(suppressedBefore: 0)
        }
        windowStart = now
        written = 1
        defer { suppressed = 0 }
        return .write(suppressedBefore: suppressed)
    }
}
