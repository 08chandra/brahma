import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Plan R Task 17 (spec §6.4.2, rulings 6, 9, 16): the installer against a `FakeLaunchctl` and a scratch `LaunchAgents`
/// directory. No test here reaches launchd or the owner's `~/Library/LaunchAgents`, and the "default home" is a scratch
/// directory handed in.
@Suite(.scratch) struct ServiceInstallerTests {
    struct Setup {
        let paths: BrahmaPaths
        let agents: URL
        let fallback: URL
        let launchctl: FakeLaunchctl
        let spawned: Recorder<URL>

        func installer(environment: [String: String] = ["BRAHMA_CLAUDE": "/opt/claude/bin/claude"], managed: Bool = true) -> ServiceInstaller {
            let spawned = self.spawned
            return ServiceInstaller(paths: paths, launchAgents: agents, launchctl: launchctl, environment: environment, managed: managed,
                                    defaultHome: fallback, launchUnmanaged: { program, _, _ in
                                        spawned.append(program)
                                        return 4242
                                    })
        }
    }

    static func setup(disabled: Bool = false) throws -> Setup {
        let root = try tempDir()
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let fallback = root.appending(path: "default-home", directoryHint: .isDirectory)
        for dir in [home, fallback] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return Setup(paths: BrahmaPaths(home: home, workspaces: root.appending(path: "ws", directoryHint: .isDirectory)),
                     agents: root.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory), fallback: fallback,
                     launchctl: FakeLaunchctl(disabled: disabled), spawned: Recorder<URL>())
    }

    /// Two distinct executables standing in for two builds of `brahma`.
    static func programs() throws -> (URL, URL) {
        (try FakeTools.script("brahma", "exit 0"), try FakeTools.bin(["brahma": "exit 0 # another build"]).appending(path: "brahma"))
    }

    @Test func installWritesAndBootstraps() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let installer = s.installer()
        #expect(installer.status() == .notInstalled)
        #expect(s.launchctl.calls.isEmpty, "a missing plist asks launchd nothing")
        #expect(try installer.install(program: program) == .loaded)
        let plistURL = s.agents.appending(path: "\(installer.label).plist")
        #expect(installer.plist == plistURL)
        var st = stat()
        #expect(lstat(plistURL.path, &st) == 0)
        #expect(st.st_mode & 0o7777 == 0o644, "the plist is 0644")
        #expect(st.st_mode & S_IFMT == S_IFREG)
        #expect(installer.recordedProgram()?.path == program.path)
        #expect(s.launchctl.calls == [.bootstrap("\(installer.label).plist")])
        #expect(installer.status() == .loaded)
        let decoded = try #require(LaunchAgentPlist.decode(try Data(contentsOf: plistURL)))
        #expect(decoded["Label"] as? String == installer.label)
        #expect(decoded["RunAtLoad"] as? Bool == true, "autostart is on unless the owner turned it off (RQ2)")

        // An install over a loaded job replaces it; uninstall unloads it and removes the plist.
        #expect(try installer.install(program: program) == .loaded)
        #expect(s.launchctl.calls.suffix(2) == [.bootout(installer.label), .bootstrap("\(installer.label).plist")])
        try installer.uninstall()
        #expect(s.launchctl.calls.last == .bootout(installer.label))
        #expect(!FileManager.default.fileExists(atPath: plistURL.path))
        #expect(installer.status() == .notInstalled)
    }

    /// Ruling 9: `ensureCurrent` rewrites the plist on its own only when the program it records is gone.
    @Test func ensureCurrentRewritesOnlyWhenProgramMissing() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let installer = s.installer()
        #expect(try installer.ensureCurrent(program: program) == .notInstalled, "the first install is the owner's")
        #expect(s.launchctl.calls.isEmpty)
        try installer.install(program: program)
        let before = s.launchctl.calls.count
        #expect(try installer.ensureCurrent(program: program) == .current)
        #expect(s.launchctl.calls.count == before, "a current plist is left alone")

        // The plist names a build that is gone: re-pointed at this one and loaded again.
        let gone = try tempDir().appending(path: "old-build/brahma")
        try installer.write(program: program)   // as installed by a build at `gone`, below
        let text = try String(contentsOf: installer.plist, encoding: .utf8).replacingOccurrences(of: program.path, with: gone.path)
        try Data(text.utf8).write(to: installer.plist)
        #expect(installer.recordedProgram()?.path == gone.path)
        #expect(try installer.ensureCurrent(program: program) == .rewrote)
        #expect(installer.recordedProgram()?.path == program.path)
        #expect(s.launchctl.calls.suffix(2) == [.bootout(installer.label), .bootstrap("\(installer.label).plist")])
    }

    /// Ruling 9: a plist naming another build that exists is the owner's call (Settings › Engine); nothing is written.
    @Test func ensureCurrentAsksWhenProgramDiffers() throws {
        let s = try Self.setup()
        let (program, other) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: other)
        let plist = try Data(contentsOf: installer.plist)
        let before = s.launchctl.calls
        #expect(try installer.ensureCurrent(program: program) == .needsOwner(recorded: other))
        #expect(try Data(contentsOf: installer.plist) == plist)
        #expect(s.launchctl.calls == before)
    }

    /// The owner disabled the job in Login Items: the bootstrap launchd refuses is `.disabledByUser`, and `start` runs the
    /// service unmanaged instead.
    @Test func disabledByUserFallsBackToUnmanaged() throws {
        let s = try Self.setup(disabled: true)
        let (program, _) = try Self.programs()
        let installer = s.installer()
        #expect(try installer.install(program: program) == .disabledByUser)
        #expect(installer.status() == .disabledByUser)
        #expect(try installer.start(program: program) == .unmanaged(pid: 4242))
        #expect(s.spawned.values == [program])
        #expect(!s.launchctl.calls.contains { if case .kickstart = $0 { true } else { false } })

        // Enabled again: a loaded job is kickstarted by launchd, never spawned here.
        s.launchctl.disabled = false
        #expect(try installer.start(program: program) == .launchd)
        #expect(s.launchctl.calls.last == .bootstrap("\(installer.label).plist"))
        #expect(try installer.start(program: program, restart: true) == .launchd)
        #expect(s.launchctl.calls.last == .kickstart(installer.label, kill: true))
        #expect(s.spawned.values.count == 1)
    }

    /// Ruling 9: the unmanaged switch is refused for the default home, and while the workspaces root is the default one,
    /// both compared canonically and case-insensitively.
    @Test func unmanagedSwitchRefusedForDefaultHome() throws {
        let root = try tempDir()
        let defaults = BrahmaPaths(home: root.appending(path: "Default Home", directoryHint: .isDirectory),
                                   workspaces: root.appending(path: "Brahma", directoryHint: .isDirectory))
        for dir in [defaults.home, defaults.workspaces] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let other = root.appending(path: "other", directoryHint: .isDirectory)
        let otherWorkspaces = root.appending(path: "other-ws", directoryHint: .isDirectory)

        #expect(UnmanagedLauncher.switchRefusal(paths: defaults, defaultPaths: defaults)?.contains("default data home") == true)
        let upperHome = BrahmaPaths(home: URL(fileURLWithPath: defaults.home.path.uppercased(), isDirectory: true), workspaces: otherWorkspaces)
        #expect(UnmanagedLauncher.switchRefusal(paths: upperHome, defaultPaths: defaults) != nil, "another spelling of the default home")
        let lowerWorkspaces = BrahmaPaths(home: other, workspaces: URL(fileURLWithPath: defaults.workspaces.path.lowercased(), isDirectory: true))
        #expect(UnmanagedLauncher.switchRefusal(paths: lowerWorkspaces, defaultPaths: defaults)?.contains("workspaces root") == true,
                "the default workspaces root, spelled as the repo is (~/brahma)")
        #expect(UnmanagedLauncher.switchRefusal(paths: BrahmaPaths(home: other, workspaces: otherWorkspaces), defaultPaths: defaults) == nil)
    }

    /// The unmanaged switch's installer (`UnmanagedLauncher.noLaunchd`) never asks launchd and never reads a LaunchAgents
    /// directory: its status is `.unmanaged`, the LaunchAgent calls are refused, `start` spawns.
    @Test func noLaunchdInstallerNeverAsksLaunchd() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        // A plist for this label in the directory it would read, were it managed: still unmanaged.
        let managed = s.installer()
        try managed.install(program: program)
        let calls = s.launchctl.calls
        let installer = s.installer(managed: false)
        #expect(installer.status() == .unmanaged)
        #expect(installer.recordedProgram() == nil)
        #expect(throws: ServiceInstallerError.self) { try installer.install(program: program) }
        #expect(throws: ServiceInstallerError.self) { try installer.uninstall() }
        #expect(throws: ServiceInstallerError.self) { try installer.setAutostart(false) }
        #expect(throws: ServiceInstallerError.self) { _ = try installer.ensureCurrent(program: program) }
        #expect(try installer.start(program: program) == .unmanaged(pid: 4242))
        #expect(s.launchctl.calls == calls, "nothing reached launchd")
        let real = UnmanagedLauncher.noLaunchd(paths: s.paths, environment: [:])
        #expect(real.launchctl is NoLaunchctl && !real.managed && real.launchAgents == s.paths.runDir)
        #expect(throws: LaunchctlError.self) { try NoLaunchctl().bootstrap(plist: real.plist) }
    }

    /// Ruling 16 at the library level: with no live service recorded, `kill` signals nothing and asks launchd nothing.
    @Test func killWithoutServiceSignalsNothing() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: program)
        let calls = s.launchctl.calls
        let signalled = Recorder<Int32>()
        let outcome = installer.kill(isService: { _ in true }, signal: { pid, _ in signalled.append(pid); return 0 })
        guard case .refused = outcome else { Issue.record("killed with no service: \(outcome)"); return }
        #expect(signalled.values.isEmpty)
        #expect(s.launchctl.calls == calls)
    }

    /// RQ2: autostart off is recorded in the data home and rewrites `RunAtLoad`, loading or starting nothing.
    @Test func autostartRewritesRunAtLoadOnly() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: program)
        let calls = s.launchctl.calls
        try installer.setAutostart(false)
        #expect(!installer.autostart)
        #expect(LaunchAgentPlist.decode(try Data(contentsOf: installer.plist))?["RunAtLoad"] as? Bool == false)
        #expect(installer.recordedProgram()?.path == program.path)
        #expect(s.launchctl.calls == calls)
        try installer.setAutostart(true)
        #expect(LaunchAgentPlist.decode(try Data(contentsOf: installer.plist))?["RunAtLoad"] as? Bool == true)
    }
}
