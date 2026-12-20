import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Plan R Task 17: `brahma engine serve` and the commands around it, run as the built `brahma` on a scratch data home (owner
/// key and secrets in the file stores). Nothing here touches launchd: every command runs under the unmanaged switch
/// (`cliEnvironment`), whose installer never reads `~/Library/LaunchAgents` nor runs `launchctl`.
@Suite(.scratch, .processTier, .serialized) struct EngineServeCommandTests {
    /// `engine start` under the unmanaged switch spawns `engine serve --unmanaged` (the allowlisted environment, its own
    /// session); the service says it runs unmanaged, `engine status` shows it, and `engine stop` stops it.
    @Test func unmanagedRunsServiceAndReportsUnmanaged() async throws {
        let owner = try OwnerTestHome(short: true, stopped: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 1").path
        let started = try runBrahma(["engine", "start"], env: env)
        #expect(started.status == 0, "\(started.stderr)")
        let pid = try #require(Int32(started.stdout.firstMatch(of: /\(pid (\d+)\)/).map { String($0.1) } ?? ""), "\(started.stdout)")
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        let report = try #require(await serviceStatus(paths, within: .seconds(30)), "the unmanaged service never answered")
        #expect(report.pid == pid)
        #expect(report.installer == .unmanaged)
        #expect(ProcessTable.entry(pid)?.pgid == pid, "the unmanaged service leads a session (and group) of its own")
        let status = try runBrahma(["engine", "status"], env: env)
        #expect(status.status == 0, "\(status.stderr)")
        #expect(status.stdout.contains("running: pid \(pid), build dev (unmanaged)"), "\(status.stdout)")
        #expect(status.stdout.contains("installed: unmanaged"), "\(status.stdout)")
        let stopped = try runBrahma(["engine", "stop"], env: env)
        #expect(stopped.status == 0, "\(stopped.stderr)")
        #expect(stopped.stdout.contains("stopped the engine service (pid \(pid))"))
        #expect(ServiceLockRecord.live(paths) == nil)
    }

    /// An engine served for a test plants its sandbox canary in the home it was given, so never in the owner's (an unmanaged
    /// child is given the same one: `ServiceInstallerProcessTests.unmanagedSpawnCarriesEnv`). The other tests here serve a
    /// stopped home, where no canary starts.
    @Test func aServedEnginePlantsInTheHomeItWasGiven() async throws {
        let owner = try OwnerTestHome(short: true)
        var env = cliEnvironment(home: owner.url)
        let given = try #require(env["CFFIXED_USER_HOME"])
        // The canary's turn never ends, so what it planted is still there to be seen.
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "case \" $* \" in *\" --version \"*) echo '2.1.0 (Claude Code)';; *\" -p \"*) exec /bin/sleep 60;; esac").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let planted = await eventually(within: .seconds(60)) {
            ((try? FileManager.default.contentsOfDirectory(atPath: given)) ?? []).contains { $0.hasPrefix(".brahma-canary-") }
        }
        #expect(planted, "no canary in the home the engine was given: \(serve.output())")
        #expect(try runBrahma(["engine", "stop"], env: env).status == 0)
        #expect(await serve.exitCode(within: .seconds(30)) == 0, "\(serve.output())")
    }

    /// While the owner key's stored hash can't be read the service takes no proof, so `engine stop` goes by the signal; inside a
    /// turn it is refused as ever. The hash of a test home is a file, made unreadable here.
    @Test func stopWorksWhileTheOwnerKeyCannotBeRead() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let hash = paths.home.appending(path: "owner/keyhash").path
        try #require(chmod(hash, 0) == 0)
        defer { _ = chmod(hash, 0o600) }
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let waiting = await eventually(within: .seconds(60)) {
            if case .failed(let why)? = await serviceStatus(paths, within: .seconds(1))?.state { why.contains("can't check the owner key") } else { false }
        }
        try #require(waiting, "the service never said so: \(serve.output())")
        var turn = env
        turn["BRAHMA_TURN_MARK"] = "a-turn"
        let refused = try runBrahma(["engine", "stop"], env: turn)
        #expect(refused.status != 0 && refused.stderr.contains("inside an agent turn"), "\(refused.stderr)")
        #expect(serve.process.isRunning)
        let stopped = try runBrahma(["engine", "stop"], env: env)
        #expect(stopped.status == 0 && stopped.stdout.contains("stopped the engine service (pid \(serve.pid))"), "\(stopped.stderr)")
        #expect(await serve.exitCode(within: .seconds(30)) == 0, "\(serve.output())")
        #expect(OwnerStopMarker.exists(paths), "the app does not start it again")
        // Every other owner command still wants the key itself.
        #expect(try runBrahma(["engine", "restart"], env: env).status != 0)
    }

    /// SVC-7 review m2: `engine restart` stops the running service over its socket, waits for it, and starts a new one.
    @Test func restartStartsANewService() async throws {
        let owner = try OwnerTestHome(short: true, stopped: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let running = await eventually(within: .seconds(60)) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
        try #require(running, "the service never ran: \(serve.output())")

        let restarted = try runBrahma(["engine", "restart"], env: env)
        #expect(restarted.status == 0, "\(restarted.stderr)")
        let pid = try #require(Int32(restarted.stdout.firstMatch(of: /\(pid (\d+)\)/).map { String($0.1) } ?? ""), "\(restarted.stdout)")
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        #expect(pid != serve.pid)
        #expect(await serve.exitCode(within: .seconds(30)) == 0, "the old service stopped cleanly: \(serve.output())")
        let report = try #require(await serviceStatus(paths, within: .seconds(30)), "the new service never answered")
        #expect(report.pid == pid)

        // SVC-9 ruling B: by default it held the engine first (nothing new starts until running work is done), as a shell;
        // `--now` asks for no hold.
        func holds() throws -> [Substring] {
            try String(contentsOf: paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8).split(separator: "\n")
                .filter { $0.contains(" update hold lease=") }
        }
        #expect(try holds().count == 1)
        #expect(try holds().first?.hasSuffix("by=cli") == true)
        let now = try runBrahma(["engine", "restart", "--now"], env: env)
        #expect(now.status == 0, "\(now.stderr)")
        let next = try #require(Int32(now.stdout.firstMatch(of: /\(pid (\d+)\)/).map { String($0.1) } ?? ""), "\(now.stdout)")
        defer { if kill(next, 0) == 0 { kill(next, SIGKILL) } }
        #expect(next != pid)
        #expect(try holds().count == 1)
        _ = try #require(await serviceStatus(paths, within: .seconds(30)), "the newest service never answered")
        #expect(try runBrahma(["engine", "stop"], env: env).status == 0)
    }

    /// SVC-9 fix-check: a running engine that refuses the connection (its listen backlog is full) is tried again for a while,
    /// then said to be busy; neither `--now` nor `kill` is suggested.
    @Test func restartSaysABusyEngineIsBusy() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let start = try #require(ProcessTable.entry(getpid())?.start)
        try ServiceLockRecord(pid: getpid(), startTime: start).encoded().write(to: paths.serviceLock)
        let held = open(paths.serviceLock.path, O_RDONLY | O_CLOEXEC)
        try #require(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        defer { close(held) }
        close(try LocalSocket.listen(runDir: paths.runDir.path, name: paths.serviceSocket.lastPathComponent))   // refuses every connect
        let begun = AwakeTime.uptime()
        let refused = try runBrahma(["engine", "restart"], env: cliEnvironment(home: owner.url))
        #expect(refused.status != 0)
        #expect(refused.stderr.contains("is busy (it refused the connection), so it was not restarted; try again in a moment"), "\(refused.stderr)")
        #expect(!refused.stderr.contains("--now") && !refused.stderr.contains("kill"), "\(refused.stderr)")
        #expect(AwakeTime.uptime() - begun >= EngineDrain.busyWait, "tried again first")
    }

    /// Fix-check (review B3): the owner-stopped marker is written when the owner stops the service (IPC `Shutdown`, SIGTERM),
    /// cleared when a service starts, and never written by a death the service cannot see (SIGKILL): the app then starts it
    /// again instead of showing Stopped.
    @Test func ownerStopMarkerFollowsHowTheServiceEnded() async throws {
        let owner = try OwnerTestHome(short: true, stopped: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        func serveUntilRunning() async throws -> ServeProcess {
            let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
            let running = await eventually(within: .seconds(60)) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
            if !running { serve.kill() }
            try #require(running, "the service never ran: \(serve.output())")
            return serve
        }

        let first = try await serveUntilRunning()
        defer { first.kill() }
        #expect(!OwnerStopMarker.exists(paths))
        let stopped = try runBrahma(["engine", "stop"], env: env)
        #expect(stopped.status == 0, "\(stopped.stderr)")
        #expect(await first.exitCode(within: .seconds(30)) == 0, "\(first.output())")
        #expect(OwnerStopMarker.exists(paths), "an owner's Shutdown marks the stop")

        let second = try await serveUntilRunning()
        defer { second.kill() }
        #expect(!OwnerStopMarker.exists(paths), "a start clears the mark")
        kill(second.pid, SIGTERM)
        #expect(await second.exitCode(within: .seconds(30)) == 0, "\(second.output())")
        #expect(OwnerStopMarker.exists(paths), "SIGTERM (the owner, or launchd's bootout) marks the stop")

        let third = try await serveUntilRunning()
        defer { third.kill() }
        #expect(!OwnerStopMarker.exists(paths))
        third.kill()
        #expect(third.process.terminationReason == .uncaughtSignal)
        #expect(!OwnerStopMarker.exists(paths), "a SIGKILL leaves no mark: the app starts the service again")
    }

    /// SVC-7 review m2: refused while the engine is suspended for an owner command (the service keeps running, still
    /// suspended), and refused when the live service's status cannot be read (never a restart on a guess).
    @Test func restartRefusedWhileSuspendedOrUnanswered() async throws {
        let owner = try OwnerTestHome(short: true, stopped: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let running = await eventually(within: .seconds(60)) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
        try #require(running, "the service never ran: \(serve.output())")

        // The sync suspension (its socket I/O and the restart run on this thread; the async one is ambiguous here).
        func restartWhileSuspended() throws -> CLIRun {
            try EngineSuspension.withEngineSuspended(paths: paths, reason: "a test restore",
                                                     ownerKey: { try OwnerProofKey.fromFile(paths: paths) }) { (_: EngineLock) throws -> CLIRun in
                try runBrahma(["engine", "restart"], env: env)
            }
        }
        let refused = try restartWhileSuspended()
        #expect(refused.status != 0)
        #expect(refused.stderr.contains("paused for an owner command"), "\(refused.stderr)")
        #expect(serve.process.isRunning, "the suspended service was left alone")
        #expect(await serviceStatus(paths, within: .seconds(5))?.pid == serve.pid)

        let stopped = try runBrahma(["engine", "stop"], env: env)
        #expect(stopped.status == 0, "\(stopped.stderr)")
        // A live `service.lock` holder (this test process) with no socket: its status is unreadable, so nothing restarts.
        guard case .held(let held) = try ServiceLock.acquire(paths: paths) else { Issue.record("service.lock not taken"); return }
        defer { withExtendedLifetime(held) {} }
        let unanswered = try runBrahma(["engine", "restart"], env: env)
        #expect(unanswered.status != 0)
        #expect(unanswered.stderr.contains("did not answer its status"), "\(unanswered.stderr)")
        #expect(!unanswered.stdout.contains("started the engine service"))
    }

    /// A turn cannot start a second engine: `serve` refuses inside a turn before anything runs, and exits 0 (ruling 7: no
    /// launchd restart churn).
    @Test func serveRefusedInsideTurn() throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_TURN_MARK"] = "a-turn"
        let r = try runBrahma(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env)
        #expect(r.status == 0)
        #expect(r.stderr.contains("owner commands can't run inside an agent turn (BRAHMA_TURN_MARK is set)"), "\(r.stderr)")
        #expect(ServiceLockRecord.read(paths) == nil, "no service ran")
        #expect(!FileManager.default.fileExists(atPath: paths.serviceSocket.path))
    }

    /// Ruling 16: a `service.lock` naming a live process that is not the service is never signalled: not when nothing holds
    /// the lock, and not when the lock is held but the pid runs another program.
    @Test func killVerifiesHolderBeforeSignal() throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        let env = cliEnvironment(home: owner.url)
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["120"]
        try sleeper.run()
        defer { sleeper.terminate(); TestReap.wait(sleeper) }
        let start = try #require(ProcessTable.entry(sleeper.processIdentifier)?.start)
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the service's run dir is 0700
        try ServiceLockRecord(pid: sleeper.processIdentifier, startTime: start).encoded().write(to: paths.serviceLock)

        let stale = try runBrahma(["engine", "kill"], env: env)
        #expect(stale.status == 1)
        #expect(stale.stderr.contains("names pid \(sleeper.processIdentifier), which is not the running engine service"), "\(stale.stderr)")
        #expect(sleeper.isRunning)

        let fd = open(paths.serviceLock.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let other = try runBrahma(["engine", "kill"], env: env)
        #expect(other.status == 1)
        #expect(other.stderr.contains("pid \(sleeper.processIdentifier) is not a brahma engine service"), "\(other.stderr)")
        #expect(sleeper.isRunning)
    }

    /// SVC-6 carry (ruling 17): `brahma stop` on a database it cannot open (a newer build's schema) SIGTERMs the real `engine
    /// serve` that holds the engine lock (`EngineLock.holder`: pid, start time and a `brahma` executable), and the service
    /// exits 0.
    @Test func stopWithoutDatabaseSignalsServicePid() async throws {
        let owner = try OwnerTestHome(short: true, stopped: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let running = await eventually(within: .seconds(60)) {
            await serviceStatus(paths, within: .seconds(1))?.state == .running
        }
        try #require(running, "the service never ran: \(serve.output())")
        #expect(EngineLock.holder(paths: paths) == serve.pid)
        let sqlite = try run("/usr/bin/sqlite3", [paths.database.path,
                                                 "INSERT INTO grdb_migrations (identifier) VALUES ('vZZ-from-a-newer-build')"])
        try #require(sqlite.status == 0, "\(sqlite.stderr)")

        let stop = try runBrahma(["stop"], env: env)
        #expect(stop.status == 1)
        #expect(stop.stdout.contains("asked the engine (pid \(serve.pid)) to quit"), "\(stop.stdout)")
        let code = await serve.exitCode(within: .seconds(30))
        #expect(code == 0, "\(serve.output())")
    }

    /// SVC-5 fix-check carry: `serve` exits as soon as `EngineService.run()` returns. With the Store's open hung (another
    /// connection holds the database's exclusive lock, past the service's 15 s stop bound and short of SQLite's 30 s busy
    /// timeout), a SIGTERM ends the process once the bounded stop gives up, never when the open returns.
    @Test func serveExitsWhileStoreOpenHangs() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let made = try run("/usr/bin/sqlite3", [paths.database.path, "PRAGMA journal_mode=DELETE; CREATE TABLE hold(x);"])
        try #require(made.status == 0, "\(made.stderr)")
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        holder.arguments = [paths.database.path]
        let input = Pipe()
        holder.standardInput = input
        holder.standardOutput = FileHandle.nullDevice
        holder.standardError = FileHandle.nullDevice
        try holder.run()
        // Its stdin closed first (sqlite3 ends at EOF), then SIGTERM; a bounded reap, never a bare `waitUntilExit`.
        defer { try? input.fileHandleForWriting.close(); holder.terminate(); TestReap.wait(holder) }
        input.fileHandleForWriting.write(Data("BEGIN EXCLUSIVE; INSERT INTO hold VALUES (1); SELECT 1;\n".utf8))

        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let opening = await eventually(within: .seconds(30)) {
            await serviceStatus(paths, within: .seconds(1))?.state == .recovering
        }
        try #require(opening, "the service never reached its Store open: \(serve.output())")
        let sent = AwakeTime.uptime()
        kill(serve.pid, SIGTERM)
        let code = await serve.exitCode(within: .seconds(29))
        let took = AwakeTime.uptime() - sent
        #expect(code == 0, "\(serve.output())")
        #expect(took < 28, "serve waited for the hung open (\(took) s)")
        try input.fileHandleForWriting.close()
    }
}

// MARK: Launchers (process tier only)

struct CLIRun { var status: Int32; var stdout: String; var stderr: String }

/// Runs `executable` with `arguments` to its end, both outputs captured.
func run(_ executable: String, _ arguments: [String], env: [String: String]? = nil) throws -> CLIRun {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = arguments
    if let env { p.environment = env }
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
    try p.run()
    nonisolated(unsafe) var errData = Data()
    let drained = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); drained.signal() }  // scope-escape: reads a pipe, makes no scratch dirs
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    drained.wait()
    TestReap.wait(p, limit: TestReap.runLimit)
    return CLIRun(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
}

/// Runs the built `brahma` with `env` (built by `cliEnvironment(home:)`: the file stores, never the Keychain).
func runBrahma(_ args: [String], env: [String: String]) throws -> CLIRun {
    precondition(env["BRAHMA_OWNER_KEY_STORE"] == "file" && env["BRAHMA_SECRET_STORE"] == "file", "built by cliEnvironment(home:)")
    precondition(env[UnmanagedLauncher.environmentSwitch] == "1", "built by cliEnvironment(home:): no engine command reaches launchd")
    precondition(ownHomeProblem(env) == nil, "built by cliEnvironment(home:): \(ownHomeProblem(env) ?? "")")
    return try run(brahmaExecutableURL().path, args, env: env)
}

/// Runs `brahma owner init` under a pseudo-terminal (`script`), the only way to satisfy its TTY check. Returns the exit status.
@discardableResult
func initOwnerKey(home: URL) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    p.arguments = ["-q", "/dev/null", brahmaExecutableURL().path, "owner", "init"]
    p.environment = cliEnvironment(home: home)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    TestReap.wait(p, limit: TestReap.runLimit)
    return p.terminationStatus
}

/// A scratch data home whose owner key was made with `brahma owner init` (file store). `short`: under the scratch root in
/// the owner's home, so `<home>/run/engine.sock` fits `sun_path`.
final class OwnerTestHome: @unchecked Sendable {
    let url: URL
    /// `stopped`: `brahma stop` was run in it, so an engine served there schedules no turn and starts no sandbox canary.
    init(initOwner: Bool = true, short: Bool = false, stopped: Bool = false) throws {
        _ = toolPathsInstalled
        url = short ? try Scratch.homeDir() : try tempDir()
        if initOwner { try #require(try initOwnerKey(home: url) == 0, "brahma owner init failed under script") }
        if stopped {
            let stop = try runBrahma(["stop"], env: cliEnvironment(home: url))
            try #require(stop.status == 0, "brahma stop failed: \(stop.stdout)\(stop.stderr)")
        }
    }
}

/// A `brahma engine serve` child, its output in a scratch file.
final class ServeProcess: @unchecked Sendable {
    let process = Process()
    let log: URL

    init(_ args: [String], env: [String: String], scratch: URL) throws {
        precondition(env["BRAHMA_OWNER_KEY_STORE"] == "file" && env["BRAHMA_SECRET_STORE"] == "file", "built by cliEnvironment(home:)")
        precondition(env[UnmanagedLauncher.environmentSwitch] == "1", "built by cliEnvironment(home:): no engine command reaches launchd")
        precondition(ownHomeProblem(env) == nil, "built by cliEnvironment(home:): \(ownHomeProblem(env) ?? "")")
        // Also under the owner's stop an engine compiles its canary's turn in the data home (nothing in the user's home); one
        // killed meanwhile leaves the probe program's copy there.
        ScratchScope.current?.allowExecutable(named: "canary-process-probe")
        log = scratch.appending(path: "serve.log")
        try Data().write(to: log)
        let handle = try FileHandle(forWritingTo: log)
        process.executableURL = brahmaExecutableURL()
        process.arguments = args
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
    }

    var pid: Int32 { process.processIdentifier }

    /// The exit status once it ended within `limit`, else nil.
    func exitCode(within limit: Duration) async -> Int32? {
        let ended = await eventually(within: limit) { !self.process.isRunning }
        return ended ? process.terminationStatus : nil
    }

    func kill() {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL); TestReap.wait(process) }
    }

    func output() -> String {
        (try? String(contentsOf: log, encoding: .utf8)).map { String($0.suffix(4000)) } ?? ""
    }
}

/// The service's status over its socket, once it answers within `limit`; nil if it never does.
func serviceStatus(_ paths: BrahmaPaths, within limit: Duration) async -> EngineStatusReport? {
    let answered = Box<EngineStatusReport>()
    _ = await eventually(within: limit) {
        let client = EngineClient(paths: paths, role: .cli, build: nil)
        defer { Task { await client.close() } }
        do {
            answered.value = try await client.status(timeout: .seconds(2))
            return true
        } catch {
            return false
        }
    }
    return answered.value
}

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Polls `condition` every 100 ms of wall time until it holds or `limit` passed (awake time); whether it held.
func eventually(within limit: Duration, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = AwakeTime.uptime() + Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
    while true {
        if await condition() { return true }
        if AwakeTime.uptime() >= deadline { return false }
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return await condition() }
    }
}
