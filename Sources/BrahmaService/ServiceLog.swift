import Foundation
import BrahmaCore
import BrahmaEngineClient

/// One value of a service log line. What the log may hold (coordinator ruling, SVC-5): engine-written text and log ids
/// only, never a name, title, message or ask body, path under a workspace, or anything derived from agent output or outside
/// content, so a deleted company leaves nothing readable behind and no stored secret can land there.
///
/// - `id`: a UUID (every company, agent and item id is one); anything else is written as `[not an id]`.
/// - `int`, `flag`, `errno`: numbers.
/// - `state`: the state's case name only, never the text a `failed` or `suspended` carries.
/// - `error`: the error's type name, and a database error's SQLite code (`ErrorText.code`), never its description.
/// - `request`: a request's policy key.
/// - `role`: a client's role (engine-defined names).
public enum LogField: Sendable {
    case id(String)
    case int(Int64)
    case flag(Bool)
    case errno(Int32)
    case state(ServiceState)
    case error(any Error)
    /// A request's policy key (engine-defined names).
    case request(RequestPolicy.Key)
    case role(ClientRole)
    /// A cause in the engine's own fixed words (a literal: never text built at run time).
    case cause(StaticString)

    /// The value as written, and whether it is free text (an id): free text is written only through the secret gate.
    var rendered: (text: String, free: Bool) {
        switch self {
        case .id(let value): UUID(uuidString: value) == nil ? ("[not an id]", false) : (value.lowercased(), true)
        case .int(let n): (String(n), false)
        case .flag(let b): (b ? "true" : "false", false)
        case .errno(let code): (String(code), false)
        case .state(let state): (Self.caseName(state), false)
        case .request(let key): (key.rawValue, false)
        case .role(let role): (role.rawValue, false)
        case .cause(let word): (word.description, false)
        case .error(let error): (String(describing: type(of: error)) + (ErrorText.code(error).map { " (\($0))" } ?? ""), false)
        }
    }

    static func caseName(_ state: ServiceState) -> String {
        switch state {
        case .starting: "starting"
        case .doctoring: "doctoring"
        case .recovering: "recovering"
        case .running: "running"
        case .suspended: "suspended"
        case .waitingForLock: "waitingForLock"
        case .draining: "draining"
        case .stopping: "stopping"
        case .stopped: "stopped"
        case .failed: "failed"
        case .crashLoop: "crashLoop"
        }
    }
}

/// The service's log, `<home>/logs/engine.log` (0600 in the 0700 `logs` directory; Global Constraints): rotated when the
/// service starts and it is over `rotateBytes` (`engine.log.1` … `.keep`), the oldest removed through `BoundedRemoval`, and
/// never more than `capBytes` on disk in all (past it a run writes one cap line and drops the rest).
///
/// A line is a fixed event (a `StaticString`: written by the engine, by construction) and typed fields (`LogField`). The
/// whole line goes through the secret gate (`gate`: the open Store's `redactedForDisplay`); while there is no gate (no Store
/// open) or the gate cannot run (the secrets are not loaded), the line's free text (its ids) is withheld: fail closed.
public final class ServiceLog: @unchecked Sendable {
    public static let fileName = "engine.log"
    /// What the service process itself prints (stdout and stderr: launchd's `StandardOutPath`/`StandardErrorPath`, an
    /// unmanaged run's output). Kept apart from `fileName` (SVC-7 review fix 4): launchd holds its own descriptor on it, so it
    /// is never renamed; past `rotateBytes` it is emptied in place (writers append, so they go on at its new end): at a start,
    /// and during a run every `captureCheckEvery` log lines (SVC-7 review m4: launchd keeps appending to it while the log
    /// rotates and caps) and every `captureCheckInterval` (final review F7: the engine writes its own lines there at every
    /// tick, while a quiet service writes few log lines for weeks).
    /// Its lines are the process's raw output: `brahma engine logs --stderr` shows them through the secret gate.
    public static let captureFileName = "engine.stderr.log"
    public static let rotateBytes: Int64 = 20 * 1024 * 1024
    public static let keep = 3
    public static let capBytes: Int64 = 100 * 1024 * 1024
    /// How often a run looks at the process-output file on its own clock (`captureFileName`).
    public static let captureCheckInterval: Duration = .seconds(600)
    static let withheld = "[withheld]"

    private let lock = NSLock()
    private let handle: FileHandle?
    private var budget: Int64
    private var capped = false
    private var gate: (@Sendable (String) -> String?)?
    private var listener: (@Sendable (String) -> Void)?
    private let clock: @Sendable () -> Date
    /// The data home whose process-output file is trimmed during the run (nil: a detached log).
    private let paths: BrahmaPaths?
    private let captureCheckEvery: Int
    private var writesSinceCaptureCheck = 0
    /// The timed look at the process-output file (final review F7); cancelled with the log.
    private var captureTimer: (any DispatchSourceTimer)?

    /// The log at `paths`, opened (and rotated) for this run. `captureCheckInterval`: nil for no timed look at the
    /// process-output file (a test that counts the looks).
    public convenience init(paths: BrahmaPaths, clock: @escaping @Sendable () -> Date = { .now }, captureCheckEvery: Int = 256,
                            captureCheckInterval: Duration? = ServiceLog.captureCheckInterval) throws {
        let opened = try Self.openRotated(paths: paths)
        self.init(handle: opened.handle, budget: opened.budget, clock: clock, paths: paths, captureCheckEvery: captureCheckEvery)
        if let captureCheckInterval { startCaptureTimer(every: captureCheckInterval, paths: paths) }
    }

    deinit { captureTimer?.cancel() }

    /// The timer holds the log weakly: it ends with the log.
    private func startCaptureTimer(every interval: Duration, paths: BrahmaPaths) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let parts = interval.components
        let nanoseconds = max(1_000_000, Int(parts.seconds) * 1_000_000_000 + Int(parts.attoseconds / 1_000_000_000))
        timer.schedule(deadline: .now() + .nanoseconds(nanoseconds), repeating: .nanoseconds(nanoseconds), leeway: .nanoseconds(nanoseconds / 10))
        timer.setEventHandler { [weak self] in self?.trimCaptureNow(paths) }
        lock.withLock { captureTimer = timer }
        timer.resume()
    }

    /// A log with no file (the service could not open one): lines still reach the `log` stream's subscribers.
    public static func detached(clock: @escaping @Sendable () -> Date = { .now }) -> ServiceLog {
        ServiceLog(handle: nil, budget: 0, clock: clock)
    }

    private init(handle: FileHandle?, budget: Int64, clock: @escaping @Sendable () -> Date, paths: BrahmaPaths? = nil,
                 captureCheckEvery: Int = 256) {
        self.handle = handle
        self.budget = budget
        self.clock = clock
        self.paths = paths
        self.captureCheckEvery = max(1, captureCheckEvery)
    }

    /// The secret gate: set when the Store opens, cleared when it closes.
    public func setGate(_ gate: (@Sendable (String) -> String?)?) { lock.withLock { self.gate = gate } }

    /// The open Store's gate (`redactedForDisplay`), failing closed (nil) whenever it cannot vouch for a line: the redactor
    /// has not loaded, a secret failed to load (`secretsHeld`), or it is behind the database (a secret was added or replaced
    /// since its last load, or the version cannot be read), so a value it does not hold yet never passes.
    public static func storeGate(_ store: Store) -> @Sendable (String) -> String? {
        { line in
            let behind: Bool
            do { behind = try store.secretsReloadNeeded() } catch { return nil }
            guard !behind, !store.secretsHeld else { return nil }
            return store.redactedForDisplay(line)
        }
    }

    /// Who gets every written line (the `log` stream's subscribers).
    func setListener(_ listener: (@Sendable (String) -> Void)?) { lock.withLock { self.listener = listener } }

    /// Writes `event` with `fields`, as `<ISO time> <event> key=value …`.
    public func write(_ event: StaticString, _ fields: KeyValuePairs<StaticString, LogField> = [:]) {
        let line = Self.line(time: clock(), event: event, fields: fields, gate: lock.withLock { gate })
        let (out, notify, checkCapture): (Data?, (@Sendable (String) -> Void)?, Bool) = lock.withLock {
            writesSinceCaptureCheck += 1
            let check = paths != nil && writesSinceCaptureCheck >= captureCheckEvery
            if check { writesSinceCaptureCheck = 0 }
            let (out, notify) = take(line)
            return (out, notify, check)
        }
        if checkCapture, let paths { trimCaptureNow(paths) }
        if let out, let handle {
            do { try handle.write(contentsOf: out) } catch {
                // The disk refused the line: the log is best effort, the stream below still gets it.
                FileHandle.standardError.write(Data("brahma engine: the log could not be written\n".utf8))
            }
        }
        notify?(line)
    }

    /// What `write` writes for `line` under the cap (and to whom it is streamed). Called with `lock` held.
    private func take(_ line: String) -> (Data?, (@Sendable (String) -> Void)?) {
        let bytes = Data((line + "\n").utf8)
        guard handle != nil else { return (nil, listener) }
        if Int64(bytes.count) <= budget {
            budget -= Int64(bytes.count)
            return (bytes, listener)
        }
        guard !capped else { return (nil, nil) }
        capped = true
        return (Data("\(Self.stamp(clock())) log cap reached; further lines dropped until the engine restarts\n".utf8), nil)
    }

    /// The process-output file emptied when it is over `rotateBytes` (best effort: a failure is the next check's).
    private func trimCaptureNow(_ paths: BrahmaPaths) {
        do { try Self.trimCapture(try Self.logsDirectory(paths), under: paths.logsDir) } catch {
            FileHandle.standardError.write(Data("brahma engine: the process output file could not be trimmed\n".utf8))
        }
    }

    /// The line `write` writes (the gate applied, or the free text withheld).
    static func line(time: Date, event: StaticString, fields: KeyValuePairs<StaticString, LogField>,
                     gate: (@Sendable (String) -> String?)?) -> String {
        var fixed = "\(stamp(time)) \(event)"
        var full = fixed
        var hasFree = false
        for (key, value) in fields {
            let (text, free) = value.rendered
            hasFree = hasFree || free
            full += " \(key)=\(text)"
            fixed += " \(key)=\(free ? withheld : text)"
        }
        guard hasFree else { return full }
        guard let gate, let gated = gate(full) else { return fixed }
        return gated
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true).timeSeparator(.colon))
    }

    // MARK: Opening and rotation

    /// The plan's `ServiceLog.open(paths:)`, named `fileForRun` (the safety lint's descriptor rule reads any `open(`): the
    /// log file for this run, rotated first.
    public static func fileForRun(paths: BrahmaPaths) throws -> FileHandle {
        try openRotated(paths: paths).handle
    }

    /// The `logs` directory (made 0700 when missing, opened without following a link), the rotation, and the file opened for
    /// appending with what is left of the cap.
    static func openRotated(paths: BrahmaPaths) throws -> (handle: FileHandle, budget: Int64) {
        let logs = try logsDirectory(paths)
        try trimCapture(logs, under: paths.logsDir)
        if let current = logs.status(of: fileName), Int64(current.st_size) > rotateBytes {
            try rotate(logs, under: paths.logsDir)
        }
        try trimToCap(logs, under: paths.logsDir)
        if logs.status(of: fileName) == nil {
            try EngineFiles.replaceFile(in: logs, relative: fileName, data: Data(), mode: 0o600)
        }
        guard let opened = try EngineFiles.openFile(in: logs, relative: fileName, flags: O_WRONLY | O_APPEND) else {
            throw UnsafeEngineFile(path: paths.logsDir.appending(path: fileName).path, problem: "vanished while it was opened")
        }
        let used = rotatedNames.reduce(Int64(opened.st.st_size)) { $0 + Int64(logs.status(of: $1)?.st_size ?? 0) }
        return (FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true), max(0, capBytes - used))
    }

    /// The `logs` directory (made 0700 when missing), opened without following a link.
    static func logsDirectory(_ paths: BrahmaPaths) throws -> EngineFiles.OpenDirectory {
        let home = try EngineFiles.openAnchored(paths.home)
        let logsName = paths.logsDir.lastPathComponent
        switch home.kind(of: logsName) {
        case .missing: return try home.makeDirectory(logsName, mode: 0o700)
        case .directory: return try home.child(logsName)
        case .link, .other:
            throw UnsafeEngineFile(path: paths.logsDir.path, problem: "is not a real directory", kind: .notRegular)
        }
    }

    /// The process-output file for an unmanaged run (`UnmanagedLauncher`), opened for appending (made 0600 when missing),
    /// emptied first when it is over `rotateBytes`.
    public static func captureFileForRun(paths: BrahmaPaths) throws -> FileHandle {
        let logs = try logsDirectory(paths)
        try trimCapture(logs, under: paths.logsDir)
        if logs.status(of: captureFileName) == nil {
            try EngineFiles.replaceFile(in: logs, relative: captureFileName, data: Data(), mode: 0o600)
        }
        guard let opened = try EngineFiles.openFile(in: logs, relative: captureFileName, flags: O_WRONLY | O_APPEND) else {
            throw UnsafeEngineFile(path: paths.logsDir.appending(path: captureFileName).path, problem: "vanished while it was opened")
        }
        return FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true)
    }

    /// The process-output file emptied in place when it is over `rotateBytes` (never renamed: launchd's descriptor stays on it).
    static func trimCapture(_ logs: EngineFiles.OpenDirectory, under dir: URL) throws {
        guard let current = logs.status(of: captureFileName), Int64(current.st_size) > rotateBytes,
              let opened = try EngineFiles.openFile(in: logs, relative: captureFileName, flags: O_WRONLY) else { return }
        defer { close(opened.fd) }
        guard ftruncate(opened.fd, 0) == 0 else {
            throw UnsafeEngineFile(path: dir.appending(path: captureFileName).path, problem: "cannot be emptied (\(String(cString: strerror(errno))))")
        }
    }

    static var rotatedNames: [String] { (1...keep).map { "\(fileName).\($0)" } }

    /// `engine.log.keep` removed, each `engine.log.n` renamed to `.n+1` (never over an existing name), `engine.log` to `.1`.
    static func rotate(_ logs: EngineFiles.OpenDirectory, under dir: URL) throws {
        try remove("\(fileName).\(keep)", in: logs, under: dir)
        for n in stride(from: keep - 1, through: 1, by: -1) where logs.status(of: "\(fileName).\(n)") != nil {
            try EngineFiles.renameFile(in: logs, from: "\(fileName).\(n)", to: "\(fileName).\(n + 1)")
        }
        try EngineFiles.renameFile(in: logs, from: fileName, to: "\(fileName).1")
    }

    /// The oldest rotated files removed while all of them and the current one together are over `capBytes`.
    static func trimToCap(_ logs: EngineFiles.OpenDirectory, under dir: URL) throws {
        func size(_ name: String) -> Int64 { Int64(logs.status(of: name)?.st_size ?? 0) }
        var total = ([fileName] + rotatedNames).reduce(0) { $0 + size($1) }
        for name in rotatedNames.reversed() where total > capBytes && logs.status(of: name) != nil {
            total -= size(name)
            try remove(name, in: logs, under: dir)
        }
    }

    private static func remove(_ name: String, in logs: EngineFiles.OpenDirectory, under dir: URL) throws {
        guard logs.status(of: name) != nil else { return }
        try BoundedRemoval.check(dir.appending(path: name), strictlyUnder: dir)
        try logs.remove(name)
    }
}
