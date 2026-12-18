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
    /// The plist names another program that exists (another build): only the owner may re-point it (Settings › Engine).
    case needsOwner(recorded: URL)
    /// No plist: nothing to keep current (the first install is the owner's: the app's first launch, `brahma engine install`).
    case notInstalled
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

/// The engine service's LaunchAgent for one data home (Plan R Task 17, spec §6.4.2): the plist under the owner's
/// `LaunchAgents` directory (0644, written by atomic rename relative to that directory's descriptor), and launchd through
/// `Launchctl`. Tests give it a scratch `launchAgents` directory and a fake `Launchctl`, so no test touches launchd.
public struct ServiceInstaller: Sendable {
    public let paths: BrahmaPaths
    public let launchAgents: URL
    public let launchctl: any Launchctl
    /// The installer's environment: what the plist's allowlist is taken from (ruling 6).
    public let environment: [String: String]
    /// False for a shell that runs the service without launchd (the unmanaged switch, `UnmanagedLauncher.noLaunchd`): then
    /// nothing here reads `launchAgents` or asks `launchctl`; status is `.unmanaged` and the LaunchAgent calls are refused.
    public let managed: Bool
    let defaultHome: URL
    let isExecutable: @Sendable (String) -> Bool
    let launchUnmanaged: @Sendable (URL, BrahmaPaths, [String: String]) throws -> Int32

    public init(paths: BrahmaPaths, launchAgents: URL = ServiceInstaller.userLaunchAgents, launchctl: any Launchctl = SystemLaunchctl(),
                environment: [String: String] = ProcessInfo.processInfo.environment, managed: Bool = true,
                defaultHome: URL = LaunchAgentPlist.defaultHome,
                isExecutable: @escaping @Sendable (String) -> Bool = { access($0, X_OK) == 0 },
                launchUnmanaged: @escaping @Sendable (URL, BrahmaPaths, [String: String]) throws -> Int32 = {
                    try UnmanagedLauncher.spawn(program: $0, paths: $1, environment: $2)
                }) {
        self.paths = paths
        self.launchAgents = launchAgents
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

    public var label: String { LaunchAgentPlist.label(paths: paths, defaultHome: defaultHome) }
    public var plistName: String { "\(label).plist" }
    public var plist: URL { launchAgents.appending(path: plistName) }

    /// The `<home>/engine-autostart` file: `off` turns RQ2's start at login off; anything else (or none) is on.
    static let autostartName = "engine-autostart"

    // MARK: Install

    /// Writes the plist for `program` (pinning claude's absolute path, ruling 23) and loads it. A loaded job is unloaded
    /// first (an install replaces it). A bootstrap the owner's Login Items setting refuses is `.disabledByUser`.
    @discardableResult
    public func install(program: URL) throws -> InstallerStatus {
        try requireManaged()
        try write(program: program)
        if launchctl.isLoaded(label: label) { try launchctl.bootout(label: label) }
        return try load()
    }

    /// Unloads the job (when loaded) and removes the plist.
    public func uninstall() throws {
        try requireManaged()
        if launchctl.isLoaded(label: label) { try launchctl.bootout(label: label) }
        try EngineFiles.removeNoFollow(plist, under: launchAgents)
    }

    /// Not installed (no plist), disabled by the owner, loaded, or installed but not loaded.
    public func status() -> InstallerStatus {
        guard managed else { return .unmanaged }
        guard hasPlist else { return .notInstalled }
        if launchctl.isDisabled(label: label, plist: plist) { return .disabledByUser }
        return launchctl.isLoaded(label: label) ? .loaded : .installed
    }

    /// Ruling 9: the plist is rewritten on its own only when the program it records is missing; a different program that
    /// exists is the owner's call.
    public func ensureCurrent(program: URL) throws -> EnsureOutcome {
        try requireManaged()
        guard let recorded = recordedProgram() else { return hasPlist ? try rewrite(program) : .notInstalled }
        if PathBytes.equal(recorded.standardizedFileURL.path.lowercased(), program.standardizedFileURL.path.lowercased()) {
            return .current
        }
        return isExecutable(recorded.path) ? .needsOwner(recorded: recorded) : try rewrite(program)
    }

    private func rewrite(_ program: URL) throws -> EnsureOutcome {
        try write(program: program)
        if launchctl.isLoaded(label: label) { try launchctl.bootout(label: label) }
        _ = try load()
        return .rewrote
    }

    // MARK: Start, stop

    /// Starts the service: launchd's job when it is loaded (`kickstart`, `-k` when `restart`) or installed (`bootstrap`);
    /// when the owner disabled it, an unmanaged run of `program` (`UnmanagedLauncher`). Not installed: refused.
    public func start(program: URL, restart: Bool = false) throws -> StartOutcome {
        switch status() {
        case .notInstalled: throw ServiceInstallerError.notInstalled(label: label)
        case .disabledByUser, .unmanaged: return .unmanaged(pid: try launchUnmanaged(program, paths, environment))
        case .loaded:
            try launchctl.kickstart(label: label, kill: restart)
            return .launchd
        case .installed:
            return try load() == .disabledByUser ? .unmanaged(pid: try launchUnmanaged(program, paths, environment)) : .launchd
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

    /// Records the owner's choice and, when the plist is there, rewrites its `RunAtLoad` (same program; launchd reads it at
    /// the next login, so nothing is loaded or started now).
    public func setAutostart(_ on: Bool) throws {
        try requireManaged()
        let home = try EngineFiles.openAnchored(paths.home)
        try EngineFiles.replaceFile(in: home, relative: Self.autostartName, data: Data((on ? "on\n" : "off\n").utf8), mode: 0o600)
        if let recorded = recordedProgram() { try write(program: recorded) }
    }

    // MARK: Kill (ruling 16)

    /// SIGKILLs the service only after checking that `service.lock` is held, that the pid it records started exactly when
    /// it says, and that the pid runs `brahma` (`proc_pidpath`); then unloads the job (when this home's plist is loaded), so
    /// launchd does not start it again. The engine's recorded process groups are the caller's (`EmergencyStop`). Nothing is
    /// signalled and launchd is never asked when the check fails.
    public func kill(isService: (String) -> Bool = ServiceInstaller.isServiceExecutable,
                     signal: (Int32, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> KillOutcome {
        guard let record = ServiceLockRecord.read(paths) else { return .refused("no engine service is recorded in \(paths.serviceLock.path)") }
        guard ServiceLockRecord.live(paths) == record else {
            return .refused("\(paths.serviceLock.lastPathComponent) names pid \(record.pid), which is not the running engine service "
                            + "(the lock is not held, or the pid was reused); nothing was signalled")
        }
        guard let executable = Self.executablePath(of: record.pid), isService(executable) else {
            return .refused("pid \(record.pid) is not a brahma engine service; nothing was signalled")
        }
        guard record.pid != getpid() else { return .refused("pid \(record.pid) is this process; nothing was signalled") }
        guard signal(record.pid, SIGKILL) == 0 else {
            return .refused("pid \(record.pid) could not be signalled (\(String(cString: strerror(errno))))")
        }
        if managed, hasPlist, launchctl.isLoaded(label: label) {
            do { try launchctl.bootout(label: label) } catch {
                FileHandle.standardError.write(Data("brahma: \(TerminalText.sanitize("\(error)"))\n".utf8))
            }
        }
        return .killed(pid: record.pid)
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

    var hasPlist: Bool {
        guard managed else { return false }
        do {
            let dir = try EngineFiles.openAnchored(launchAgents)
            return EngineFiles.exists(in: dir, relative: plistName)
        } catch {
            return false
        }
    }

    /// The program the plist records, or nil (no plist, or one that does not read).
    public func recordedProgram() -> URL? {
        guard managed, let data = EngineFiles.readNoFollow(plist, under: launchAgents, limit: 256 * 1024),
              let dictionary = LaunchAgentPlist.decode(data) else { return nil }
        return LaunchAgentPlist.program(of: dictionary)
    }

    /// The environment the plist is rendered from: the installer's, with `BRAHMA_CLAUDE` pinned to an absolute path when
    /// one is found (ruling 23: `BRAHMA_CLAUDE` as set when absolute, else `claude` on the installer's `PATH` through
    /// `ToolPaths`' rules, outside the data home and the workspaces root). None found: unset, and the service's doctor says so.
    func pinnedEnvironment() -> [String: String] {
        var env = environment
        if let set = env["BRAHMA_CLAUDE"], PathBytes.isAbsolute(set) { return env }
        env["BRAHMA_CLAUDE"] = ToolPaths.lookup("claude", path: environment["PATH"] ?? "", forbiddenRoots: [paths.home, paths.workspaces])
        return env
    }

    /// Writes the plist for `program` (0644, atomic) into `launchAgents`, made when missing.
    func write(program: URL) throws {
        guard isExecutable(program.path) else { throw ServiceInstallerError.invalid("the engine program \(program.path) is not an executable file") }
        let data = try LaunchAgentPlist.render(program: program, paths: paths, autostart: autostart, environment: pinnedEnvironment(),
                                               defaultHome: defaultHome)
        try EngineFiles.directory(workspace: launchAgents.deletingLastPathComponent(), launchAgents.lastPathComponent)
        let dir = try EngineFiles.openAnchored(launchAgents)
        try EngineFiles.replaceFile(in: dir, relative: plistName, data: data, mode: 0o644)
    }

    /// Bootstraps the plist: `.loaded`, or `.disabledByUser` when the bootstrap failed because the owner disabled the job.
    func load() throws -> InstallerStatus {
        do {
            try launchctl.bootstrap(plist: plist)
            return .loaded
        } catch {
            if launchctl.isDisabled(label: label, plist: plist) { return .disabledByUser }
            throw error
        }
    }
}
