import Foundation
import BrahmaCore
import BrahmaEngineClient

/// The service without launchd (Plan R Task 17, spec §6.4.2): `brahma engine serve --unmanaged`, started by the app (or
/// `brahma engine start`) when launchd is unavailable or the owner disabled the job, and by scripts on a non-default home
/// (ruling 9). The same process and the same lock as launchd's; only crash restart differs (the app relaunches it on its
/// next failed connect).
public enum UnmanagedLauncher {
    /// The switch that selects an unmanaged service (scripts, smoke runs): refused for the default home and the default
    /// workspaces root (`switchRefusal`).
    public static let environmentSwitch = "BRAHMA_ENGINE_UNMANAGED"
    /// The `PATH` launchd gives every job (no plist sets one): an unmanaged run gets the same, never a login `PATH`.
    public static let launchdPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// The variables launchd itself sets for a job of the owner's GUI session and an unmanaged run carries over as they are.
    public static let sessionVariables = ["HOME", "TMPDIR"]

    /// The arguments after the program.
    public static let arguments = LaunchAgentPlist.serveArguments + ["--unmanaged"]

    /// The child's whole environment (ruling 6): the plist's allowlist (`LaunchAgentPlist.environment`), launchd's `PATH`,
    /// and `HOME`/`TMPDIR` as set; and, only when the data home is not the account's default one, the variable naming another
    /// user home (`EngineUserHome.variable`: the tests' engines have a home of their own). Nothing else; the plist never has it.
    public static func environment(paths: BrahmaPaths, from environment: [String: String],
                                   defaultHome: URL = LaunchAgentPlist.defaultHome) -> [String: String] {
        Self.environment(paths: paths, from: environment, defaultHome: defaultHome, home: .live)
    }

    static func environment(paths: BrahmaPaths, from environment: [String: String], defaultHome: URL, home: EngineUserHome) -> [String: String] {
        var env = LaunchAgentPlist.environment(paths: paths, from: environment, defaultHome: defaultHome)
        env["PATH"] = launchdPath
        for key in sessionVariables { if let value = environment[key], !value.isEmpty { env[key] = value } }
        if home.isDefault(dataHome: paths.home) == false, let value = environment[EngineUserHome.variable], !value.isEmpty {
            env[EngineUserHome.variable] = value
        }
        return env
    }

    /// Starts `program engine serve --unmanaged` in a session of its own (the kernel's `Spawn`, `.session` leadership),
    /// working in the data home, its stdout and stderr appended to `<home>/logs/engine.stderr.log` (as launchd's job's, never the
    /// file `ServiceLog` writes and rotates). Returns its pid; a thread of
    /// this process reaps it when it exits, so no zombie is left behind.
    public static func spawn(program: URL, paths: BrahmaPaths, environment: [String: String] = ProcessInfo.processInfo.environment,
                             defaultHome: URL = LaunchAgentPlist.defaultHome) throws -> Int32 {
        if let why = LaunchAgentPlist.programRefusal(program) ?? LaunchAgentPlist.placeRefusal(program, paths: paths) {
            throw ServiceInstallerError.invalid(why)
        }
        let log = try ServiceLog.captureFileForRun(paths: paths)
        defer { do { try log.close() } catch { FileHandle.standardError.write(Data("brahma: the engine log did not close: \(error)\n".utf8)) } }
        let child = try ProcessGroupChild.spawn(executable: program.path, arguments: [program.path] + arguments,
                                                environment: Self.environment(paths: paths, from: environment, defaultHome: defaultHome),
                                                workingDirectory: paths.home, output: log.fileDescriptor, newSession: true)
        let reaper = Thread { _ = child.waitForExit() }
        reaper.name = "brahma unmanaged engine reaper"
        reaper.start()
        return child.pid
    }

    /// The installer of a shell under the unmanaged switch: it never reads the owner's `~/Library/LaunchAgents` (its
    /// directory is the data home's run dir, which holds no plist) and never runs `launchctl` (`NoLaunchctl`); its status is
    /// `.unmanaged` and `start` spawns the unmanaged service.
    public static func noLaunchd(paths: BrahmaPaths, environment: [String: String] = ProcessInfo.processInfo.environment,
                                 role: ClientRole = .cli) -> ServiceInstaller {
        ServiceInstaller(paths: paths, launchAgents: paths.runDir, launchctl: NoLaunchctl(), environment: environment, managed: false, role: role)
    }

    /// Why `engine serve --skip-doctor` may not be used with `paths`, or nil: the owner's own engine always runs its checks, also
    /// where `EngineUserHome.variable` names another home (then `defaultHome` is that one's).
    public static func skipDoctorRefusal(paths: BrahmaPaths, defaultHome: URL = LaunchAgentPlist.defaultHome) -> String? {
        skipDoctorRefusal(paths: paths, defaultHome: defaultHome, home: .live)
    }

    static func skipDoctorRefusal(paths: BrahmaPaths, defaultHome: URL, home: EngineUserHome) -> String? {
        guard home.isDefault(dataHome: paths.home) != false
                || LaunchAgentPlist.isDefault(home: LaunchAgentPlist.canonicalHome(paths.home), defaultHome: defaultHome) else { return nil }
        return "--skip-doctor is refused for the default data home: it is for test homes only"
    }

    /// Why the unmanaged switch may not be used with `paths` (ruling 9), or nil: never for the default home, and never while
    /// the workspaces root is the default `~/Brahma` (compared canonically and case-insensitively: on this disk `~/brahma`,
    /// the repo, is the same directory).
    public static func switchRefusal(paths: BrahmaPaths, defaultPaths: BrahmaPaths = BrahmaPaths.from(environment: [:])) -> String? {
        if LaunchAgentPlist.isDefault(home: LaunchAgentPlist.canonicalHome(paths.home), defaultHome: defaultPaths.home) {
            return "\(environmentSwitch) is refused for the default data home: its service is the owner's LaunchAgent"
        }
        let workspaces = BrahmaPaths.ownerCanonical(paths.workspaces).path.lowercased()
        if workspaces == BrahmaPaths.ownerCanonical(defaultPaths.workspaces).path.lowercased() {
            return "\(environmentSwitch) is refused while the workspaces root is the default \(defaultPaths.workspaces.path): set BRAHMA_WORKSPACES"
        }
        return nil
    }
}
