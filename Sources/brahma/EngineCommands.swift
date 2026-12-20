import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaEngineClient
import BrahmaService

/// `brahma engine …` (Plan R Task 17, spec §6.4.2 and §7): the engine service, its LaunchAgent, and the foreground engine
/// (`run`, the same command as `brahma run`). Every subcommand but `status`, `logs` and `run` (which checks for itself) is
/// the owner's (`requireOwnerShell`).
struct EngineGroup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "engine",
        abstract: "The engine service: serve, status, start, stop, restart, kill, logs, install, uninstall, autostart, run.",
        subcommands: [EngineServe.self, EngineStatusCommand.self, EngineStart.self, EngineStop.self, EngineRestart.self,
                      EngineKill.self, EngineLogs.self, EngineInstall.self, EngineUninstall.self, EngineAutostart.self, Run.self])
}

/// What the engine commands share.
enum EngineCLI {
    static var build: BuildStamp { BuildStamp(version: BuildInfo.version, build: BuildInfo.stamp) }
    static var environment: [String: String] { ProcessInfo.processInfo.environment }
    static var paths: BrahmaPaths { BrahmaPaths.forOwnerCommand(environment: environment) }
    /// This executable: the program the LaunchAgent and an unmanaged run start.
    static var program: URL { URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]) }

    static func say(_ line: String) { print(safe(line)) }

    /// The service's status, or why it could not be asked.
    /// With `retryBusy`, an engine that refuses the connection is tried again for a while.
    static func status(paths: BrahmaPaths, timeout: Duration = .seconds(3), retryBusy: Bool = false) async -> Result<EngineStatusReport, any Error> {
        let deadline = AwakeTime.uptime() + (retryBusy ? EngineDrain.busyWait : 0)
        while true {
            let read = await statusOnce(paths: paths, timeout: timeout)
            guard case .failure(let error) = read, EngineDrainError.isBusy(error), AwakeTime.uptime() < deadline else { return read }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return read }
        }
    }

    private static func statusOnce(paths: BrahmaPaths, timeout: Duration) async -> Result<EngineStatusReport, any Error> {
        let client = EngineClient(paths: paths, role: .cli, build: build)
        defer { Task { await client.close() } }
        do { return .success(try await client.status(timeout: timeout)) } catch { return .failure(error) }
    }

    /// Asks the live service to stop (`Shutdown(now)`, with the owner's proof: running turns are interrupted and recorded;
    /// ruling 12 refuses `.graceful`, which waits for the upgrade drain); false when it could not be asked.
    static func askToStop(paths: BrahmaPaths) async -> Bool {
        let client = EngineClient(paths: paths, role: .cli, build: build)
        defer { Task { await client.close() } }
        do {
            _ = try await client.send(Shutdown(mode: .now), ownerKey: try OwnerProofKey.fromFile(paths: paths), timeout: .seconds(5))
            return true
        } catch {
            FileHandle.standardError.write(Data("brahma: the engine service did not take the stop: \(safe("\(error)"))\n".utf8))
            return false
        }
    }

    /// The default of every command that stops the engine to start it again or to change its login service (`install`,
    /// `restart`, `uninstall`): never over running work silently. Holds the engine (nothing new starts) until none runs, at
    /// most `EngineDrain.limit`; the hold then stands for the caller, who releases it when the engine goes on after all. Past
    /// the bound, or when the engine does not take the hold, nothing is done and the owner is told about `--now`.
    static func waitForWork(_ drain: EngineDrain, command: String) throws {
        var said: Int?
        let outcome: EngineDrain.Outcome
        do {
            outcome = try drain.waitForWork(progress: { running in
                if running > 0, running != said { say(waiting(running)) }
                said = running
            })
        } catch {
            throw fail(CLIMessage(fixed: (error as? EngineSwitchError)?.told(command: command) ?? "\(error)"))
        }
        guard outcome == .done else {
            throw fail(CLIMessage(fixed: "the running turns or other work did not finish within \(EngineDrain.limit.components.seconds / 60) minutes; "
                                  + "nothing was changed. Try again later, or 'brahma engine \(command) --now' to interrupt them"))
        }
    }

    /// Said while a command waits, at each new count.
    static func waiting(_ running: Int) -> String {
        "\(RunningWork.phrase(running)) running: waiting for \(running == 1 ? "it" : "them") to finish "
            + "(nothing new starts meanwhile; Ctrl-C changes nothing, and --now interrupts them)"
    }

    /// Waits (awake time, at most `limit`) until no live service holds `service.lock`; true when it is gone.
    static func waitUntilGone(paths: BrahmaPaths, limit: Duration = .seconds(30)) async -> Bool {
        let deadline = AwakeTime.uptime() + Double(limit.components.seconds)
        while ServiceLockRecord.live(paths) != nil {
            if AwakeTime.uptime() >= deadline { return false }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return ServiceLockRecord.live(paths) == nil }
        }
        return true
    }

    /// `3h 12m`, `5m 2s`, `40s`.
    static func uptime(since start: Date, now: Date = .now) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let (h, m, s) = (seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        if h > 0 { return "\(h)h \(m)m" }
        return m > 0 ? "\(m)m \(s)s" : "\(s)s"
    }

    /// Whether this shell runs the service without launchd (`BRAHMA_ENGINE_UNMANAGED=1`, ruling 9: scripts, smoke runs and
    /// tests on a non-default home).
    static var unmanagedSwitch: Bool { environment[UnmanagedLauncher.environmentSwitch] == "1" }

    /// The installer every `engine` command uses. Under the unmanaged switch it never reaches launchd or the owner's
    /// `~/Library/LaunchAgents` (`UnmanagedLauncher.noLaunchd`): status reads `unmanaged`, and install, uninstall and
    /// autostart are refused (`refuseUnderSwitch`).
    static func installer(paths: BrahmaPaths) -> ServiceInstaller {
        unmanagedSwitch ? UnmanagedLauncher.noLaunchd(paths: paths) : ServiceInstaller(paths: paths)
    }

    /// The LaunchAgent commands are refused under the unmanaged switch (ruling 9: no script or test ever loads a LaunchAgent).
    static func refuseUnderSwitch(_ command: String) throws {
        guard unmanagedSwitch else { return }
        throw fail(CLIMessage(fixed: "'brahma engine \(command)' is refused while \(UnmanagedLauncher.environmentSwitch)=1: "
                              + "this shell runs the engine service without launchd"))
    }

    /// Starts the service the way this home runs it: the unmanaged switch (ruling 9), or launchd (falling back to an
    /// unmanaged run when the owner disabled the job).
    static func start(paths: BrahmaPaths, restart: Bool) throws {
        if unmanagedSwitch {
            if let why = UnmanagedLauncher.switchRefusal(paths: paths) { throw fail(CLIMessage(fixed: why)) }
            let pid = try UnmanagedLauncher.spawn(program: program, paths: paths)
            say("started the engine service without launchd (pid \(pid))")
            return
        }
        let outcome: StartOutcome
        do { outcome = try installer(paths: paths).start(program: program, restart: restart) } catch {
            throw fail(CLIMessage(fixed: "\(error)"))
        }
        switch outcome {
        case .launchd: say(restart ? "restarted the engine service" : "started the engine service")
        case .unmanaged(let pid):
            say("started the engine service without launchd (pid \(pid)): its login service is disabled in System Settings › Login Items")
        }
    }
}

/// The LaunchAgent's program: the service in the foreground, until it stops (spec §6.4).
enum EngineServeError: Error, CustomStringConvertible {
    case secretsHeld([(name: String, reason: String)])
    var description: String {
        switch self {
        case .secretsHeld(let failed): "it still can't read " + failed.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")
        }
    }
}

struct EngineServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Run the engine service in the foreground (what the login service starts).")

    @Flag(help: "Run without launchd (what the app starts when the login service is unavailable or disabled).") var unmanaged = false
    @Flag(name: .customLong("skip-doctor"), help: .hidden) var skipDoctor = false
    func run() async throws {
        // Ruling 7: a refusal before the service runs exits 0, so launchd does not start it again every few seconds; the
        // reason is on stderr (the log, under launchd). A turn never gets a second engine this way.
        // The environment as the process started, read once, before any socket is open: what request threads read from
        // here on (`ServiceEnvironment`); the start changes the live one under them.
        let started = ServiceEnvironment.atStart
        // Checked before anything else: no refusal made inside a turn is left for the app to read (`ServiceRefusal`).
        do { try refuseInsideAgentTurn(environment: started) } catch { Darwin.exit(0) }
        signal(SIGPIPE, SIG_IGN)
        let paths = EngineCLI.paths
        if skipDoctor, let why = UnmanagedLauncher.skipDoctorRefusal(paths: paths) {
            FileHandle.standardError.write(Data("brahma engine: \(why); not serving\n".utf8))
            Darwin.exit(0)
        }
        let vault: any SecretVault, keys: any OwnerKeyStore
        do {
            vault = try cliSecretVault(interactive: false)
            keys = try ownerKeyStore(for: paths)
        } catch {
            FileHandle.standardError.write(Data("brahma engine: the secret or owner-key store did not open (\(safe("\(error)"))); not serving\n".utf8))
            // Final review F4: the app that started this service reads why it does not come up.
            ServiceRefusal.record("the secret or owner-key store did not open (\(safe("\(error)")))", paths: paths)
            Darwin.exit(0)
        }
        // A stored hash that can't be read without the owner says nothing about the key: the service stays up with no engine,
        // says so, and checks again (`EngineService.awaitOwnerKey`). Every other refusal ends it here.
        var checked = true
        if case .unreadable = OwnerKey.check(paths: paths, store: keys) {
            checked = false
        } else {
            do { try requireOwnerShell(environment: started) } catch { Darwin.exit(0) }
        }
        let ownerChecked = checked
        let executable = EngineCLI.program.path
        // Final review F1: `BRAHMA_LOGIN_SHELL` (`LoginPath.environmentKey`) says whom a test's service asks, never the
        // owner's own (the default data home); under `--skip-doctor` (tests) nobody is asked unless it names a shell.
        let askedShell = LoginPath.asked(environment: started, paths: paths), quiet = skipDoctor
        let doctor: @Sendable (String) async -> DoctorReport
        var startDoctor: (@Sendable (String, BrahmaPaths) async -> StartDoctor)?
        var freshDoctor: (@Sendable (String, Store) async -> DoctorReport)?
        if skipDoctor {
            doctor = { @Sendable _ in DoctorReport(cliVersion: nil, items: [], checkedAt: Date()) }
        } else {
            doctor = { @Sendable claude in await BrahmaCore.Doctor.run(claudePath: claude, runner: ClaudeProcessRunner(claudePath: claude)) }
            startDoctor = { @Sendable claude, paths in await ServiceDoctor.atStart(claudePath: claude, paths: paths) }
            freshDoctor = { @Sendable claude, store in await ServiceDoctor.fresh(claudePath: claude, store: store) }
        }
        let deps = EngineServiceDeps(
            makeOrchestrator: { store, tools, hold in
                EngineServe.orchestrator(store: store, tools: tools, hold: hold, paths: paths, vault: vault)
            },
            openStore: { paths in
                let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
                return try Store(path: paths.database.path, catalog: catalog, backupsDir: paths.backupsDir, migrations: .apply)
            },
            doctor: doctor, startDoctor: startDoctor, freshDoctor: freshDoctor,
            // Final review F1: the login shell's PATH first, at every start and Recheck; the tools are then resolved from
            // this process's environment as it stands (never the one read before that).
            prepareEnvironment: { paths in
                switch askedShell {
                case .nobody: LoginPath.notAsked()
                case .shell(let shell): LoginPath.prepare(paths: paths, shell: shell)
                case .account: quiet ? nil : LoginPath.prepare(paths: paths)
                }
            },
            // Review L1: a Recheck of the running engine asks again and saves; this process is left as it is.
            lookAtEnvironment: { paths in
                switch askedShell {
                case .nobody: nil
                case .shell(let shell): LoginPath.resolve(paths: paths, shell: shell)
                case .account: quiet ? nil : LoginPath.resolve(paths: paths)
                }
            },
            // The start itself, right after `prepareEnvironment` set the `PATH`: the one reader of the live environment.
            tools: {
                ToolEnvironment.serviceTools(environment: ProcessInfo.processInfo.environment, selfExecutable: executable,
                                             forbiddenRoots: [paths.home, paths.workspaces])
            },
            loadSecrets: { store, interactive in
                try EngineServe.loadSecrets(store: store, interactive: interactive, background: vault, environment: started, paths: paths)
            },
            vault: vault, ownerKeyStore: keys,
            ownerKeyCheck: { paths in
                let check = OwnerKey.check(paths: paths, store: keys)
                // This process acts for the owner only once the whole owner check passed (`requireOwnerShell`). It runs at every
                // start, also one a request began: the environment is the one the process started with.
                guard check == .valid, !ownerChecked else { return check }
                do { try requireOwnerShell(environment: started) } catch { return .invalid }
                return .valid
            })
        let config = EngineServiceConfig(installer: unmanaged ? .unmanaged : .loaded, installSignalHandlers: true)
        let service = EngineService(paths: paths, config: config, deps: deps, build: EngineCLI.build)
        let code = await service.run()
        // SVC-5 fix-check: exit as soon as `run()` returns, never waiting on a detached task or a thread a start shutdown gave
        // up on (a Store open still hung drops its lock itself).
        Darwin.exit(code)
    }

    /// The app's Load secrets (`LoadSecrets(interactive: true)`, spike 3): the interactive store, so macOS may ask the owner to
    /// allow `brahma` to read each item (Allow is enough: the item is stored again as `brahma`'s own, which each turn's
    /// `brahma mcp` reads too); otherwise the background store. Throws naming what it still can't read and why (never a value),
    /// so the app says so.
    /// A request's thread: the store is chosen from the environment the process started with.
    static func loadSecrets(store: Store, interactive: Bool, background: any SecretVault, environment: [String: String],
                            paths: BrahmaPaths) throws {
        let vault = interactive ? try resolvedSecretVault(interactive: true, environment: environment, paths: paths) : background
        let result = try store.ownerLoadSecrets(vault: vault)
        guard result.failed.isEmpty else {
            throw EngineServeError.secretsHeld(result.failed)
        }
    }

    /// The engine the service runs: as `brahma run` builds it (the model gateway first; one that does not start leaves
    /// gateway turns refused with the reason), with the service's tools and its standing hold.
    static func orchestrator(store: Store, tools: EngineTools, hold: String?, paths: BrahmaPaths, vault: any SecretVault) -> Orchestrator {
        let runner = ClaudeProcessRunner(claudePath: tools.claudePath)
        let gateway: EngineGateway?
        var gatewayProblem: String?
        do {
            gateway = try EngineGateway.start(try EngineGateway.makeGateway(store: store, vault: vault))
        } catch {
            FileHandle.standardError.write(Data((shownLine("brahma: the model gateway did not start (\(error)); gateway turns are refused") + "\n").utf8))
            gateway = nil
            gatewayProblem = ErrorText.shown(error)
        }
        return Orchestrator(store: store, runner: runner, paths: paths, mcpExecutable: tools.mcpExecutable, claudePath: tools.claudePath,
                            vault: vault, transcripts: TranscriptCapture(paths: paths, source: .fromEnvironment()),
                            sleepGuard: SleepGuard(launcher: CaffeinateProcess.launcher()),
                            modelProbe: gateway?.probeGate(runner: runner, claudePath: tools.claudePath), gateway: gateway,
                            gatewayProblem: gatewayProblem, ownerPresence: .system, initialServiceHold: hold)
    }
}

/// The doctor's and status's service lines (spec §7), plus the hold lines (R-R2).
struct EngineStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show the engine service: installed, running, socket, lock, holds.")

    func run() async throws {
        try refuseInsideAgentTurn()
        let paths = EngineCLI.paths
        let installer = EngineCLI.installer(paths: paths)
        EngineCLI.say("installed: \(installer.status().rawValue) (\(installer.label))")
        switch await EngineCLI.status(paths: paths) {
        case .success(let report):
            EngineCLI.say("running: pid \(report.pid), build \(report.build.build) (\(report.installer.rawValue))")
            EngineCLI.say("socket: reachable")
            EngineCLI.say("engine: \(report.state.summary) (service, build \(report.build.build), up \(EngineCLI.uptime(since: report.startedAt)))")
            for hold in report.holds {
                EngineCLI.say("hold: \(hold.kind): \(hold.detail)" + (hold.since.map { " (since \(clock($0)))" } ?? ""))
            }
            if let toolPath = report.toolPath { EngineCLI.say("tools PATH: \(toolPath.detail)") }
        case .failure(let error):
            EngineCLI.say("running: no")
            EngineCLI.say("socket: not reachable (\(error))")
            EngineCLI.say("engine: not running")
        }
        EngineCLI.say("lock holder: " + (EngineLock.recordedHolder(paths: paths).map { "pid \($0)" } ?? "none"))
    }
}

struct EngineStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start", abstract: "Start the engine service (owner only).")

    func run() async throws {
        try requireOwnerShell()
        let paths = EngineCLI.paths
        if let live = ServiceLockRecord.live(paths) {
            EngineCLI.say("the engine service is already running (pid \(live.pid))")
            return
        }
        try EngineCLI.start(paths: paths, restart: false)
    }
}

struct EngineStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop the engine service (owner only). To stop every agent at once, use 'brahma stop'.")

    func run() async throws {
        let paths = EngineCLI.paths
        // While the stored hash can't be read the service takes no proof, and its state tells the owner so: stopping it must
        // still work. It goes by a signal then, which any program of this user can send; a turn is refused first, as always.
        let readable: Bool
        try refuseInsideAgentTurn()
        if case .unreadable = OwnerKey.check(paths: paths, store: try ownerKeyStore(for: paths)) {
            readable = false
        } else {
            try requireOwnerShell()
            readable = true
        }
        guard let live = ServiceLockRecord.live(paths) else {
            EngineCLI.say("the engine service is not running")
            return
        }
        let asked = readable ? await EngineCLI.askToStop(paths: paths) : false
        if !readable, EngineCLI.installer(paths: paths).status() != .loaded {
            if case .refused(let why) = EngineCLI.installer(paths: paths).terminateService() { throw fail(CLIMessage(fixed: why)) }
        } else if !asked {
            // The service did not answer: launchd's SIGTERM, its graceful quit (a SIGTERMed service exits 0, not restarted).
            let installer = EngineCLI.installer(paths: paths)
            guard installer.status() == .loaded else { throw fail("the engine service (pid \(live.pid)) did not stop; try 'brahma engine kill'") }
            do { try installer.terminate() } catch { throw fail(CLIMessage(fixed: "\(error)")) }
        }
        guard await EngineCLI.waitUntilGone(paths: paths) else {
            throw fail("the engine service (pid \(live.pid)) is still stopping; 'brahma engine status' shows it")
        }
        EngineCLI.say("stopped the engine service (pid \(live.pid))")
    }
}

struct EngineRestart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restart",
        abstract: "Restart the engine service (owner only).",
        discussion: "Its running turns and other work finish first (nothing new starts meanwhile, for at most 10 minutes); --now "
            + "interrupts them instead.")

    @Flag(help: "Interrupt running turns and other work instead of waiting for them to finish.") var now = false

    /// SVC-7 review fix 3: the running service is asked to stop over its socket (`Shutdown(now)`: the engine's own bounded
    /// stop, running turns recorded interrupted) and waited for, then started again the way this home runs it (launchd's
    /// `kickstart`, or an unmanaged run). Never a `kickstart -k` (a SIGTERM from launchd) under a pause the owner is waiting
    /// on: refused while the engine is suspended for an owner command or draining for an upgrade. Running work finishes first,
    /// under a hold, unless `--now`.
    func run() async throws {
        try requireOwnerShell()
        let paths = EngineCLI.paths
        if let live = ServiceLockRecord.live(paths) {
            try await Self.checkState(live, paths: paths)
            if !now {
                let installer = EngineCLI.installer(paths: paths)
                let drain = EngineDrain(paths: paths, build: EngineCLI.build, role: .cli, respawns: { installer.isLoaded })
                try EngineCLI.waitForWork(drain, command: "restart")
                // It may have been suspended, or stopped, during the wait.
                if let still = ServiceLockRecord.live(paths) {
                    do {
                        try await Self.checkState(still, paths: paths)
                        try await Self.stop(still, paths: paths)
                    } catch {
                        drain.release()
                        throw error
                    }
                }
            } else {
                try await Self.stop(live, paths: paths)
            }
        }
        try EngineCLI.start(paths: paths, restart: false)
    }

    /// SVC-7 review m2: a status that cannot be read is no reason to go ahead (it may be suspended or draining).
    private static func checkState(_ live: ServiceLockRecord, paths: BrahmaPaths) async throws {
        switch await EngineCLI.status(paths: paths, retryBusy: true) {
        case .success(let report):
            if let why = refusal(report.state) { throw fail(CLIMessage(fixed: why)) }
        case .failure(let error) where EngineDrainError.isBusy(error):
            throw fail("the engine service (pid \(live.pid)) is busy (it refused the connection), so it was not restarted; try again in a moment")
        case .failure(let error):
            throw fail(CLIMessage(fixed: "the engine service (pid \(live.pid)) did not answer its status (\(safe("\(error)"))), "
                + "so it was not restarted; try again, or 'brahma engine stop' / 'brahma engine kill'"))
        }
    }

    private static func stop(_ live: ServiceLockRecord, paths: BrahmaPaths) async throws {
        guard await EngineCLI.askToStop(paths: paths), await EngineCLI.waitUntilGone(paths: paths) else {
            throw fail("the engine service (pid \(live.pid)) did not stop; try 'brahma engine kill'")
        }
    }

    /// Why a restart now would cut short something the owner waits on, or nil.
    static func refusal(_ state: ServiceState) -> String? {
        switch state {
        case .suspended(let reason):
            "the engine is paused for an owner command (\(reason)); restart it when that command has finished"
        case .draining:
            "the engine is finishing its running work before it restarts on the new build; it restarts on its own"
        case .starting, .doctoring, .recovering, .running, .waitingForLock, .stopping, .stopped, .failed, .crashLoop:
            nil
        }
    }
}

/// Ruling 16: SIGKILL, only for the verified service; then launchd's job unloaded and the engine's recorded groups signalled.
struct EngineKill: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kill",
        abstract: "Kill a wedged engine service now and signal its recorded process groups (owner only).")

    func run() async throws {
        try requireOwnerShell()
        let paths = EngineCLI.paths
        switch EngineCLI.installer(paths: paths).kill() {
        case .refused(let why): throw fail(CLIMessage(fixed: why))
        case .killed(let pid):
            EngineCLI.say("killed the engine service (pid \(pid))")
            let children = ChildGroups.liveLeadersReporting(in: ChildGroups.directory(runDir: paths.runDir))
            let signalled = EmergencyStop.signalGroups(Store.recordedTurnLeaders(paths: paths).union(children.leaders))
            let killed = signalled.killed.isEmpty ? "" : " (\(signalled.killed.count) needed SIGKILL)"
            EngineCLI.say("signalled \(signalled.terminated.count) turn, check or merge process group(s)\(killed)")
            for problem in children.problems + signalled.problems {
                FileHandle.standardError.write(Data("brahma engine kill: not checked: \(safe(problem))\n".utf8))
            }
        }
    }
}

struct EngineLogs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "logs", abstract: "Show the engine service's log.")

    @Flag(name: .shortAndLong, help: "Keep printing new lines as they are written.") var follow = false
    @Option(help: "How many lines from the end.") var lines: Int = 50
    @Flag(help: "Show what the service process printed (its stdout and stderr) instead of its log, stored values withheld.")
    var stderr = false

    func validate() throws {
        guard lines >= 0 else { throw ValidationError("--lines must be 0 or more") }
    }

    func run() async throws {
        try refuseInsideAgentTurn()
        let paths = EngineCLI.paths
        var reader = EngineLogReader(paths: paths, file: stderr ? ServiceLog.captureFileName : ServiceLog.fileName)
        // The service's log is written through the secret gate (`ServiceLog`); the process's own output is not, so its lines
        // go through it here (SVC-7 review fix 4): every company's stored values, and all of it held while one can't be read.
        let shown: (String) -> String = stderr ? Self.captureGate() : { safe($0) }
        for line in reader.tail(lines) { print(shown(line)) }
        fflush(stdout)
        guard follow else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            for line in reader.more() { print(shown(line)) }
            fflush(stdout)
        }
    }
}

extension EngineLogs {
    /// The gate for the process's own output: the data home's Store opened read-only (it never migrates here) and its
    /// stored values withheld line by line (`CLITextGate`); no Store, or a stored value that can't be read: every line held.
    static func captureGate() -> (String) -> String {
        let paths = EngineCLI.paths
        // No database yet: no stored value exists to withhold.
        let database = paths.database, present: Bool
        do {
            let dir = try EngineFiles.openAnchored(database.deletingLastPathComponent())
            present = EngineFiles.exists(in: dir, relative: database.lastPathComponent)
        } catch {
            return { _ in CLITextGate.held }   // the data home does not open: nothing is shown
        }
        guard present else { return { safe($0) } }
        do {
            let store = try Store(path: paths.database.path, migrations: .refuseIfPending)
            CLITextGate.opened = store
            return { line in
                let gate = CLITextGate.of(store)
                return gate.isHeld ? CLITextGate.held : gate.line(line)
            }
        } catch {
            FileHandle.standardError.write(Data("brahma: the database did not open, so the service's output is held: \(safe("\(error)"))\n".utf8))
            return { _ in CLITextGate.held }
        }
    }
}

/// Reads one of `<home>/logs/` (`engine.log`, or the process's output) without following a link: its last lines, then what
/// is appended (a rotation or an emptying starts over).
struct EngineLogReader {
    let paths: BrahmaPaths
    let file: String
    private var offset: UInt64 = 0
    private var partial = Data()
    static let tailBytes: UInt64 = 1 << 20

    init(paths: BrahmaPaths, file: String = ServiceLog.fileName) {
        self.paths = paths
        self.file = file
    }

    private func opened() -> FileHandle? {
        do {
            guard let fd = try EngineFiles.openFileNoFollow(under: paths.home, "logs/\(file)", flags: O_RDONLY) else { return nil }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        } catch {
            FileHandle.standardError.write(Data("brahma: the engine log cannot be read: \(safe("\(error)"))\n".utf8))
            return nil
        }
    }

    mutating func tail(_ count: Int) -> [String] {
        guard let handle = opened() else { return [] }
        do {
            let end = try handle.seekToEnd()
            let start = end > Self.tailBytes ? end - Self.tailBytes : 0
            try handle.seek(toOffset: start)
            let data = try handle.readToEnd() ?? Data()
            offset = start + UInt64(data.count)
            var all = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if all.last == "" { all.removeLast() }
            if start > 0, !all.isEmpty { all.removeFirst() }   // the first line was cut
            return Array(all.suffix(count))
        } catch {
            return []
        }
    }

    mutating func more() -> [String] {
        guard let handle = opened() else { return [] }
        do {
            let end = try handle.seekToEnd()
            if end < offset { offset = 0; partial = Data() }   // rotated
            try handle.seek(toOffset: offset)
            let data = try handle.readToEnd() ?? Data()
            offset += UInt64(data.count)
            partial.append(data)
            guard let last = partial.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
            let complete = partial[partial.startIndex..<last]
            partial = Data(partial[(last + 1)...])
            return String(decoding: complete, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        } catch {
            return []
        }
    }
}

struct EngineInstall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install and load the engine's login service for this data home (owner only).",
        discussion: "A running engine is stopped and started again by the login service. Its running turns and other work finish "
            + "first (nothing new starts meanwhile, for at most 10 minutes); --now interrupts them instead.")

    @Flag(help: "Interrupt running turns and other work instead of waiting for them to finish.") var now = false

    func run() async throws {
        try requireOwnerShell()
        try EngineCLI.refuseUnderSwitch("install")
        let paths = EngineCLI.paths
        let installer = EngineCLI.installer(paths: paths)
        let drain = EngineDrain(paths: paths, build: EngineCLI.build, role: .cli, respawns: { installer.isLoaded })
        if !now { try EngineCLI.waitForWork(drain, command: "install") }
        let ran = ServiceLockRecord.live(paths) != nil
        let status: InstallerStatus
        do { status = try installer.install(program: EngineCLI.program) } catch {
            if !now { drain.release() }
            throw fail(CLIMessage(fixed: "\(error)"))
        }
        switch status {
        case .disabledByUser:
            EngineCLI.say("installed \(installer.plist.path), but the login service is disabled in System Settings › Login Items; "
                          + (ran ? "the engine that ran was started again without it" : "'brahma engine start' runs the engine without it"))
        default:
            EngineCLI.say("installed and loaded \(installer.label) (\(installer.plist.path))")
        }
    }
}

struct EngineUninstall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Unload and remove the engine's login service for this data home (owner only).",
        discussion: "The engine it runs stops. Its running turns and other work finish first (nothing new starts meanwhile, for at "
            + "most 10 minutes); --now interrupts them instead.")

    @Flag(help: "Interrupt running turns and other work instead of waiting for them to finish.") var now = false

    func run() async throws {
        try requireOwnerShell()
        try EngineCLI.refuseUnderSwitch("uninstall")
        let paths = EngineCLI.paths
        let installer = EngineCLI.installer(paths: paths)
        let drain = EngineDrain(paths: paths, build: EngineCLI.build, role: .cli, respawns: { installer.isLoaded })
        // Only a loaded job runs the engine that stops with it.
        let waits = !now && installer.isLoaded
        if waits { try EngineCLI.waitForWork(drain, command: "uninstall") }
        // Released whatever happens: an engine the login service did not run goes on working.
        defer { if waits { drain.release() } }
        do { try installer.uninstall() } catch { throw fail(CLIMessage(fixed: "\(error)")) }
        EngineCLI.say("uninstalled \(installer.label)")
    }
}

struct EngineAutostart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "autostart",
        abstract: "Turn starting the engine service at login on or off (owner only).")

    enum Switch: String, ExpressibleByArgument, CaseIterable { case on, off }
    @Argument(help: "on or off") var value: Switch

    func run() async throws {
        try requireOwnerShell()
        try EngineCLI.refuseUnderSwitch("autostart")
        let installer = EngineCLI.installer(paths: EngineCLI.paths)
        do { try installer.setAutostart(value == .on) } catch { throw fail(CLIMessage(fixed: "\(error)")) }
        EngineCLI.say("the engine service \(value == .on ? "starts" : "does not start") at login")
    }
}
