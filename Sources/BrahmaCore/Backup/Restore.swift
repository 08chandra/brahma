import Foundation
import GRDB
import BrahmaEngineClient

public enum RestoreError: Error, Equatable, CustomStringConvertible, LocalizedError {
    /// The `OrchestratorLock` is held: the app or `brahma run` is running.
    case engineRunning
    /// Another process has the database (or its `-wal`/`-shm`) open.
    case dbOpenElsewhere([Int32])
    case corrupt
    /// The snapshot was written by a newer Brahma than this one.
    case newerSchema
    case notFound
    /// No tool to list who has the database open (`lsof` on macOS, `/proc` on Linux).
    case cannotCheckOpeners
    case failed(String)

    public var description: String {
        switch self {
        case .engineRunning: "Brahma is running (the app or 'brahma run'); quit it first"
        case .dbOpenElsewhere(let pids): DBOpeners.refusal(pids)
        case .corrupt: "that snapshot failed its integrity check"
        case .newerSchema: "that snapshot was written by a newer Brahma; update Brahma first"
        case .notFound: "no such snapshot"
        case .cannotCheckOpeners: "cannot tell whether another process has the database open (lsof is unavailable)"
        case .failed(let text): text
        }
    }
    public var errorDescription: String? { description }
}

/// Who has the database open, other than this process.
public enum DBOpeners {
    /// Awake seconds `lsof` may take before it is killed and the check reported impossible (`cannotCheckOpeners`).
    public static let lsofTimeout: TimeInterval = 20
    /// Seconds between SIGTERM and SIGKILL of a timed-out `lsof`.
    static let killGrace: TimeInterval = 1
    /// Awake seconds to wait for `lsof` to be gone after SIGKILL. A process that survives it (stuck in the kernel) is abandoned
    /// and the check reported impossible, so a restore never waits on it.
    static let killWait: TimeInterval = 2

    /// Final review F2: how long a restore that suspended the engine service waits for the engine's own processes (its
    /// turns' `brahma mcp`, its replication) to let go of the database. The suspension already stopped them; this is for one
    /// still exiting.
    package static let engineOpenersGrace: TimeInterval = 10

    /// `pid 412 (sqlite3), pid 977`: each opener with its program's name when the system still says it.
    package static func named(_ pids: [Int32]) -> String {
        pids.map { pid in name(of: pid).map { "pid \(pid) (\($0))" } ?? "pid \(pid)" }.joined(separator: ", ")
    }

    /// What a restore says when other processes have the database open. The Brahma app is one as soon as it is open, and
    /// "close it" does not say what to do about it: it is named, with the way (quit it). Only a text: a wrong guess about
    /// which process is the app changes no decision.
    package static func refusal(_ pids: [Int32], program: (Int32) -> String? = { DBOpeners.program(of: $0) }) -> String {
        let apps = pids.filter { isBrahmaApp(program($0)) }
        if apps.isEmpty { return "another process has the database open (\(named(pids))); close it first" }
        let app = "the Brahma app (\(apps.map { "pid \($0)" }.joined(separator: ", ")))"
        let others = pids.filter { !apps.contains($0) }
        if others.isEmpty { return "\(app) has the database open; quit the Brahma app first" }
        return "\(app) and another process (\(named(others))) have the database open; quit the Brahma app and close the other first"
    }

    /// Whether `program` (the executable a process runs, as the system says) is the Brahma app's: `Brahma` in the
    /// `Contents/MacOS` of an application bundle. By the program's place, never by a name a process gives itself.
    package static func isBrahmaApp(_ program: String?) -> Bool {
        guard let program, PathBytes.isAbsolute(program) else { return false }
        let executable = URL(fileURLWithPath: program)
        let macOS = executable.deletingLastPathComponent(), contents = macOS.deletingLastPathComponent()
        return executable.lastPathComponent == "Brahma" && macOS.lastPathComponent == "MacOS"
            && contents.lastPathComponent == "Contents" && contents.deletingLastPathComponent().pathExtension == "app"
    }

    /// The executable `pid` runs (`proc_pidpath`), nil when the process is gone or cannot be read.
    package static func program(of pid: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return nil
        #endif
    }

    /// The program's name as the process table has it (`proc_name`): a name the system gives,
    /// never the process's own arguments. Nil when the process is gone or cannot be read.
    package static func name(of pid: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        let text = String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        // No name elsewhere: the message shows the pid alone.
        let text = ""
        #endif
        // A name is a label in an owner message: printable ASCII only, bounded.
        let safe = String(text.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F }.prefix(64).map(Character.init))
        return safe.isEmpty ? nil : safe
    }

    /// Which of `openers` are the engine service's own: the service's process and its descendants (a running turn's
    /// `claude` and `brahma mcp`, the engine's replication). Read from the process table's parent links.
    package static func engineOwn(_ openers: [Int32], service: Int32) -> [Int32] {
        openers.filter { $0 == service || ProcessAncestry.chain(of: $0).contains(service) }
    }

    /// The processes other than this one that have the database (or its `-wal`/`-shm`) open.
    public static func pids(of db: URL) throws -> [Int32] {
        try pids(of: db, lsof: "/usr/sbin/lsof", timeout: lsofTimeout)
    }

    /// `lsof`, `timeout` and `killWait` are test seams (macOS only).
    static func pids(of db: URL, lsof: String, timeout: TimeInterval, killWait: TimeInterval = DBOpeners.killWait) throws -> [Int32] {
        let files = [db.path, db.path + "-wal", db.path + "-shm"].filter { FileManager.default.fileExists(atPath: $0) }
        guard !files.isEmpty else { return [] }
        let me = getpid()
        #if os(Linux)
        var found = Set<Int32>()
        guard let procs = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { throw RestoreError.cannotCheckOpeners }
        let wanted = Set(files.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        for entry in procs {
            guard let pid = Int32(entry), pid != me,
                  let fds = try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(entry)/fd") else { continue }
            for fd in fds {
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(entry)/fd/\(fd)"), wanted.contains(target) {
                    found.insert(pid)
                    break
                }
            }
        }
        return found.sorted()
        #else
        guard FileManager.default.isExecutableFile(atPath: lsof) else { throw RestoreError.cannotCheckOpeners }
        // Bounded in awake time (`GroupExec`): a hung lsof is SIGTERMed, then SIGKILLed with its group, and abandoned if it
        // is still there `killWait` later; its output is never waited on after a timeout.
        let r = GroupExec.run(executable: lsof, arguments: ["-t"] + files, environment: ProcessInfo.processInfo.environment,
                              output: .capture(cap: 1 << 20, stderr: false), timeout: timeout, killGrace: killGrace,
                              abandonAfter: killWait)
        guard r.launched, !r.timedOut else { throw RestoreError.cannotCheckOpeners }
        // 0: something found; 1: nothing open. Anything else means lsof itself failed.
        guard r.status == 0 || r.status == 1 else { throw RestoreError.cannotCheckOpeners }
        let pids = String(decoding: r.output, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
        return Array(Set(pids.filter { $0 != me })).sorted()
        #endif
    }
}

/// The places around the restore's rename, and before its last step, where its process may die (`BackupService.restoreFault`).
package enum RestoreFaultPoint: String, Sendable { case beforeSwap, swapped, beforeLast }

/// The restore marker `<home>/run/restored-at`. It holds only the nonce of a `restoreEvent` row; the marker by itself grants
/// nothing. It is honoured only when it is a regular file (never a link) in this user's private `run/` directory, owned by this
/// user, mode 0600, at most `maxBytes`, and its nonce names a restore event the database has not taken up yet.
public enum RestoreMarker {
    public static let maxBytes = 512

    public enum Reading: Equatable, Sendable {
        case absent
        /// A well-formed marker; its nonce still has to match an unconsumed `restoreEvent` row.
        case nonce(String)
        /// Not honoured. `removable`: unlinking it is safe (its directory is this user's own, and it is not a directory).
        /// `identity` tells one bad marker from the next, so each is logged once.
        case ignored(reason: String, removable: Bool, identity: String)
    }

    /// 256 bits from `SystemRandomNumberGenerator`, as 64 lowercase hex digits.
    static func makeNonce() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<4).map { _ -> String in
            let hex = String(rng.next() as UInt64, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
    }

    static func isNonce(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Reads the marker without following a link (lstat, then `O_NOFOLLOW` and an fstat that must name the same file).
    public static func read(_ url: URL) -> Reading {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            let code = errno
            return code == ENOENT ? .absent : .ignored(reason: "it cannot be examined (errno \(code))", removable: false, identity: "lstat:\(code)")
        }
        let identity = "\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mode)"
        let dir = url.deletingLastPathComponent().path
        var ds = stat()
        let dirStat: Bool = lstat(dir, &ds) == 0
        let dirIsDirectory: Bool = (ds.st_mode & S_IFMT) == S_IFDIR
        let dirIsMine: Bool = ds.st_uid == getuid()
        let dirIsPrivate: Bool = (ds.st_mode & mode_t(0o022)) == 0
        let dirSafe = dirStat && dirIsDirectory && dirIsMine && dirIsPrivate
        let type = st.st_mode & S_IFMT
        func ignored(_ reason: String) -> Reading {
            .ignored(reason: reason, removable: dirSafe && type != S_IFDIR, identity: identity + " " + reason)
        }
        guard dirSafe else { return ignored("its directory is not this user's private run directory") }
        if type == S_IFLNK { return ignored("it is a symbolic link") }
        guard type == S_IFREG else { return ignored("it is not a regular file") }
        guard st.st_uid == getuid() else { return ignored("it is owned by uid \(st.st_uid), not this user") }
        let permissions: mode_t = st.st_mode & mode_t(0o7777)
        guard permissions == mode_t(0o600) else { return ignored("its mode is \(String(permissions, radix: 8)), not 600") }
        guard st.st_size <= maxBytes else { return ignored("it is too large (\(st.st_size) bytes)") }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return ignored("it cannot be opened without following a link (errno \(errno))") }
        defer { _ = closeMarkerFD(fd) }
        var fs = stat()
        guard fstat(fd, &fs) == 0 else { return ignored("it cannot be examined once open") }
        let same: Bool = fs.st_dev == st.st_dev && fs.st_ino == st.st_ino
        let stillRegular: Bool = (fs.st_mode & S_IFMT) == S_IFREG && fs.st_uid == getuid()
        let stillPrivate: Bool = (fs.st_mode & mode_t(0o7777)) == mode_t(0o600)
        guard same, stillRegular, stillPrivate else { return ignored("it changed while it was read") }
        guard let bytes = readMarkerFD(fd, limit: maxBytes + 1) else { return ignored("it cannot be read") }
        guard bytes.count <= maxBytes else { return ignored("it is too large") }
        let first = String(decoding: bytes, as: UTF8.self).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        guard isNonce(first) else { return ignored("it holds no restore nonce") }
        return .nonce(first)
    }

    /// Writes `<nonce>\n` as a fresh 0600 file (`O_CREAT|O_EXCL|O_NOFOLLOW`), fsynced, then renamed over the marker.
    public static func write(nonce: String, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try BrahmaPaths.ensurePrivateDirectory(dir)
        let staging = dir.appending(path: ".\(url.lastPathComponent).\(makeNonce().prefix(16)).tmp")
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RestoreError.failed("could not write the restore marker (errno \(errno))") }
        let ok = fchmod(fd, 0o600) == 0 && writeMarkerFD(fd, Array((nonce + "\n").utf8)) && fsync(fd) == 0
        let closed = closeMarkerFD(fd)
        guard ok, closed, rename(staging.path, url.path) == 0 else {
            let code = errno
            unlink(staging.path)
            throw RestoreError.failed("could not write the restore marker (errno \(code))")
        }
        BackupService.syncDirectory(dir)
    }
}

private func readMarkerFD(_ fd: Int32, limit: Int) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: limit)
    var total = 0
    while total < limit {
        let n = buffer.withUnsafeMutableBytes { raw in read(fd, raw.baseAddress! + total, limit - total) }
        if n < 0 { if errno == EINTR { continue }; return nil }
        if n == 0 { break }
        total += n
    }
    return Array(buffer[..<total])
}

private func writeMarkerFD(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    var done = 0
    while done < bytes.count {
        let n = bytes.withUnsafeBytes { raw in write(fd, raw.baseAddress! + done, bytes.count - done) }
        if n < 0 { if errno == EINTR { continue }; return false }
        done += n
    }
    return true
}

private func closeMarkerFD(_ fd: Int32) -> Bool { close(fd) == 0 }

public struct RepoAhead: Equatable, Sendable {
    public let company: String
    public let commitsAfterSnapshot: Int
    /// The commits stay in git, but a restore re-adopts only the snapshot's own record of `main` (Task 12 fix 1): the owner reviews
    /// and accepts the newer head, as for any move of `main` outside Brahma. `brahma main accept` takes `main` as it stands, which is the
    /// newer head only until the main guard has put `main` back; from then on it is the saved ref that has to be adopted.
    public var warning: String {
        "\(company): repo has \(commitsAfterSnapshot) commits after the snapshot; they are kept, but Brahma will not adopt them "
            + "until you review main and accept it. Once it runs, it puts main back to the snapshot's commit and saves the newer one under a "
            + "refs/brahma/foreign/ ref; its notice \"main restored\" has the command that takes that one (brahma merge adopt-main <company> <ref>). "
            + "brahma main accept takes it only while main still stands there"
    }
}

/// A company whose repo could not be checked for commits after the snapshot (S5 fix 3, R1): git refused (the tools are not
/// resolved, `ToolPathsError.notInstalled`) or failed. Said, never dropped: the commits it may hold are not adopted either way.
public struct RepoUnchecked: Equatable, Sendable {
    public let company: String
    /// One line.
    public let reason: String
    public var warning: String { "could not check \(company)'s repo for commits after the snapshot: \(reason)" }
}

public struct RestorePlan: Equatable, Sendable {
    public let snapshot: URL
    public let snapshotDate: Date?
    public let reposAhead: [RepoAhead]
    public let reposUnchecked: [RepoUnchecked]
    /// The newest data-home snapshot at or before the database snapshot: what `restore(_:withFiles:)` puts the files back to.
    public let homeSnapshot: HomeSnapshotInfo?
    /// Final review F2: an engine service runs this data home (the restore suspends it), so who has the database open is
    /// decided inside the suspension, once its turns have stopped.
    package let underService: Bool
    /// The engine service's own processes that had the database open when the plan was made (its running turns' helpers,
    /// its replication): the suspension stops them; they are never an obstacle the owner must clear.
    package let engineOpeners: [Int32]
    public var warnings: [String] { reposAhead.map(\.warning) + reposUnchecked.map(\.warning) }
    /// What the owner is told before the restore runs, in place of a pid: the engine's running work is stopped for it.
    package var engineNotice: String? {
        engineOpeners.isEmpty ? nil
            : "the engine is working on this database now; its running turns will be stopped for the restore"
    }

    public init(snapshot: URL, snapshotDate: Date?, reposAhead: [RepoAhead], reposUnchecked: [RepoUnchecked] = [],
                homeSnapshot: HomeSnapshotInfo? = nil, underService: Bool = false, engineOpeners: [Int32] = []) {
        self.snapshot = snapshot; self.snapshotDate = snapshotDate; self.reposAhead = reposAhead
        self.reposUnchecked = reposUnchecked; self.homeSnapshot = homeSnapshot
        self.underService = underService; self.engineOpeners = engineOpeners
    }
}

public struct RestoreOutcome: Equatable, Sendable {
    /// The byte copy of the database as it was (`brahma.sqlite.pre-restore-<stamp>`).
    public let previousCopy: URL?
    /// The verified pre-restore snapshot, when the old database could still be snapshotted.
    public let preRestoreSnapshot: URL?
    public var warnings: [String]
    /// With `withFiles`: the files put back from the data-home snapshot, and where the ones they replaced were kept.
    public var filesRestored: Int = 0
    public var filesPreRestore: URL?
    /// With `withFiles`: the data-home snapshot the files came from, and the entries it refused (`HomeRestoreResult.refused`).
    public var filesSnapshot: HomeSnapshotInfo?
    public var filesRefused: [String] = []
    /// The restore before this one left its files half back and this one put none back: it has not finished, and Brahma stays held.
    package var unfinished: UnfinishedRestore?
}

extension BackupService {
    /// `<home>/run/restored-at`: written by a restore with the nonce of its `restoreEvent` row (`RestoreMarker`); the next
    /// Orchestrator tick that sees it, and finds that row unconsumed, re-adopts each company's recorded `main`.
    public static func restoreMarker(paths: BrahmaPaths) -> URL { paths.runDir.appending(path: "restored-at") }
    static func restoreMarker(home: URL) -> URL { home.appending(path: "run/restored-at") }

    /// The paths the engine lock and the service are found by (the data home's).
    package var lockPaths: BrahmaPaths { BrahmaPaths(home: home, workspaces: home) }

    // MARK: Validation and plan

    /// The checks every snapshot must pass: it exists, passes `integrity_check`, and is not from a newer schema.
    func validate(snapshot: URL) throws {
        guard FileManager.default.fileExists(atPath: snapshot.path) else { throw RestoreError.notFound }
        guard integrityCheck(snapshot) == ["ok"] else { throw RestoreError.corrupt }
        do {
            let queue = try Self.openForReading(snapshot)
            defer { try? queue.close() }
            if try queue.read({ db in try Migrations.migrator().hasBeenSuperseded(db) }) { throw RestoreError.newerSchema }
        } catch let error as RestoreError {
            throw error
        } catch {
            throw RestoreError.corrupt
        }
    }

    /// The newest snapshot that passes `validate`.
    public func latestGood() -> BackupInfo? {
        list().first { (try? validate(snapshot: $0.url)) != nil }
    }

    /// `date`: when the snapshot's content is from, for a file whose name does not say (a Litestream point-in-time rebuild).
    public func planRestore(snapshot: URL) throws -> RestorePlan { try planRestore(snapshot: snapshot, date: nil) }

    public func planRestore(snapshot: URL, date explicitDate: Date?) throws -> RestorePlan {
        try planRestore(snapshot: snapshot, date: explicitDate, probe: { EngineSuspension.probe(paths: $0) })
    }

    /// `planRestore` with the engine-lock probe given (tests: a service in the test's own process is asked as another
    /// process would ask it, `EngineSuspension.probe(paths:timeout:checkInProcess:)`).
    package func planRestore(snapshot: URL, date explicitDate: Date?, probe probeLock: (BrahmaPaths) -> EngineLockProbe) throws -> RestorePlan {
        guard FileManager.default.fileExists(atPath: snapshot.path) else { throw RestoreError.notFound }
        // Plan R Task 16: a probe, never a suspension (nothing is held after this: the real check is `restore`, which holds
        // the lock throughout). The resident service is no obstacle: `restore` suspends it, and its engine's own hold on the
        // database is let go then; anyone else holding the lock is.
        let probe = probeLock(lockPaths)
        if probe == .held { throw RestoreError.engineRunning }
        // Final review F2: with a service, its own processes (a running turn's `brahma mcp` keeps the database open, as the
        // engine's replication does) are not an obstacle here: the suspension stops them, and the check that decides is the
        // one `restore` makes inside it. Anyone else with the database open is refused now, before anything is changed.
        let service = probe == .service ? EngineLock.recordedHolder(paths: lockPaths) : nil
        let openers = try DBOpeners.pids(of: database)
        let own = service.map { DBOpeners.engineOwn(openers, service: $0) } ?? []
        let foreign = openers.filter { !own.contains($0) }
        if !foreign.isEmpty { throw RestoreError.dbOpenElsewhere(foreign) }
        try validate(snapshot: snapshot)
        let date = explicitDate ?? Self.parse(name: snapshot.lastPathComponent)?.date
        let repos = reposAhead(of: snapshot)
        return RestorePlan(snapshot: snapshot, snapshotDate: date, reposAhead: repos.ahead, reposUnchecked: repos.unchecked,
                           homeSnapshot: date.flatMap { HomeSnapshot.newest(atOrBefore: $0, paths: lockPaths) },
                           underService: probe == .service, engineOpeners: own.filter { $0 != service })
    }

    /// The newest snapshot taken at or before `date` that passes `validate` (`brahma restore --at`).
    public func snapshot(atOrBefore date: Date) -> BackupInfo? {
        list().first { $0.date <= date && (try? validate(snapshot: $0.url)) != nil }
    }

    /// Companies whose `main` has commits the snapshot's record of it does not: they survive a restore (git is not touched).
    /// A repo git cannot count (tools not installed, git refused or failed) is `unchecked`, never silently left out (S5 fix 3, R1).
    private func reposAhead(of snapshot: URL) -> (ahead: [RepoAhead], unchecked: [RepoUnchecked]) {
        guard let queue = try? Self.openForReading(snapshot) else { return ([], []) }
        defer { try? queue.close() }
        let rows = (try? queue.read { db in
            try Row.fetchAll(db, sql: "SELECT name, workspacePath, mainCommit FROM company WHERE mainCommit IS NOT NULL ORDER BY createdAt, rowid")
        }) ?? []
        var ahead: [RepoAhead] = []
        var unchecked: [RepoUnchecked] = []
        for row in rows {
            let name: String = row["name"], path: String = row["workspacePath"], recorded: String = row["mainCommit"]
            guard FileManager.default.fileExists(atPath: path + "/.git") else { continue }
            let git = GitWorkspace(root: URL(fileURLWithPath: path, isDirectory: true))
            do {
                guard let n = try git.commitCount(from: recorded, to: GitWorkspace.mainRef) else {
                    unchecked.append(RepoUnchecked(company: name, reason: "git could not count the commits from the recorded main "
                        + "(\(Self.flatText(recorded))) to main"))
                    continue
                }
                if n > 0 { ahead.append(RepoAhead(company: name, commitsAfterSnapshot: n)) }
            } catch {
                // One line, whole: the reason is the point (not `flatText`'s 200-character cut).
                unchecked.append(RepoUnchecked(company: name, reason: "\(error)".split(whereSeparator: \.isNewline).joined(separator: " ")))
            }
        }
        return (ahead, unchecked)
    }

    /// The workspace of every company row in `snapshot` (the table `reposAhead` reads): `brahma restore`'s forbidden roots for
    /// its tools, with the current database's (S5 fix 3, R1). Throws when the file or the table cannot be read.
    public func workspacePaths(snapshot: URL) throws -> [String] {
        try Self.companyWorkspacePaths(in: try Self.openForReading(snapshot))
    }

    /// The same, from the current database, read without touching it (Ruling S5-8; a dry run reads it too). Its file and its
    /// WAL are copied into a private directory outside the data home (the WAL first), and the copy is read. SQLite never
    /// opens the live files, so no read mark lands in their `-shm` and no close checkpoints their WAL. Rows that are only in
    /// the WAL (an engine that was killed) are read too, which `?mode=ro&immutable=1` would miss. If either file changed while
    /// it was copied, the copy is made again, at most `liveCopyAttempts` times. No current database (a fresh home): nothing
    /// to list. Throws when it cannot be read: not a regular file, a WAL with no database, a copy that keeps changing, or a
    /// file SQLite cannot read.
    public func liveWorkspacePaths() throws -> [String] {
        let db = database.path, wal = database.path + "-wal"
        let fm = FileManager.default
        guard let dbStamp = try Self.fileStamp(db, fm) else {
            if try Self.fileStamp(wal, fm) != nil { throw BackupError.io("\(database.lastPathComponent)-wal is there without its database") }
            return []
        }
        var stamps = (dbStamp, try Self.fileStamp(wal, fm))
        for _ in 0..<Self.liveCopyAttempts {
            let dir = fm.temporaryDirectory.appending(path: "brahma-restore-live-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { bestEffort("remove the copy of the current database read for its workspaces") { try fm.removeItem(at: dir) } }
            let copy = dir.appending(path: "live.sqlite")
            if stamps.1 != nil { try fm.copyItem(atPath: wal, toPath: copy.path + "-wal") }
            try fm.copyItem(atPath: db, toPath: copy.path)
            let now = (try Self.fileStamp(db, fm), try Self.fileStamp(wal, fm))
            guard now.0 == stamps.0, now.1 == stamps.1 else {
                guard let changed = now.0 else { throw BackupError.io("\(database.lastPathComponent) went away while it was read") }
                stamps = (changed, now.1)
                continue
            }
            return try Self.companyWorkspacePaths(in: try DatabaseQueue(path: copy.path))
        }
        throw BackupError.io("\(database.lastPathComponent) kept changing while it was copied to be read")
    }

    /// How many times `liveWorkspacePaths` copies a database that changed while it was copied.
    static let liveCopyAttempts = 3

    /// What says a file changed: inode, size and modification time. Nil when there is no such file. Throws when it is not a
    /// regular file (a link is never followed: `attributesOfItem` describes the link itself) or cannot be read.
    private static func fileStamp(_ path: String, _ fm: FileManager) throws -> String? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try fm.attributesOfItem(atPath: path) } catch CocoaError.fileReadNoSuchFile { return nil } catch {
            throw BackupError.io("\(path) cannot be read: \(error)")
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw BackupError.io("\(path) is not a regular file") }
        let inode = attributes[.systemFileNumber].map { "\($0)" } ?? "?"
        let size = attributes[.size].map { "\($0)" } ?? "?"
        let mtime = (attributes[.modificationDate] as? Date).map { "\($0.timeIntervalSinceReferenceDate)" } ?? "?"
        return "\(inode) \(size) \(mtime)"
    }

    private static func companyWorkspacePaths(in queue: DatabaseQueue) throws -> [String] {
        defer { bestEffort("close a database read for its workspaces") { try queue.close() } }
        return try queue.read { db in try String.fetchAll(db, sql: "SELECT workspacePath FROM company ORDER BY createdAt, rowid") }
    }

    /// Ruling S-c1 for `brahma restore` (S5 fix 3, R1): it runs engine git (`reposAhead`, the restore epoch's listing) and,
    /// with WAL shipping, litestream, without opening the store, so it installs the engine's tools here first, from `path`.
    /// The forbidden roots are the data home, the workspaces directory and the workspace of every company that the current
    /// database (`liveWorkspacePaths`, which never touches it, so a dry run reads it too) and `snapshot` list.
    /// Ruling S5-8: never against a partial list. When either list cannot be read, or neither lists a workspace, the real
    /// roots are unknown: nothing is installed (every git then refuses with `notInstalled`), and the returned note says the
    /// git checks were skipped and why. Nil when installed.
    public func installRestoreTools(paths: BrahmaPaths, snapshot: URL?,
                                    path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> String? {
        var workspaces: [String] = []
        var lists: [(what: String, read: () throws -> [String])] = [("the current database", { try liveWorkspacePaths() })]
        if let snapshot { lists.append(("the snapshot", { try workspacePaths(snapshot: snapshot) })) }
        for list in lists {
            do { workspaces += try list.read() } catch {
                let why = "\(error)".split(whereSeparator: \.isNewline).joined(separator: " ")
                return Self.toolsSkipped("the company workspaces \(list.what) lists could not be read (\(why))")
            }
        }
        guard !workspaces.isEmpty else {
            return Self.toolsSkipped("neither the current database nor the snapshot lists a company workspace")
        }
        ToolPaths.installForEngine(paths: paths, workspacePaths: Array(Set(workspaces)).sorted(), path: path)
        return nil
    }

    static func toolsSkipped(_ why: String) -> String {
        "git checks were skipped: \(why), so Brahma did not resolve its tools (it resolves them only outside every workspace it knows)"
    }

    // MARK: Restore

    /// Replaces the live database with the snapshot, holding the `OrchestratorLock` throughout.
    ///
    /// 1. checkpoint (`TRUNCATE`) the live database and snapshot it (`.preRestore`), then close it;
    /// 2. keep a byte copy as `brahma.sqlite.pre-restore-<stamp>` (with its log beside it when the checkpoint failed);
    /// 3. copy the snapshot to `brahma.sqlite.restoring`, migrate it and write into it what must not roll back
    ///    (nothing left beside an older staged file is read into it; `RestoreCarry`, final review I3: the owner's stop, so the
    ///    engine comes back stopped, saying until the last step that
    ///    the restore has not finished, `UnfinishedRestore`; the live database's grant
    ///    revocations and used-up uses; every taint mark; the machine-wide lab mark), then check and fsync it;
    /// 4. `rename(2)` it over `brahma.sqlite`: there is never a moment without a database;
    /// 5. remove the stale `-wal`, `-shm` and `-journal`;
    /// 6. record the restore in the restored database (`restoreEvent` with a random nonce, and each company's recorded
    ///    `mainCommit` in `restoreMain`) and write the nonce to the restore marker, before anything else can fail;
    /// 7. rebuild every FTS index (`VACUUM` may have renumbered the implicit rowids the external-content indexes point at) and
    ///    run their integrity check;
    /// 10. the stop and the alerts say that the restore is done (`RestoreTelling.finish`), unless it put no files back and the
    ///     one before it left them half back: it stays unfinished then, with the command that does.
    ///
    /// With `withFiles` the data home's files are put back from `plan.homeSnapshot` (`HomeSnapshot.restore`) right after step 5, and
    /// the purged files the carry redid are removed again, before steps 6 and 7 (so the note states what happened): that snapshot is
    /// verified against its manifest before anything changes, and what the restore overwrites is kept in `.pre-restore-<stamp>/`.
    /// A put-back failure is recorded in the note; steps 6 and 7 still run, and the restore fails after them (B6 NB-1).
    @discardableResult
    /// `redactor` (Ruling FW-29b follow-up (b)): built from the data home's secrets (`purgeRedactor`), so the carry scrubs a purged
    /// name's redacted spelling too; nil scrubs the raw spelling only, and the note says so. Fix round 1 (I-4): the secrets it could
    /// not load are named in the note.
    /// Plan R Task 16: under `EngineSuspension.withEngineSuspended` (a resident service is suspended around it: its engine
    /// quits, closes the database and releases the lock, and resumes on the restored database afterwards).
    public func restore(_ plan: RestorePlan, withFiles: Bool = false, redactor: PurgeRedactor? = nil) throws -> RestoreOutcome {
        let lockPaths = self.lockPaths
        do {
            return try EngineSuspension.withEngineSuspended(paths: lockPaths, reason: "restore",
                                                            ownerKey: { try OwnerProofKey.fromFile(paths: lockPaths) }) { _ in
                try restoreHoldingLock(plan, withFiles: withFiles, redactor: redactor)
            }
        } catch OrchestratorLockError.alreadyRunning {
            throw RestoreError.engineRunning
        } catch let error as OrchestratorLockError {
            throw RestoreError.failed("cannot take the engine lock: \(error)")
        }
    }

    /// The restore for a caller that already holds the engine lock under `EngineSuspension.withEngineSuspended` (the app's
    /// async suspension, Plan R Task 19, ruling 11): `lock` is that suspension's.
    package func restore(_ plan: RestorePlan, holding lock: EngineLock, withFiles: Bool = false,
                         redactor: PurgeRedactor? = nil) throws -> RestoreOutcome {
        try withExtendedLifetime(lock) { try restoreHoldingLock(plan, withFiles: withFiles, redactor: redactor) }
    }

    private func restoreHoldingLock(_ plan: RestorePlan, withFiles: Bool, redactor: PurgeRedactor?) throws -> RestoreOutcome {
        let fm = FileManager.default
        func openersCheck() throws {
            let openers = try DBOpeners.pids(of: database)
            if !openers.isEmpty { throw RestoreError.dbOpenElsewhere(openers) }
        }
        // Final review F2: the check that decides. Under a service the engine has just been suspended (its turns stopped,
        // its Store closed): a process of its own that is still exiting gets `engineOpenersGrace` to let go; whoever has
        // the database open after that is refused, by name, and nothing was changed.
        if plan.underService {
            let deadline = AwakeTime.uptime() + openersGrace
            while true {
                let openers = try DBOpeners.pids(of: database)
                if openers.isEmpty { break }
                if AwakeTime.uptime() >= deadline { throw RestoreError.dbOpenElsewhere(openers) }
                Thread.sleep(forTimeInterval: 0.2)
            }
        } else {
            try openersCheck()
        }
        try validate(snapshot: plan.snapshot)
        if withFiles {
            guard let home = plan.homeSnapshot else {
                throw RestoreError.failed("there is no data-home snapshot at or before that snapshot; nothing was changed "
                    + "(see: brahma restore without --with-files)")
            }
            do { try HomeSnapshot.verify(home) } catch { throw RestoreError.failed("\(error); nothing was changed") }
        }
        var warnings: [String] = []
        var purgedFiles: [RestoreCarry.PurgedFiles] = []
        var preSnapshot: URL?
        let stamp = Self.stamp(now())
        let sibling = database.deletingLastPathComponent()
        let previous = sibling.appending(path: database.lastPathComponent + ".pre-restore-\(stamp)")
        let hadDatabase = fm.fileExists(atPath: database.path)
        // What the live database holds that a restore must not roll back (I3): read before anything changes.
        var carried: RestoreCarry.Live = hadDatabase ? .unreadable("the database could not be opened") : .none

        // 1.
        if hadDatabase {
            var checkpointProblem: String? = "the database could not be opened"
            do {
                let live = try DatabaseQueue(path: database.path)
                do {
                    // busy = 1: a reader kept the log from being emptied (the call itself does not throw then).
                    let row = try live.writeWithoutTransaction { db in try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
                    let busy: Int = row?[0] ?? 1
                    checkpointProblem = busy == 0 ? nil : "it was busy"
                } catch { checkpointProblem = "\(error)" }
                do { carried = .read(try live.read { db in try RestoreCarry.read(db) }) } catch { carried = .unreadable("\(error)") }
                var service = self
                service.writer = live
                service.sparing = plan.snapshot
                do { preSnapshot = try service.snapshot(reason: .preRestore) } catch {
                    warnings.append("could not take a verified snapshot of the current database (\(error)); the byte copy below is kept")
                }
                try live.close()
            } catch {
                warnings.append("the current database could not be opened (\(error)); the byte copy below is kept")
            }
            // A journal nothing could roll back belongs to the file as it is: it travels with the copy too.
            if checkpointProblem == nil, fm.fileExists(atPath: database.path + "-journal") { checkpointProblem = "its journal is still there" }
            // 2. Without a checkpoint the newest commits may live only in the -wal: it travels with the byte copy.
            do {
                try fm.copyItem(at: database, to: previous)
                chmod(previous.path, 0o600)
                if let checkpointProblem {
                    var kept: [String] = []
                    for suffix in Self.sidecars where fm.fileExists(atPath: database.path + suffix) {
                        try fm.copyItem(atPath: database.path + suffix, toPath: previous.path + suffix)
                        chmod(previous.path + suffix, 0o600)
                        kept.append(previous.lastPathComponent + suffix)
                    }
                    for name in kept { try Self.syncFile(sibling.appending(path: name)) }
                    warnings.append("the current database could not be checkpointed (\(Self.flatText(checkpointProblem))); "
                        + (kept.isEmpty ? "it had no log to keep" : "its log was kept beside the byte copy: \(kept.joined(separator: ", "))"))
                }
                try Self.syncFile(previous)
            } catch { throw RestoreError.failed("could not keep a copy of the current database: \(error)") }
            // The oldest one can be the only copy of the owner's own database while a restore is unfinished.
            if case .read(let c) = carried, c.unfinished == nil { pruneByteCopies() }
        }

        // 3.
        let staging = sibling.appending(path: database.lastPathComponent + ".restoring")
        // A Litestream rebuild (`WALShipping.restoreFile`) already sits at `staging`: it is swapped in as it is.
        let alreadyStaged = plan.snapshot.resolvingSymlinksInPath().path == staging.resolvingSymlinksInPath().path
        do {
            if !alreadyStaged {
                guard Self.removeStaged(staging) else { throw RestoreError.failed("an older \(staging.lastPathComponent) could not be removed") }
                try fm.copyItem(at: plan.snapshot, to: staging)
            }
            chmod(staging.path, 0o600)
        } catch { throw RestoreError.failed("could not stage the snapshot: \(error)") }
        // 3b. The staged copy is brought to this schema and given what must not roll back (I3): the owner's stop, the live
        // database's grant ends and taint marks, the machine-wide lab mark. Done before the rename, so the database at the live
        // path never lacks them; a failure here changes nothing.
        let before: UnfinishedRestore? = if case .read(let c) = carried { c.unfinished } else { nil }
        let record = UnfinishedRestore(plan, rebuilt: alreadyStaged, withFiles: withFiles, over: before)
        /// Files the restore before this one left half back, and this one does not put back.
        let filesOwed = !withFiles && record.files != nil
        let telling: RestoreTelling
        do {
            // Git's captured output for the restore's listing (Ruling 22) goes under the data home's `tmp`; without it, nothing
            // is listed (the restore epoch then fails closed).
            let gitTemp = home.appending(path: "tmp", directoryHint: .isDirectory)
            let gitTempRoot: URL? = (try? BrahmaPaths.ensurePrivateDirectory(gitTemp)) != nil ? gitTemp : nil
            let carriedForward = try Self.carryForward(carried, into: staging, snapshot: plan.snapshot.lastPathComponent, now: now(),
                                                       gitTempRoot: gitTempRoot, redact: redactor?.redact, redactorSkipped: redactor?.skipped ?? [],
                                                       unfinished: record)
            telling = carriedForward.telling
            warnings += carriedForward.notes
            purgedFiles = carriedForward.files
            let problems = integrityCheck(staging)
            guard problems == ["ok"] else {
                throw RestoreError.failed("it failed its integrity check: \(Self.flatText(problems.prefix(2).joined(separator: "; ")))")
            }
            Self.removeSidecars(of: staging)
            try Self.syncFile(staging)
        } catch {
            if !alreadyStaged { Self.removeStaged(staging) }
            throw RestoreError.failed("could not prepare the snapshot (\(error)); nothing was changed")
        }

        // 4. and 5. The old log is empty after the checkpoint (or kept beside the byte copy); removing it first means the
        // renamed file never meets a stale one. The copies and the staged file are on the disk by now, with their names, so a power
        // loss from here on finds either database (the old one without a log that could not be emptied: that is with the copy).
        guard Self.syncDirectory(sibling) else {
            if !alreadyStaged { Self.removeStaged(staging) }
            throw RestoreError.failed("could not write the copies through to the disk; nothing was changed")
        }
        try openersCheck()
        restoreFault(.beforeSwap)
        guard Self.removeSidecars(of: database) else {
            if !alreadyStaged { Self.removeStaged(staging) }
            throw RestoreError.failed("the old database's log could not be removed; the database was not replaced")
        }
        guard rename(staging.path, database.path) == 0 else {
            let code = errno
            Self.removeStaged(staging)
            throw RestoreError.failed("could not put the snapshot in place (errno \(code))")
        }
        Self.removeSidecars(of: database)
        Self.syncDirectory(sibling)
        restoreFault(.swapped)
        /// From here on the database is the restored one: an error says what stands, and where the one before is.
        func unfinished(_ message: String) -> RestoreError {
            .failed(message + (hadDatabase ? "; the previous database is kept at \(previous.path)" : "") + ". " + record.sentence)
        }

        let queue: DatabaseQueue
        do { queue = try DatabaseQueue(path: database.path) } catch {
            throw unfinished("restored, but the database could not be opened: \(error)")
        }
        defer { try? queue.close() }

        // 8 (fix round 1, I-2: before the record, so the note states what happened). The files: the database is already where it
        // should be. B6 NB-1: a failure here is recorded, not thrown: the purged files' removal (step 9), the restore record (step 6)
        // and the index rebuild (step 7) still run and the note carries the failure; the restore fails only after them.
        let purgedFilesPaths = BrahmaPaths(home: home, workspaces: workspaces ?? home)
        var filesRestored = 0, filesPreRestore: URL?, filesSnapshot: HomeSnapshotInfo?, filesRefused: [String] = []
        var filesFailure: String?
        if withFiles, let homeSnapshot = plan.homeSnapshot {
            do {
                let result = try homeRestore(homeSnapshot, lockPaths, now())
                filesRestored = result.restored
                filesPreRestore = result.movedAway > 0 || result.restored > 0 ? result.preRestore : nil
                filesSnapshot = homeSnapshot
                filesRefused = result.refused
            } catch {
                let failure = "the database was restored, but the files could not be put back (\(Self.flatText("\(error)"))); "
                    + "run 'brahma restore' again with --with-files, or copy them from \(homeSnapshot.url.path)"
                warnings.append(failure)
                filesFailure = failure
            }
        }
        // 9. Ruling FW-29b follow-up (a): the files of every purge the carry redid go too (whether or not files were put back: a
        // missing file is no error), before the owner can resume; what happened is in the note (fix round 1, I-2). (The content
        // vault refuses a home used as the workspaces folder, so the real root is needed; without one the removal fails closed and
        // the note names every file.)
        let removal = RestoreCarry.removePurgedFiles(purgedFiles, paths: purgedFilesPaths)
        warnings += removal
        /// The put-back's failure, with the removal's outcome, joined to a later step's failure (B6 NB-1): the owner is told both.
        func failing(_ message: String) -> RestoreError {
            guard let filesFailure else { return unfinished(message) }
            return unfinished(filesFailure + (removal.isEmpty ? "" : "; " + removal.joined(separator: "; ")) + "; also " + message)
        }

        // 6. The nonce lives in the database the engine reads; the marker only points at it.
        do {
            let recordedAt = now()
            let nonce = try queue.write { db in
                try Self.recordRestoreEvent(db, snapshot: plan.snapshot.lastPathComponent, now: recordedAt, notes: warnings)
            }
            do {
                try RestoreMarker.write(nonce: nonce, to: Self.restoreMarker(home: home))
            } catch {
                // No marker will ever name this nonce: a live one would let anyone who reads it from the database roll `main` back
                // without an alert. Use it up.
                try? queue.write { db in
                    try db.execute(sql: "UPDATE restoreEvent SET consumedAt = ? WHERE nonce = ? AND consumedAt IS NULL",
                                   arguments: [recordedAt, nonce])
                }
                throw error
            }
        } catch {
            throw failing("restored, but the restore could not be recorded (\(error)); repositories are not re-adopted: "
                + "review each company's main and accept it: brahma main accept while main stands where you want it, or the command in the notice "
                + "\"main restored\" if Brahma has already put main back")
        }

        // 7.
        do {
            try queue.writeWithoutTransaction { db in try searchRebuild(db) }
        } catch {
            throw failing("restored, but the search index could not be rebuilt: \(error)")
        }
        if let filesFailure {
            throw unfinished(filesFailure + (removal.isEmpty ? "" : "; " + removal.joined(separator: "; ")))
        }
        // 10. Everything is done and on the disk: only now the stop and the alerts say so.
        guard Self.syncDirectory(sibling) else { throw unfinished("restored, but it could not be written through to the disk") }
        restoreFault(.beforeLast)
        if !filesOwed {
            do { try queue.write { db in try telling.finish(db) } } catch {
                throw unfinished("restored, but the note that the restore has not finished could not be replaced (\(error))")
            }
        }
        var outcome = RestoreOutcome(previousCopy: hadDatabase ? previous : nil, preRestoreSnapshot: preSnapshot, warnings: warnings)
        outcome.filesRestored = filesRestored
        outcome.filesPreRestore = filesPreRestore
        outcome.filesSnapshot = filesSnapshot
        outcome.filesRefused = filesRefused
        outcome.unfinished = filesOwed ? telling.unfinished : nil
        return outcome
    }

    /// Ruling FW-29b follow-up (b), fix round 1 (I-4): the redactor a restore scrubs purged names' redacted spellings with, and the
    /// secrets it could not load (by name and company, never a value), which the restore note names.
    public struct PurgeRedactor {
        public let redact: (String) throws -> String
        public let skipped: [String]
    }

    /// Ruling FW-29b follow-up (b): a redactor over every stored secret of the data home at `database` (names from its `secret`
    /// table, values from `vault`, read without prompting), as a closure the restore scrubs purged names' redacted spellings with.
    /// Nil when the database or its table can't be read, or no secret's value could; a value that could not be read is left out
    /// (its spelling stays a residual the restore does not name per secret). The database is closed again before this returns.
    public static func purgeRedactor(database: URL, vault: (any SecretVault)?) -> PurgeRedactor? {
        guard let vault, FileManager.default.fileExists(atPath: database.path) else { return nil }
        var metas: [(companyId: String, company: String, name: String, protectShort: Bool)] = []
        do {
            let queue = try DatabaseQueue(path: database.path)
            defer { try? queue.close() }
            metas = try queue.read { db in
                guard try db.tableExists("secret") else { return [] }
                let flag = try db.columns(in: "secret").contains { $0.name == "protectShort" } ? "s.protectShort" : "0"
                return try Row.fetchAll(db, sql: """
                    SELECT s.companyId AS companyId, COALESCE(c.name, s.companyId) AS company, s.name AS name, \(flag) AS protectShort
                    FROM secret s LEFT JOIN company c ON c.id = s.companyId ORDER BY s.companyId, s.name
                    """).map { ($0["companyId"], $0["company"], $0["name"], $0["protectShort"] as Bool? ?? false) }
            }
        } catch { return nil }
        let quiet = vault.nonInteractive()
        var values: [(name: String, value: String)] = []
        var short = Set<String>()
        var skipped: [String] = []
        for meta in metas {
            if let value = try? quiet.value(companyId: meta.companyId, name: meta.name) {
                values.append((meta.name, value))
                // Fix round 1 (I-4): a protected short value is redacted as a whole token here as everywhere.
                if meta.protectShort, value.count < Redactor.minLength { short.insert(value) }
            } else {
                skipped.append("\(meta.name) (\(Store.flat(meta.company, max: 60)))")
            }
        }
        Redactor.protectShortValues(short)
        let redactor = Redactor()
        redactor.update(values, version: "restore")
        return PurgeRedactor(redact: { redactor.apply($0) }, skipped: skipped)
    }

    /// Migrates the staged snapshot and writes `RestoreCarry.apply` into it in one transaction, then empties its log and closes
    /// it, so the file renamed into place holds everything. Returns the notes for the owner.
    static func carryForward(_ live: RestoreCarry.Live, into staged: URL, snapshot: String, now: Date, gitTempRoot: URL? = nil,
                             redact: ((String) throws -> String)? = nil, redactorSkipped: [String] = [], unfinished: UnfinishedRestore? = nil)
        throws -> (notes: [String], files: [RestoreCarry.PurgedFiles], telling: RestoreTelling) {
        let queue = try DatabaseQueue(path: staged.path)
        var closed = false
        defer { if !closed { try? queue.close() } }
        try Migrations.migrator().migrate(queue)
        let notes = try queue.write { db in
            let notes = try RestoreCarry.apply(live, to: db, snapshot: snapshot, now: now, gitTempRoot: gitTempRoot, redact: redact,
                                               redactorSkipped: redactorSkipped, unfinished: unfinished)
            // Plan P (POL-1 review): the database is about to be replaced, so its change counters may go back; a new epoch,
            // in the file renamed into place, makes every reader reload everything whatever a later step does.
            try ChangeTopics.rotateEpoch(db)
            return notes
        }
        let row = try queue.writeWithoutTransaction { db in try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
        let busy: Int = row?[0] ?? 0
        guard busy == 0 else { throw RestoreError.failed("the staged snapshot's log could not be emptied") }
        try queue.close()
        closed = true
        removeSidecars(of: staged)
        return notes
    }

    /// What SQLite keeps beside a database file. One that belongs to another file of the same name is read into it.
    static let sidecars = ["-wal", "-shm", "-journal"]
    /// Removes what is beside a database. Returns whether nothing is left of it.
    @discardableResult static func removeSidecars(of url: URL) -> Bool { remove(url, sidecars) }
    /// Removes a staged database, or an old byte copy, and what is beside it. Returns whether nothing is left under those names.
    @discardableResult static func removeStaged(_ url: URL) -> Bool { remove(url, [""] + sidecars) }
    private static func remove(_ url: URL, _ suffixes: [String]) -> Bool {
        let fm = FileManager.default
        for suffix in suffixes { try? fm.removeItem(atPath: url.path + suffix) }
        return suffixes.allSatisfy { !fm.fileExists(atPath: url.path + $0) }
    }

    /// Records a restore in the (restored) database: one `restoreEvent` row with a fresh nonce, the `notes` (warnings, logged as
    /// activity when the engine takes the restore up) and, per company, the `mainCommit` this database recorded. Any earlier
    /// restore that was never taken up is marked consumed: only the newest restore can re-adopt. Returns the nonce.
    static func recordRestoreEvent(_ db: Database, snapshot: String, now: Date, notes: [String] = []) throws -> String {
        try Migrations.createRestoreTables(db)
        try db.execute(sql: "UPDATE restoreEvent SET consumedAt = ? WHERE consumedAt IS NULL", arguments: [now])
        let nonce = RestoreMarker.makeNonce()
        try db.execute(sql: "INSERT INTO restoreEvent (nonce, snapshot, restoredAt, notes) VALUES (?, ?, ?, ?)",
                       arguments: [nonce, snapshot, now, notes.joined(separator: "\n")])
        let recorded = try db.columns(in: "company").contains { $0.name == "mainCommit" } ? "mainCommit" : "NULL"
        try db.execute(sql: "INSERT INTO restoreMain (nonce, companyId, mainCommit) SELECT ?, id, \(recorded) FROM company",
                       arguments: [nonce])
        // Plan P (POL-1): the database was replaced, so its change counters may have gone back; a new epoch makes every reader
        // (the service's change feed, the app) reload everything. `carryForward` already gave the renamed file one; this
        // second one (harmless) covers a record written without it.
        if try db.tableExists("changeEpoch") { try ChangeTopics.rotateEpoch(db) }
        return nonce
    }

    private static func flatText(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(200))
    }

    /// Whether the files of a restore that has not finished are still to be put back, and `plan` can do it: for a caller that has no
    /// option for it (the app). False when the database can't be read; the restore itself then says that what it held is unknown.
    package func owesFiles(_ plan: RestorePlan) -> Bool {
        guard plan.homeSnapshot != nil else { return false }
        do { return try Self.openForReading(database).read { db in try Store.engineStopped(db) }?.unfinishedRestore?.files != nil } catch { return false }
    }

    private func pruneByteCopies() {
        let prefix = database.lastPathComponent + ".pre-restore-"
        let dir = database.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let copies = names.filter { PathBytes.hasPrefix($0, prefix) && !Self.sidecars.contains(where: $0.hasSuffix) }.sorted()
        for old in copies.dropLast(Self.keep[.preRestore] ?? 5) {
            Self.removeStaged(dir.appending(path: old))
        }
    }

    @discardableResult static func syncDirectory(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flush(fd)
    }

    /// Rebuilds every FTS5 table from its content, then (with `check`) runs FTS5's own integrity check on each.
    /// `VACUUM` and `VACUUM INTO` may renumber the implicit rowids of tables with a TEXT primary key (`message`), which would
    /// desynchronize a `content_rowid='rowid'` index.
    static func rebuildSearchIndexes(_ db: Database, check: Bool) throws {
        let names = try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND lower(sql) LIKE 'create virtual table%using fts5%'
            """)
        for name in names {
            let quoted = "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            try db.execute(sql: "INSERT INTO \(quoted)(\(quoted)) VALUES('rebuild')")
            if check { try db.execute(sql: "INSERT INTO \(quoted)(\(quoted)) VALUES('integrity-check')") }
        }
    }
}
