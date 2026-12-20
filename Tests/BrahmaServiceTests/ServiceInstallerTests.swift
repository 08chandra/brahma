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

        func installer(environment: [String: String] = ["BRAHMA_CLAUDE": "/opt/claude/bin/claude"], managed: Bool = true,
                       waitUntilGone: @escaping @Sendable (BrahmaPaths, Duration) -> Bool = { _, _ in true },
                       liveService: @escaping @Sendable (BrahmaPaths) -> Int32? = { _ in nil },
                       stopService: @escaping @Sendable (BrahmaPaths) throws -> Void = { _ in Issue.record("no service to stop") },
                       programOf: @escaping @Sendable (Int32) -> String? = { _ in nil },
                       holdService: @escaping @Sendable (BrahmaPaths) -> HeldService = { _ in HeldService(running: .count(0)) }) -> ServiceInstaller {
            let spawned = self.spawned
            return ServiceInstaller(paths: paths, launchAgents: agents, launchctl: launchctl, environment: environment, managed: managed,
                                    defaultHome: fallback, launchUnmanaged: { program, _, _ in
                                        spawned.append(program)
                                        return 4242
                                    }, waitUntilGone: waitUntilGone, liveService: liveService, stopService: stopService,
                                    programOf: programOf, holdService: holdService)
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

    /// Final review A, item 4: a program an agent could have written never becomes the engine, by a plist or unmanaged; the
    /// message says where to put the app, and a running service is not stopped for it.
    @Test func programInsideTheHomeOrTheWorkspacesIsRefused() throws {
        let s = try Self.setup()
        let (good, _) = try Self.programs()
        let launches = s.installer(liveService: { _ in 77 }, stopService: { _ in Issue.record("stopped for a refused program") })
        for (root, what) in [(s.paths.home, "data folder"), (s.paths.workspaces, "workspaces folder")] {
            let dir = root.appending(path: "Acme/Brahma.app/Contents/Helpers", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let inside = dir.appending(path: "brahma")
            defer { do { try FileManager.default.removeItem(at: inside) } catch { Issue.record("\(error)") } }
            try FileManager.default.copyItem(at: good, to: inside)
            let link = try tempDir().appending(path: "brahma")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
            for program in [inside, link] {
                for attempt in [{ _ = try launches.install(program: program) }, { try launches.write(program: program) },
                                { _ = try UnmanagedLauncher.spawn(program: program, paths: s.paths, environment: [:], defaultHome: s.fallback) }] {
                    let error = #expect(throws: ServiceInstallerError.self) { try attempt() }
                    let text = error?.description ?? ""
                    #expect(text.contains(what) && text.contains("/Applications"), "\(text)")
                }
            }
        }
        #expect(s.launchctl.calls.allSatisfy { !"\($0)".contains("bootstrap") }, "\(s.launchctl.calls)")
        #expect(!launches.hasPlist)
        #expect(throws: Never.self) { try launches.write(program: good) }
    }

    /// Final review A, item 7: the owner's own engine never runs without its checks.
    @Test func skipDoctorIsForOtherHomesOnly() throws {
        let s = try Self.setup()
        #expect(UnmanagedLauncher.skipDoctorRefusal(paths: s.paths, defaultHome: s.fallback) == nil)
        let link = try tempDir().appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: s.fallback)
        for home in [s.fallback, link] {
            let paths = BrahmaPaths(home: home, workspaces: s.paths.workspaces)
            #expect(UnmanagedLauncher.skipDoctorRefusal(paths: paths, defaultHome: s.fallback)?.contains("default data home") == true, "\(home.path)")
        }
        // A variable that names another home moves `defaultHome`, not which data home is the account's.
        let account = try tempDir(), named = try tempDir()
        let own = BrahmaPaths(home: BrahmaPaths.defaultHome(of: account), workspaces: s.paths.workspaces)
        let moved = EngineUserHome(account: account, named: named)
        #expect(UnmanagedLauncher.skipDoctorRefusal(paths: own, defaultHome: BrahmaPaths.defaultHome(of: named), home: moved) != nil)
        #expect(UnmanagedLauncher.skipDoctorRefusal(paths: s.paths, defaultHome: BrahmaPaths.defaultHome(of: named), home: moved) == nil)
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

        // Enabled again: the installed job is bootstrapped and kickstarted (SVC-7 review fix 1: a bootstrap alone may leave
        // nothing running), never spawned here; a loaded one is kickstarted.
        s.launchctl.disabled = false
        #expect(try installer.start(program: program) == .launchd)
        #expect(s.launchctl.calls.suffix(2) == [.bootstrap("\(installer.label).plist"), .kickstart(installer.label, kill: false)])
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

    /// RQ2 (SVC-7 review fix 1): `KeepAlive {SuccessfulExit false}` implies `RunAtLoad`, so autostart off moves the plist out
    /// of `LaunchAgents` (launchd loads nothing at login) into Brahma's parked directory; `start` bootstraps it from there and
    /// kickstarts it. Turning autostart on moves it back. Nothing reaches launchd while it moves.
    @Test func autostartOffParksThePlistOutsideLaunchAgents() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: program)
        let calls = s.launchctl.calls
        try installer.setAutostart(false)
        #expect(!installer.autostart)
        #expect(!FileManager.default.fileExists(atPath: installer.plist.path), "no plist launchd would load at login")
        #expect(FileManager.default.fileExists(atPath: installer.parkedPlist.path))
        #expect(installer.parkedAgents == s.paths.home.appending(path: "LaunchAgents-parked", directoryHint: .isDirectory),
                "a non-default home parks in itself (review m3)")
        #expect(installer.recordedProgram()?.path == program.path)
        #expect(installer.status() == .loaded, "the loaded job stays loaded until logout")
        #expect(s.launchctl.calls == calls)
        var st = stat()
        #expect(lstat(installer.parkedPlist.path, &st) == 0 && st.st_mode & 0o7777 == 0o644)

        // The next login: launchd loaded nothing. `start` loads the parked plist and starts it.
        let afterLogin = FakeLaunchctl()
        let next = ServiceInstaller(paths: s.paths, launchAgents: s.agents, launchctl: afterLogin, environment: [:], defaultHome: s.fallback,
                                    waitUntilGone: { _, _ in true }, liveService: { _ in nil })
        #expect(next.status() == .installed)
        #expect(try next.start(program: program) == .launchd)
        #expect(afterLogin.calls == [.bootstrap("\(installer.label).plist"), .kickstart(installer.label, kill: false)])
        #expect(afterLogin.bootstrapped == [installer.parkedPlist])

        // A reinstall while off keeps it parked; on again moves it back into LaunchAgents.
        try next.install(program: program)
        #expect(afterLogin.bootstrapped.last == installer.parkedPlist)
        #expect(!FileManager.default.fileExists(atPath: installer.plist.path))
        try next.setAutostart(true)
        #expect(FileManager.default.fileExists(atPath: installer.plist.path))
        #expect(!FileManager.default.fileExists(atPath: installer.parkedPlist.path))
        #expect(LaunchAgentPlist.decode(try Data(contentsOf: installer.plist))?["RunAtLoad"] as? Bool == true)
        try next.uninstall()
        #expect(next.status() == .notInstalled)
    }

    /// Final review A: a program the installer would refuse is found out before the choice is saved, so the choice and where the
    /// plist lies never disagree.
    @Test func aRefusedProgramLeavesTheAutostartChoiceAlone() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        try s.installer().install(program: program)
        // The same home, with the program now inside its workspaces folder.
        let moved = ServiceInstaller(paths: BrahmaPaths(home: s.paths.home, workspaces: program.deletingLastPathComponent()), launchAgents: s.agents,
                                     launchctl: s.launchctl, environment: [:], defaultHome: s.fallback, liveService: { _ in nil })
        let error = #expect(throws: ServiceInstallerError.self) { try moved.setAutostart(false) }
        #expect(error?.description.contains("copy Brahma.app to /Applications") == true, "\(error?.description ?? "")")
        #expect(moved.autostart); #expect(FileManager.default.fileExists(atPath: moved.plist.path))
        #expect(!FileManager.default.fileExists(atPath: moved.parkedPlist.path))
        #expect(!FileManager.default.fileExists(atPath: s.paths.home.appending(path: ServiceInstaller.autostartName).path))
    }

    /// SVC-7 review m3: only the default data home parks beside the owner's `LaunchAgents` (in `Application Support/Brahma`).
    @Test func defaultHomeParksBesideLaunchAgents() throws {
        let s = try Self.setup()
        let installer = ServiceInstaller(paths: BrahmaPaths(home: s.fallback, workspaces: s.paths.workspaces), launchAgents: s.agents,
                                         launchctl: s.launchctl, environment: [:], defaultHome: s.fallback, liveService: { _ in nil })
        #expect(installer.parkedAgents == ServiceInstaller.parked(beside: s.agents))
        #expect(s.installer().parkedAgents.path.hasPrefix(s.paths.home.path))
    }

    /// SVC-7 review m1: installing while an unmanaged service runs (no job loaded) asks it to stop and waits for
    /// `service.lock` to be free before the job is bootstrapped; one that does not go leaves nothing written.
    @Test func installStopsAnUnmanagedServiceFirst() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        let order = Recorder<String>()
        let launchctl = s.launchctl
        let stuck = s.installer(waitUntilGone: { _, _ in false }, liveService: { _ in 77 }, stopService: { _ in order.append("stop") })
        #expect(throws: ServiceInstallerError.self) { try stuck.install(program: program) }
        #expect(order.values == ["stop"])
        #expect(launchctl.calls.isEmpty, "nothing bootstrapped beside the running service")
        #expect(!FileManager.default.fileExists(atPath: stuck.plist.path))

        let refused = s.installer(liveService: { _ in 77 }, stopService: { _ in throw ServiceInstallerError.invalid("no answer") })
        #expect(throws: ServiceInstallerError.self) { try refused.install(program: program) }
        #expect(launchctl.calls.isEmpty)

        let fine = s.installer(waitUntilGone: { _, _ in order.append("gone=\(launchctl.calls.isEmpty)"); return true },
                               liveService: { _ in 77 }, stopService: { _ in order.append("stop") })
        try fine.install(program: program)
        #expect(order.values == ["stop", "stop", "gone=true"])
        #expect(launchctl.calls == [.bootstrap("\(fine.label).plist")])
    }

    /// Fix-check: when the write or the load fails after an unmanaged service was stopped for the switch, the program it ran
    /// is started again (unmanaged), so a failed install leaves the engine running as it found it.
    @Test func failedInstallStartsTheStoppedServiceAgain() throws {
        let s = try Self.setup()
        let (program, old) = try Self.programs()
        let launchctl = s.launchctl, oldPath = old.path
        launchctl.bootstrapFailures = 1
        let installer = s.installer(liveService: { _ in 77 }, stopService: { _ in }, programOf: { pid in pid == 77 ? oldPath : nil })
        #expect(throws: LaunchctlError.self) { try installer.install(program: program) }
        #expect(s.spawned.values.map(\.path) == [oldPath], "the stopped service's own program runs again")
        #expect(!FileManager.default.fileExists(atPath: installer.plist.path), "no plist was left behind")

        // Its executable unreadable, or gone from the disk: the program being installed runs instead.
        for path in [nil, "/nonexistent/old/brahma"] as [String?] {
            launchctl.bootstrapFailures = 1
            let unread = s.installer(liveService: { _ in 77 }, stopService: { _ in }, programOf: { _ in path })
            #expect(throws: LaunchctlError.self) { try unread.install(program: program) }
            #expect(s.spawned.values.last == program)
        }
        // No service ran: nothing is started.
        launchctl.bootstrapFailures = 1
        let count = s.spawned.values.count
        #expect(throws: LaunchctlError.self) { try s.installer().install(program: program) }
        #expect(s.spawned.values.count == count)
    }

    /// Fix-check: the same for a loaded job: the old plist is loaded again; when launchd does not take it back either, the
    /// service the replace stopped is started unmanaged. A job with no live service is not given one.
    @Test func failedReplaceOfALoadedJobBringsItsServiceBack() throws {
        let s = try Self.setup()
        let (program, old) = try Self.programs()
        let launchctl = s.launchctl, oldPath = old.path
        let installer = s.installer(liveService: { _ in 77 }, stopService: { _ in Issue.record("launchd stops a loaded job") },
                                    programOf: { _ in oldPath })
        try s.installer().install(program: old)
        launchctl.bootstrapFailures = 1
        #expect(throws: LaunchctlError.self) { try installer.install(program: program) }
        #expect(launchctl.isLoaded(label: installer.label), "the old job is loaded again")
        #expect(installer.recordedProgram()?.path == oldPath)
        #expect(s.spawned.values.isEmpty, "launchd runs it: no second one")

        launchctl.bootstrapFailures = 2
        #expect(throws: LaunchctlError.self) { try installer.install(program: program) }
        #expect(!launchctl.isLoaded(label: installer.label))
        #expect(installer.recordedProgram()?.path == oldPath, "the old plist is back for the next login")
        #expect(s.spawned.values.map(\.path) == [oldPath])

        try s.installer().install(program: old)
        launchctl.bootstrapFailures = 2
        #expect(throws: LaunchctlError.self) { try s.installer().install(program: program) }
        #expect(s.spawned.values.count == 1, "no service ran under the job: none is started")
    }

    /// Fix-check: a plist whose program is gone is not rewritten on its own while its service runs turns (or may): the rewrite
    /// would stop it. The owner chooses (`needsOwner`), and once none runs the rewrite goes ahead.
    @Test func ensureCurrentNeverInterruptsRunningTurns() throws {
        let s = try Self.setup()
        let (program, _) = try Self.programs()
        // A build of its own, deleted once installed (`FakeTools` files are shared between tests).
        let gone = try tempDir().appending(path: "brahma")
        try FileManager.default.copyItem(at: program, to: gone)
        try s.installer().install(program: gone)
        try FileManager.default.removeItem(at: gone)
        let calls = s.launchctl.calls
        let released = Recorder<Bool>()
        for running in [RunningWork.count(2), .unknown] {
            let installer = s.installer(liveService: { _ in 77 },
                                        holdService: { _ in HeldService(running: running) { released.append(true) } })
            #expect(try installer.ensureCurrent(program: program).recordedPath == gone.path)
            #expect(s.launchctl.calls == calls, "nothing unloaded")
            #expect(installer.recordedProgram()?.path == gone.path)
        }
        #expect(released.values.count == 2, "a service that goes on is not left held")
        #expect(try s.installer(holdService: { _ in HeldService(running: .count(0)) { released.append(true) } })
            .ensureCurrent(program: program) == .rewrote)
        #expect(released.values.count == 2, "held through the rewrite")
    }

    /// SVC-7 review fix 2: an install over a loaded job unloads it, waits until the service is gone, and only then writes and
    /// loads the new plist; a service that does not go leaves the plist as it was.
    @Test func installOverARunningServiceWaitsForItToStop() throws {
        let s = try Self.setup()
        let (program, other) = try Self.programs()
        try s.installer().install(program: other)
        let waited = Recorder<Duration>()
        let stuck = s.installer(waitUntilGone: { _, limit in waited.append(limit); return false })
        let before = try Data(contentsOf: stuck.plist)
        let calls = s.launchctl.calls.count
        #expect(throws: ServiceInstallerError.self) { try stuck.install(program: program) }
        #expect(waited.values == [ServiceInstaller.settleBound])
        #expect(try Data(contentsOf: stuck.plist) == before, "nothing written while the old service runs")
        #expect(Array(s.launchctl.calls.dropFirst(calls)) == [.bootout(stuck.label), .bootstrap("\(stuck.label).plist")])

        // The service goes: bootout, the wait (the job already unloaded, the old plist still in place), then write and load.
        let seen = Recorder<String>()
        let launchctl = s.launchctl, label = stuck.label, plistURL = stuck.plist, oldPath = other.path
        try s.launchctl.bootout(label: label)
        let fine = s.installer(waitUntilGone: { _, _ in
            let recorded = (try? Data(contentsOf: plistURL)).flatMap(LaunchAgentPlist.decode).flatMap(LaunchAgentPlist.program(of:))
            seen.append("loaded=\(launchctl.isLoaded(label: label)) program=\(recorded?.path == oldPath ? "old" : "new")")
            return true
        })
        try fine.install(program: other)   // loaded again (nothing was loaded: no wait)
        #expect(seen.values.isEmpty)
        let mark = s.launchctl.calls.count
        try fine.install(program: program)
        #expect(Array(s.launchctl.calls.dropFirst(mark)) == [.bootout(fine.label), .bootstrap("\(fine.label).plist")])
        #expect(seen.values == ["loaded=false program=old"])
        #expect(fine.recordedProgram()?.path == program.path)
    }

    /// SVC-7 review fix 2: launchd's "36: Operation now in progress" from `bootout` is a job still being stopped: waited for,
    /// then the install goes on.
    @Test func bootoutInProgressIsWaitedFor() throws {
        let s = try Self.setup()
        let (program, other) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: other)
        s.launchctl.bootoutsInProgress = 1
        #expect(try installer.install(program: program) == .loaded)
        #expect(s.launchctl.calls.suffix(2) == [.bootout(installer.label), .bootstrap("\(installer.label).plist")])
        #expect(installer.recordedProgram()?.path == program.path)
    }

    /// SVC-7 review fix 2: a bootstrap that fails after the old job was unloaded puts the old plist back and loads it again,
    /// so no error leaves a rewritten plist with the job unloaded (`ensureCurrent`'s rewrite goes the same way).
    @Test func failedLoadPutsTheOldPlistBack() throws {
        let s = try Self.setup()
        let (program, other) = try Self.programs()
        let installer = s.installer()
        try installer.install(program: other)
        let before = try Data(contentsOf: installer.plist)
        s.launchctl.bootstrapFailures = 1
        #expect(throws: LaunchctlError.self) { try installer.install(program: program) }
        #expect(try Data(contentsOf: installer.plist) == before)
        #expect(installer.recordedProgram()?.path == other.path)
        #expect(installer.status() == .loaded, "the old job is loaded again")
        #expect(s.launchctl.calls.suffix(3) == [.bootout(installer.label), .bootstrap("\(installer.label).plist"),
                                                 .bootstrap("\(installer.label).plist")])
    }

    /// Fix round 2 (4): an install the owner's Login Items setting refuses has stopped the service all the same: it runs again,
    /// unmanaged, on the new program, and the mark of its stop is gone (the owner asked for no stop). With no service there is
    /// none to start, and a stop of the owner's keeps its mark.
    @Test func disabledInstallStartsTheStoppedServiceAgain() throws {
        let s = try Self.setup(disabled: true)
        let (program, old) = try Self.programs()
        let oldPath = old.path, paths = s.paths
        // The service marks its stop as it stops (`Shutdown`, or launchd's SIGTERM).
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        func mark() throws { try Data().write(to: paths.runDir.appending(path: OwnerStopMarker.name)) }
        let installer = s.installer(liveService: { _ in 77 },
                                    stopService: { try Data().write(to: $0.runDir.appending(path: OwnerStopMarker.name)) },
                                    programOf: { _ in oldPath })
        #expect(try installer.install(program: program) == .disabledByUser)
        #expect(s.spawned.values == [program])
        #expect(!OwnerStopMarker.exists(paths), "not the owner's stop")
        #expect(installer.recordedProgram()?.path == program.path)

        try mark()
        #expect(try s.installer().install(program: program) == .disabledByUser)
        #expect(s.spawned.values.count == 1, "no service ran: none is started")
        #expect(OwnerStopMarker.exists(paths), "the owner's own stop stands")

        // A failed switch's stop is not the owner's either.
        let failing = try Self.setup()
        try FileManager.default.createDirectory(at: failing.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        failing.launchctl.bootstrapFailures = 1
        let refused = failing.installer(liveService: { _ in 77 },
                                        stopService: { try Data().write(to: $0.runDir.appending(path: OwnerStopMarker.name)) })
        #expect(throws: LaunchctlError.self) { try refused.install(program: program) }
        #expect(!OwnerStopMarker.exists(failing.paths))
    }

    /// Fix round 2 (7): an unload that fails loads the job again from its unchanged plist and says so; one that cannot be
    /// loaded again is said to be unloaded; one launchd still lists is said to be loaded.
    @Test func failedUnloadLoadsTheJobAgainOrSaysItsState() throws {
        let s = try Self.setup()
        let (program, old) = try Self.programs()
        try s.installer().install(program: old)
        let stuck = s.installer(waitUntilGone: { _, _ in false }, liveService: { _ in 77 })
        func problem() -> String {
            do { try stuck.install(program: program) } catch { return "\(error)" }
            return "no error"
        }
        let again = problem()
        #expect(again.contains("was loaded again, its file unchanged"), "\(again)")
        #expect(s.launchctl.isLoaded(label: stuck.label))
        #expect(stuck.recordedProgram()?.path == old.path)
        #expect(throws: ServiceInstallerError.self) { try stuck.uninstall() }
        #expect(s.launchctl.isLoaded(label: stuck.label), "a failed removal leaves the job loaded too")

        s.launchctl.bootstrapFailures = 1
        let left = problem()
        #expect(left.contains("is now unloaded, its file unchanged, and could not be loaded again"), "\(left)")
        #expect(!s.launchctl.isLoaded(label: stuck.label))
        #expect(!left.contains("nothing was changed") && !again.contains("nothing was changed"))

        try s.launchctl.bootstrap(plist: stuck.plist)
        s.launchctl.bootoutRefusals = 1
        let refused = problem()
        #expect(refused.contains("is still loaded, its file unchanged"), "\(refused)")
    }

    /// Fix round 2 (8): a plist that does not read is not rewritten over running work either: the owner is asked, about the
    /// program its service runs. Nothing running, it is rewritten.
    @Test func unreadablePlistIsNotRewrittenOverRunningWork() throws {
        let s = try Self.setup()
        let (program, old) = try Self.programs()
        try s.installer().install(program: old)
        let oldPath = old.path, broken = Data("not a plist".utf8)
        try broken.write(to: s.installer().plist)
        let calls = s.launchctl.calls, released = Recorder<Bool>()
        for running in [RunningWork.count(1), .unknown] {
            let busy = s.installer(liveService: { _ in 77 }, programOf: { _ in oldPath },
                                   holdService: { _ in HeldService(running: running) { released.append(true) } })
            #expect(try busy.ensureCurrent(program: program).recordedPath == oldPath)
            #expect(s.launchctl.calls == calls, "nothing unloaded")
            #expect(try Data(contentsOf: busy.plist) == broken)
        }
        #expect(released.values.count == 2)
        #expect(try s.installer().ensureCurrent(program: program) == .rewrote)
        #expect(s.installer().recordedProgram()?.path == program.path)
    }

    /// Fix round 2 (10): putting the old plist back unloads what the failed switch loaded and waits until its service is gone
    /// before the old job is loaded (launchd would refuse it, and its service would exit `busy`).
    @Test func restoreWaitsForTheServiceToGo() throws {
        let s = try Self.setup()
        let (program, old) = try Self.programs()
        try s.installer().install(program: old)
        let plist = s.installer().plist, before = try Data(contentsOf: plist)
        try s.installer().install(program: program)   // the switch that will be undone: its job is loaded
        let launchctl = s.launchctl, order = Recorder<String>(), mark = launchctl.calls.count
        let installer = s.installer(waitUntilGone: { _, _ in
            order.append("wait after \(launchctl.calls.count - mark) calls, loaded=\(launchctl.isLoaded(label: ServiceInstallerTests.label(s)))")
            return true
        })
        installer.restore((url: plist, data: before), load: true, relaunch: nil)
        #expect(order.values == ["wait after 1 calls, loaded=false"])
        #expect(Array(launchctl.calls.dropFirst(mark)) == [.bootout(installer.label), .bootstrap("\(installer.label).plist")])
        #expect(installer.recordedProgram()?.path == old.path)
    }

    static func label(_ s: Setup) -> String { s.installer().label }
}

private extension EnsureOutcome {
    var recordedPath: String? { if case .needsOwner(let recorded) = self { recorded.path } else { nil } }
}
