import Foundation
#if canImport(Darwin)
import Darwin
#endif
import BrahmaCore
import BrahmaEngineClient

/// Why the installer refused or failed (engine-composed text).
public enum ServiceInstallerError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalid(String)
    case notInstalled(label: String)

    public var description: String {
        switch self {
        case .invalid(let why): why
        case .notInstalled(let label): "the engine's login service (\(label)) is not installed; run 'brahma engine install'"
        }
    }
}

/// What `ensureCurrent` found (ruling 9).
public enum EnsureOutcome: Equatable, Sendable {
    /// The plist names this program.
    case current
    /// The program the plist named was missing, so the plist now names this one (and the job was loaded again).
    case rewrote
    /// The plist names another program that exists (another build), or one that is gone (or the plist does not read) while its
    /// service still has work (or may) that the rewrite would interrupt: only the owner may re-point it (Settings › Engine,
    /// the boot's choice). `recorded`: the program the plist names; of one that does not read, the program its service runs,
    /// else the plist itself.
    case needsOwner(recorded: URL)
    /// No plist: nothing to keep current (the first install is the owner's: the app's first launch, `brahma engine install`).
    case notInstalled
}

/// The live service held for a rewrite of its plist: what it still runs, and how to let it go on.
public struct HeldService: Sendable {
    let running: RunningWork
    let release: @Sendable () -> Void

    init(running: RunningWork, release: @escaping @Sendable () -> Void = {}) {
        self.running = running
        self.release = release
    }
}

/// How `start` got the service going.
public enum StartOutcome: Equatable, Sendable {
    /// launchd started (or restarted) the job.
    case launchd
    /// launchd could not run it (the owner disabled it in Login Items): this unmanaged process runs it instead.
    case unmanaged(pid: Int32)
}

/// What `kill` did (ruling 16).
public enum KillOutcome: Equatable, Sendable {
    /// No live service: `service.lock` names nobody, or a process that is not the service; nothing was signalled.
    case refused(String)
    /// The service at `pid` was sent SIGKILL.
    case killed(pid: Int32)
}

/// The engine service's LaunchAgent for one data home (Plan R Task 17, spec §6.4.2): the plist (0644, written by atomic
/// rename relative to its directory's descriptor), and launchd through `Launchctl`. Tests give it a scratch `launchAgents`
/// directory and a fake `Launchctl`, so no test touches launchd.
///
/// **Where the plist lives is the autostart switch (RQ2; SVC-7 review fix 1).** `KeepAlive {SuccessfulExit false}` implies
/// `RunAtLoad` (launchd.plist(5): the job must run once before an exit status exists), so `RunAtLoad false` cannot keep the
/// job from starting at login. With autostart on the plist is in the owner's `LaunchAgents` (launchd loads it at every login);
/// with autostart off it is parked in `parkedAgents` (Brahma's own directory beside it, which launchd never reads at login)
/// and bootstrapped from there only when the service is started (`start`, the app). Exactly one of the two exists.
public struct ServiceInstaller: Sendable {
    public let paths: BrahmaPaths
    public let launchAgents: URL
    /// Where the plist is kept while autostart is off. For the default data home `~/Library/Application Support/Brahma/
    /// LaunchAgents` beside the owner's `LaunchAgents` (derived from `launchAgents`); for any other home its own
    /// `<home>/LaunchAgents-parked` (SVC-7 review m3: a scratch or second home never writes into the owner's Library).
    public let parkedAgents: URL
    public let launchctl: any Launchctl
    /// The installer's environment: what the plist's allowlist is taken from (ruling 6).
    public let environment: [String: String]
    /// False for a shell that runs the service without launchd (the unmanaged switch, `UnmanagedLauncher.noLaunchd`): then
    /// nothing here reads `launchAgents` or asks `launchctl`; status is `.unmanaged` and the LaunchAgent calls are refused.
    public let managed: Bool
    let defaultHome: URL
    let isExecutable: @Sendable (String) -> Bool
    let launchUnmanaged: @Sendable (URL, BrahmaPaths, [String: String]) throws -> Int32
    /// Waits (at most the given time) until no live service holds `service.lock`; true when it is gone (SVC-7 review fix 2).
    let waitUntilGone: @Sendable (BrahmaPaths, Duration) -> Bool
    /// The pid of the live engine service for the home, or nil (`ServiceLockRecord.live`).
    let liveService: @Sendable (BrahmaPaths) -> Int32?
    /// Asks the live service to stop (`Shutdown(now)` with the owner key); SVC-7 review m1.
    let stopService: @Sendable (BrahmaPaths) throws -> Void
    /// The executable a pid runs (`proc_pidpath`; tests hand one in).
    let programOf: @Sendable (Int32) -> String?
    /// Holds the live service and says what it runs (`EngineDrain.hold`): a rewrite of the plist never interrupts it on its own.
    let holdService: @Sendable (BrahmaPaths) -> HeldService
    /// How long an unload waits for launchd to let the job go and for the service to exit: launchd's `ExitTimeOut` (30 s,
    /// past the service's 15 s stop bound) and a margin.
    public static let settleBound: Duration = .seconds(LaunchAgentPlist.exitTimeOut + 15)

    public init(paths: BrahmaPaths, launchAgents: URL = ServiceInstaller.userLaunchAgents, parkedAgents: URL? = nil,
                launchctl: any Launchctl = SystemLaunchctl(),
                environment: [String: String] = ProcessInfo.processInfo.environment, managed: Bool = true,
                defaultHome: URL = LaunchAgentPlist.defaultHome,
                isExecutable: @escaping @Sendable (String) -> Bool = { access($0, X_OK) == 0 },
                launchUnmanaged: @escaping @Sendable (URL, BrahmaPaths, [String: String]) throws -> Int32 = {
                    try UnmanagedLauncher.spawn(program: $0, paths: $1, environment: $2)
                },
                waitUntilGone: @escaping @Sendable (BrahmaPaths, Duration) -> Bool = ServiceInstaller.waitUntilGone,
                liveService: @escaping @Sendable (BrahmaPaths) -> Int32? = ServiceInstaller.livePid,
                stopService: (@Sendable (BrahmaPaths) throws -> Void)? = nil,
                programOf: @escaping @Sendable (Int32) -> String? = ServiceInstaller.programPath,
                role: ClientRole = .cli, holdService: (@Sendable (BrahmaPaths) -> HeldService)? = nil) {
        self.paths = paths
        self.launchAgents = launchAgents
        self.parkedAgents = parkedAgents ?? (LaunchAgentPlist.isDefault(home: LaunchAgentPlist.canonicalHome(paths.home), defaultHome: defaultHome)
            ? Self.parked(beside: launchAgents) : Self.parked(home: paths.home))
        self.liveService = liveService
        // `role`: who asks the live service (`.app` from the app).
        self.stopService = stopService ?? { try EngineDrain(paths: $0, role: role).stopNow() }
        self.programOf = programOf
        self.holdService = holdService ?? { paths in
            let drain = EngineDrain(paths: paths, role: role)
            return HeldService(running: drain.hold(), release: { drain.release() })
        }
        self.waitUntilGone = waitUntilGone
        self.launchctl = launchctl
        self.environment = environment
        self.managed = managed
        self.defaultHome = defaultHome
        self.isExecutable = isExecutable
        self.launchUnmanaged = launchUnmanaged
    }

    /// `~/Library/LaunchAgents` of the user running this process (from the user database, never `HOME`).
    public static var userLaunchAgents: URL {
        let home: String
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { home = String(cString: dir) } else { home = NSHomeDirectory() }
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    }

    /// `<Library>/Application Support/Brahma/LaunchAgents` for `<Library>/LaunchAgents`.
    static func parked(beside launchAgents: URL) -> URL {
        launchAgents.deletingLastPathComponent().appending(path: "Application Support/Brahma/LaunchAgents", directoryHint: .isDirectory)
    }

    /// The pid of the home's live engine service (`ServiceLockRecord.live`), or nil.
    @Sendable public static func livePid(paths: BrahmaPaths) -> Int32? { ServiceLockRecord.live(paths)?.pid }

    /// `<home>/LaunchAgents-parked`: a non-default home's own parking place.
    static func parked(home: URL) -> URL { home.appending(path: "LaunchAgents-parked", directoryHint: .isDirectory) }

    /// The executable `pid` runs (`proc_pidpath`), or nil.
    @Sendable public static func programPath(of pid: Int32) -> String? { executablePath(of: pid) }

    public var label: String { LaunchAgentPlist.label(paths: paths, defaultHome: defaultHome) }
    public var plistName: String { "\(label).plist" }
    /// The plist in the owner's `LaunchAgents` (autostart on).
    public var plist: URL { launchAgents.appending(path: plistName) }
    /// The plist parked in Brahma's own directory (autostart off).
    public var parkedPlist: URL { parkedAgents.appending(path: plistName) }
    /// Where the plist belongs under the owner's autostart choice.
    public var activePlist: URL { autostart ? plist : parkedPlist }
    /// The plist that exists (the active location first), or nil.
    public var installedPlist: URL? {
        guard managed else { return nil }
        let other = autostart ? parkedPlist : plist
        return [activePlist, other].first { Self.exists($0) }
    }

    /// The `<home>/engine-autostart` file: `off` turns RQ2's start at login off; anything else (or none) is on.
    static let autostartName = "engine-autostart"

    // MARK: Install

    /// Writes the plist for `program` (pinning claude's absolute path, ruling 23) and loads it (a loaded job runs at once:
    /// `KeepAlive` implies `RunAtLoad`). A loaded job is unloaded first and the service waited for (`replace`). A bootstrap
    /// the owner's Login Items setting refuses is `.disabledByUser`; a service stopped for it runs again, unmanaged.
    @discardableResult
    public func install(program: URL) throws -> InstallerStatus {
        try requireManaged()
        return try replace(program: program)
    }

    /// Unloads the job (when loaded; the service waited for) and removes the plist, wherever it is.
    public func uninstall() throws {
        try requireManaged()
        if launchctl.isLoaded(label: label) { try unload() }
        for url in [plist, parkedPlist] where Self.exists(url) {
            try EngineFiles.removeNoFollow(url, under: url.deletingLastPathComponent())
        }
    }

    /// Whether launchd has the job loaded: then an uninstall stops its service.
    public var isLoaded: Bool { managed && launchctl.isLoaded(label: label) }

    /// Not installed (no plist), disabled by the owner, loaded, or installed but not loaded.
    public func status() -> InstallerStatus {
        guard managed else { return .unmanaged }
        guard let installed = installedPlist else { return .notInstalled }
        if launchctl.isDisabled(label: label, plist: installed) { return .disabledByUser }
        return launchctl.isLoaded(label: label) ? .loaded : .installed
    }

    /// Ruling 9: the plist is rewritten on its own only when the program it records is missing (or it does not read); a
    /// different program that exists is the owner's call. Nor is it rewritten on its own under running work (fix-check: the
    /// rewrite stops the service): the service is held while it is asked what runs, so nothing starts in between, and one
    /// with work (or that does not say) is let go on, and the owner chooses.
    public func ensureCurrent(program: URL) throws -> EnsureOutcome {
        try requireManaged()
        let recorded = recordedProgram()
        if let recorded {
            if PathBytes.equal(recorded.standardizedFileURL.path.lowercased(), program.standardizedFileURL.path.lowercased()) {
                return .current
            }
            guard !isExecutable(recorded.path) else { return .needsOwner(recorded: recorded) }
        }
        guard let installed = installedPlist else { return .notInstalled }
        let held = holdService(paths)
        guard !held.running.mayRun else {
            held.release()
            let serving = liveService(paths).flatMap(programOf).map { URL(fileURLWithPath: $0) }
            return .needsOwner(recorded: recorded ?? serving ?? installed)
        }
        do { _ = try replace(program: program) } catch {
            held.release()
            throw error
        }
        return .rewrote
    }

    /// The plist replaced by one for `program`, over a running service (SVC-7 review fix 2):
    /// 1. a loaded job is unloaded and the service waited for (`unload`); a failure here throws with nothing written, the job
    ///    loaded again;
    /// 2. the new plist is written to the active location (the other one removed);
    /// 3. it is loaded; when the owner's Login Items setting refuses that and a service was stopped, `program` runs unmanaged.
    /// A failure at 2 or 3 puts the old plist back where it was and loads it again (when it was loaded), so no error leaves a
    /// rewritten plist with the job unloaded. Fix-check: `restore` brings back what the replace stopped: an unmanaged service
    /// is started again, and so is a loaded job's service when launchd does not take the old plist back. The stop is this
    /// switch's, not the owner's: the mark the service leaves as it stops (`OwnerStopMarker`) is removed.
    func replace(program: URL) throws -> InstallerStatus {
        // Before anything is stopped: a program that will be refused leaves the running service alone.
        try check(program: program)
        let previous = installedPlist.flatMap { url in
            EngineFiles.readNoFollow(url, under: url.deletingLastPathComponent(), limit: 256 * 1024).map { (url: url, data: $0) }
        }
        let wasLoaded = launchctl.isLoaded(label: label)
        let live = liveService(paths)
        // The program the live service runs (its executable, else `program`), so a failed replace can start it again.
        let stopped = live.map { pid in programOf(pid).flatMap { isExecutable($0) ? URL(fileURLWithPath: $0) : nil } ?? program }
        do {
            // Whether or not the stop went through: a service that stops late must not read as the owner's stop either.
            defer { if live != nil { clearOwnerStop() } }
            if wasLoaded { try unload() } else if let live { try stopUnmanaged(pid: live) }
        }
        do {
            try write(program: program)
            let status = try load()
            if status == .disabledByUser, stopped != nil { _ = try launchUnmanaged(program, paths, pinnedEnvironment()) }
            return status
        } catch {
            restore(previous, load: wasLoaded, relaunch: stopped)
            throw error
        }
    }

    private func clearOwnerStop() {
        do { try OwnerStopMarker.clear(paths) } catch {
            FileHandle.standardError.write(Data("brahma: the mark of the engine's stop was left: \(TerminalText.sanitize("\(error)"))\n".utf8))
        }
    }

    /// SVC-7 review m1: no job is loaded but a service runs (an unmanaged one, the app's or `brahma engine start`'s): it is
    /// asked to stop and waited for (`service.lock` free), so the job launchd starts next does not exit `busy` beside it.
    func stopUnmanaged(pid: Int32) throws {
        do { try stopService(paths) } catch {
            throw ServiceInstallerError.invalid("the running engine service (pid \(pid)) did not take the stop: \(error); stop it ('brahma engine stop') and try again")
        }
        guard waitUntilGone(paths, Self.settleBound) else {
            throw ServiceInstallerError.invalid("the running engine service (pid \(pid)) was asked to stop and is still stopping after "
                                                + "\(Self.settleBound.components.seconds) s; its login service was not changed; try again, or 'brahma engine kill'")
        }
    }

    /// The old plist back in its place (the new one removed), loaded again when it was loaded (a job the replace loaded is
    /// unloaded and its service waited for first, or launchd would refuse the load and the old service exit `busy`); then, when
    /// launchd has no job loaded, `relaunch` (the program of the service the replace stopped, nil when none ran) started again
    /// unmanaged. Best effort: the error being thrown is the caller's.
    func restore(_ previous: (url: URL, data: Data)?, load: Bool, relaunch: URL?) {
        func say(_ problem: String, _ error: any Error) {
            FileHandle.standardError.write(Data("brahma: \(problem): \(TerminalText.sanitize("\(error)"))\n".utf8))
        }
        do { if launchctl.isLoaded(label: label) { try bootoutAndWait() } } catch {
            say("the login service that was just loaded did not go", error)   // the old plist goes back all the same
        }
        if relaunch != nil { clearOwnerStop() }
        do {
            for url in [plist, parkedPlist] where Self.exists(url) && url != previous?.url {
                try EngineFiles.removeNoFollow(url, under: url.deletingLastPathComponent())
            }
            if let previous {
                let dir = try EngineFiles.openAnchored(previous.url.deletingLastPathComponent())
                try EngineFiles.replaceFile(in: dir, relative: plistName, data: previous.data, mode: 0o644)
                if load { try launchctl.bootstrap(plist: previous.url) }
            }
        } catch {
            say("the engine's login service could not be put back", error)
        }
        guard let relaunch, !launchctl.isLoaded(label: label) else { return }
        do { _ = try launchUnmanaged(relaunch, paths, pinnedEnvironment()) } catch {
            say("the engine service that was stopped could not be started again", error)
        }
    }

    /// The job unloaded and the service gone (`bootoutAndWait`), or, when that fails, the job loaded again from the plist that
    /// is there (nothing was written yet), and an error that says what state the job is in.
    func unload() throws {
        do { try bootoutAndWait() } catch {
            let state: String
            if launchctl.isLoaded(label: label) {
                state = "\(label) is still loaded, its file unchanged"
            } else if let installed = installedPlist {
                do {
                    try launchctl.bootstrap(plist: installed)
                    state = "\(label) was loaded again, its file unchanged"
                } catch let again {
                    state = "\(label) is now unloaded, its file unchanged, and could not be loaded again (\(again)); 'brahma engine start' loads it"
                }
            } else {
                state = "\(label) is now unloaded and has no file; 'brahma engine install' installs it"
            }
            throw ServiceInstallerError.invalid("\(error); \(state)")
        }
    }

    /// `bootout` (its "Operation now in progress", status 36, is launchd still stopping the job: waited for like a success),
    /// then until launchd no longer lists the job and no live service holds `service.lock` (SVC-7 review fix 2), each at most
    /// `settleBound`. Throws when either does not happen in time.
    func bootoutAndWait() throws {
        do { try launchctl.bootout(label: label) } catch let error as LaunchctlError {
            guard error.status == Self.bootoutInProgress else { throw error }   // still stopping: waited for below
        }
        guard Self.poll(limit: Self.settleBound, { !launchctl.isLoaded(label: label) }) else {
            throw ServiceInstallerError.invalid("launchd did not unload \(label) within \(Self.settleBound.components.seconds) s")
        }
        guard waitUntilGone(paths, Self.settleBound) else {
            let pid = ServiceLockRecord.read(paths).map { " (pid \($0.pid))" } ?? ""
            throw ServiceInstallerError.invalid("the engine service\(pid) did not stop within \(Self.settleBound.components.seconds) s "
                                                + "after its login service was unloaded")
        }
    }

    /// `launchctl bootout`'s "36: Operation now in progress": the job is still being stopped.
    static let bootoutInProgress: Int32 = 36

    /// Polls `done` every 100 ms of awake time until it holds or `limit` passes.
    static func poll(limit: Duration, _ done: () -> Bool) -> Bool {
        let deadline = AwakeTime.uptime() + Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        while !done() {
            if AwakeTime.uptime() >= deadline { return false }
            usleep(100_000)
        }
        return true
    }

    /// The default `waitUntilGone`: no live service in `service.lock` (`ServiceLockRecord.live`), polled.
    public static let waitUntilGone: @Sendable (BrahmaPaths, Duration) -> Bool = { paths, limit in
        poll(limit: limit) { ServiceLockRecord.live(paths) == nil }
    }

    // MARK: Start, stop

    /// The app's start (Plan R Task 19, ruling 9): as `start`, and when no LaunchAgent is installed, an unmanaged run of
    /// `program` (the app never installs one on its own; Settings › Engine does, when the owner asks).
    public func launch(program: URL) throws -> StartOutcome {
        guard status() == .notInstalled else { return try start(program: program) }
        return .unmanaged(pid: try launchUnmanaged(program, paths, pinnedEnvironment()))
    }

    /// Starts the service: launchd's job when it is loaded (`kickstart`, `-k` when `restart`) or installed (`bootstrap`, then
    /// `kickstart`: SVC-7 review fix 1, so a job launchd loaded but did not run is started too); when the owner disabled it,
    /// an unmanaged run of `program` (`UnmanagedLauncher`). Not installed: refused.
    public func start(program: URL, restart: Bool = false) throws -> StartOutcome {
        switch status() {
        case .notInstalled: throw ServiceInstallerError.notInstalled(label: label)
        case .disabledByUser, .unmanaged: return .unmanaged(pid: try launchUnmanaged(program, paths, pinnedEnvironment()))
        case .loaded:
            try launchctl.kickstart(label: label, kill: restart)
            return .launchd
        case .installed:
            guard try load() != .disabledByUser else { return .unmanaged(pid: try launchUnmanaged(program, paths, pinnedEnvironment())) }
            try launchctl.kickstart(label: label, kill: false)
            return .launchd
        }
    }

    /// Asks launchd to SIGTERM the loaded job (a service that did not answer its socket): a SIGTERMed service stops
    /// gracefully and exits 0, so launchd does not start it again (ruling 17). Refused unless the job is loaded here.
    public func terminate() throws {
        try requireManaged()
        guard status() == .loaded else { throw ServiceInstallerError.notInstalled(label: label) }
        try launchctl.kill(label: label, signal: SIGTERM)
    }

    // MARK: Autostart (RQ2)

    /// Whether the job starts at login (RQ2: on unless the owner turned it off).
    public var autostart: Bool {
        guard let data = EngineFiles.readNoFollow(paths.home.appending(path: Self.autostartName), under: paths.home, limit: 64) else {
            return true
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) != "off"
    }

    /// Records the owner's choice and moves the plist to where it belongs (SVC-7 review fix 1): into the owner's
    /// `LaunchAgents` (on: launchd loads it at the next login) or out of it into `parkedAgents` (off: launchd never loads it
    /// at login; `start` bootstraps it from there). Nothing is loaded, unloaded or started now.
    public func setAutostart(_ on: Bool) throws {
        try requireManaged()
        let recorded = recordedProgram()
        // Before anything is saved: a program `write` would refuse must not leave the choice and the plist apart.
        if let recorded { try check(program: recorded) }
        let home = try EngineFiles.openAnchored(paths.home)
        try EngineFiles.replaceFile(in: home, relative: Self.autostartName, data: Data((on ? "on\n" : "off\n").utf8), mode: 0o600)
        if let recorded { try write(program: recorded) }
    }

    // MARK: Kill (ruling 16)

    /// SIGTERMs the service itself (its graceful stop), checked as `kill` checks it: for a service that launchd did not start
    /// and that takes no request, because no owner proof can be checked now.
    package func terminateService() -> KillOutcome { signalService(SIGTERM, isService: ServiceInstaller.isServiceExecutable) { Darwin.kill($0, $1) } }

    private func signalService(_ signal: Int32, isService: (String) -> Bool, send: (Int32, Int32) -> Int32) -> KillOutcome {
        guard let record = ServiceLockRecord.read(paths) else { return .refused("no engine service is recorded in \(paths.serviceLock.path)") }
        guard ServiceLockRecord.live(paths) == record else {
            return .refused("\(paths.serviceLock.lastPathComponent) names pid \(record.pid), which is not the running engine service "
                            + "(the lock is not held, or the pid was reused); nothing was signalled")
        }
        guard let executable = Self.executablePath(of: record.pid), isService(executable) else {
            return .refused("pid \(record.pid) is not a brahma engine service; nothing was signalled")
        }
        guard record.pid != getpid() else { return .refused("pid \(record.pid) is this process; nothing was signalled") }
        guard send(record.pid, signal) == 0 else {
            return .refused("pid \(record.pid) could not be signalled (\(String(cString: strerror(errno))))")
        }
        return .killed(pid: record.pid)
    }

    /// SIGKILLs the service only after checking that `service.lock` is held, that the pid it records started exactly when
    /// it says, and that the pid runs `brahma` (`proc_pidpath`); then unloads the job (when this home's plist is loaded), so
    /// launchd does not start it again. The engine's recorded process groups are the caller's (`EmergencyStop`). Nothing is
    /// signalled and launchd is never asked when the check fails.
    public func kill(isService: (String) -> Bool = ServiceInstaller.isServiceExecutable,
                     signal: (Int32, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> KillOutcome {
        let pid: Int32
        switch signalService(SIGKILL, isService: isService, send: signal) {
        case .refused(let why): return .refused(why)
        case .killed(let signalled): pid = signalled
        }
        if managed, hasPlist, launchctl.isLoaded(label: label) {
            do { try launchctl.bootout(label: label) } catch {
                FileHandle.standardError.write(Data("brahma: \(TerminalText.sanitize("\(error)"))\n".utf8))
            }
        }
        return .killed(pid: pid)
    }

    /// `brahma`, compared case-insensitively (the disk is): the only program that serves the engine.
    public static func isServiceExecutable(_ path: String) -> Bool {
        URL(fileURLWithPath: path).lastPathComponent.lowercased() == "brahma"
    }

    /// The executable `pid` runs (`proc_pidpath`), or nil.
    static func executablePath(of pid: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return nil
        #endif
    }

    // MARK: The plist

    /// Refuses a LaunchAgent call on an installer that runs without launchd.
    func requireManaged() throws {
        guard managed else {
            throw ServiceInstallerError.invalid("this shell runs the engine service without launchd (\(UnmanagedLauncher.environmentSwitch)=1); "
                                                + "its login service is not touched")
        }
    }

    var hasPlist: Bool { installedPlist != nil }

    /// Whether a regular file (or anything) is at `url`, its directory opened without following a link.
    static func exists(_ url: URL) -> Bool {
        do {
            let dir = try EngineFiles.openAnchored(url.deletingLastPathComponent())
            return EngineFiles.exists(in: dir, relative: url.lastPathComponent)
        } catch {
            return false
        }
    }

    /// The program the plist records, or nil (no plist, or one that does not read).
    public func recordedProgram() -> URL? {
        guard let url = installedPlist, let data = EngineFiles.readNoFollow(url, under: url.deletingLastPathComponent(), limit: 256 * 1024),
              let dictionary = LaunchAgentPlist.decode(data) else { return nil }
        return LaunchAgentPlist.program(of: dictionary)
    }

    /// The environment the plist (and an unmanaged run) is given: the installer's, with `BRAHMA_CLAUDE` pinned to an absolute
    /// path when one is found (ruling 23: `BRAHMA_CLAUDE` as set when absolute, else `claude` on the installer's `PATH`
    /// through `ToolPaths`' rules, outside the data home and the workspaces root). None found: unset, and the service's doctor
    /// says so.
    public func pinnedEnvironment() -> [String: String] {
        var env = environment
        if let set = env["BRAHMA_CLAUDE"], PathBytes.isAbsolute(set) { return env }
        env["BRAHMA_CLAUDE"] = ToolPaths.lookup("claude", path: environment["PATH"] ?? "", forbiddenRoots: [paths.home, paths.workspaces])
        return env
    }

    /// Throws unless `program` is an executable the engine may run from (`LaunchAgentPlist.placeRefusal`).
    private func check(program: URL) throws {
        guard isExecutable(program.path) else { throw ServiceInstallerError.invalid("the engine program \(program.path) is not an executable file") }
        if let why = LaunchAgentPlist.placeRefusal(program, paths: paths) { throw ServiceInstallerError.invalid(why) }
    }

    /// Writes the plist for `program` (0644, atomic) to the active location (made when missing) and removes it from the other.
    func write(program: URL) throws {
        try check(program: program)
        let data = try LaunchAgentPlist.render(program: program, paths: paths, environment: pinnedEnvironment(), defaultHome: defaultHome)
        let target = activePlist, other = autostart ? parkedPlist : plist
        let dirURL = target.deletingLastPathComponent()
        try EngineFiles.directory(workspace: dirURL.deletingLastPathComponent(), dirURL.lastPathComponent)
        let dir = try EngineFiles.openAnchored(dirURL)
        try EngineFiles.replaceFile(in: dir, relative: plistName, data: data, mode: 0o644)
        if Self.exists(other) { try EngineFiles.removeNoFollow(other, under: other.deletingLastPathComponent()) }
    }

    /// Bootstraps the plist: `.loaded`, or `.disabledByUser` when the bootstrap failed because the owner disabled the job.
    func load() throws -> InstallerStatus {
        let url = installedPlist ?? activePlist
        do {
            try launchctl.bootstrap(plist: url)
            return .loaded
        } catch {
            if launchctl.isDisabled(label: label, plist: url) { return .disabledByUser }
            throw error
        }
    }
}
