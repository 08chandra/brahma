import ArgumentParser
import Dispatch
import Foundation
import BrahmaCore
import BrahmaKeychain
import BrahmaEngineClient

extension PermissionProfile: ExpressibleByArgument {}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run the orchestrator in the foreground until Ctrl-C.",
        discussion: "Each turn runs under its company's profile for the agent's role ('brahma company profile'; sandboxed "
            + "unless you changed it). --profile is a ceiling: it can narrow those profiles, never widen them.")

    @Option(help: "Maximum concurrent turns across all companies.") var hardCap: Int = 16
    @Option(help: "A ceiling on every turn's profile: sandboxed, workspace or full (default: each company's own profile).")
    var profile: PermissionProfile?

    @Flag(name: .customLong("skip-doctor"), help: .hidden) var skipDoctor = false

    func validate() throws {
        guard hardCap >= 1 else { throw ValidationError("--hard-cap must be at least 1") }
    }

    func run() async throws {
        try requireOwnerShell()
        // Plan R Task 17: the foreground engine never runs beside this home's engine service (even a suspended one, which
        // does not hold the engine lock while an owner command runs).
        if let service = ServiceLockRecord.live(BrahmaPaths.forOwnerCommand(environment: ProcessInfo.processInfo.environment)) {
            throw fail(CLIMessage(fixed: "the engine service (pid \(service.pid)) is running for this data home; "
                                  + "stop it first with 'brahma engine stop'"))
        }
        // A child or MCP pipe closing under us must surface as EPIPE, not kill the orchestrator.
        signal(SIGPIPE, SIG_IGN)
        // Before anything opens (and migrates) the database: a damaged one is restored from a snapshot, not run on.
        let database = BrahmaPaths.fromEnvironment().database
        if FileManager.default.fileExists(atPath: database.path) {
            let rows = BackupService.integrity(of: database)
            if rows != ["ok"] { throw fail("database check failed (\(rows.first ?? "unknown")). See: brahma restore --list") }
        }
        let (store, paths) = try openStore(lazySecrets: false)
        if !skipDoctor {
            let report = await BrahmaCore.Doctor.ensure(store: store, claudePath: "claude", runner: ClaudeProcessRunner())
            if !report.ok {
                for item in report.items where item.status == .fail {
                    FileHandle.standardError.write(Data(safe("FAIL  \(item.name)  \(item.detail)\n").utf8))
                }
                throw fail("Run 'brahma doctor' for details.")
            }
        }
        let lock: OrchestratorLock
        do {
            lock = try await OrchestratorLock.acquireForEngine(paths: paths)   // X1-51: one short retry
        } catch OrchestratorLockError.alreadyRunning {
            throw fail("another Brahma engine (the Brahma app or 'brahma run') is already using \(paths.home.path)")
        }
        defer { withExtendedLifetime(lock) {} }
        var config = SchedulerConfig()
        config.hardCap = hardCap
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let vault = try cliSecretVault(interactive: false)
        let runner = ClaudeProcessRunner()
        // Plan X1 Task 14: the model gateway, after the doctor and with the lock held (as the app's engine does). One that does
        // not start leaves the engine without it: every gateway turn is refused with the reason; subscription turns run.
        let gateway: EngineGateway?
        var gatewayProblem: String?
        do {
            gateway = try EngineGateway.start(try EngineGateway.makeGateway(store: store, vault: vault))
        } catch {
            FileHandle.standardError.write(Data((shownLine("brahma: the model gateway did not start (\(error)); gateway turns are refused") + "\n").utf8))
            gateway = nil
            gatewayProblem = ErrorText.shown(error)
        }
        let orchestrator = Orchestrator(
            store: store, runner: runner, paths: paths, config: config,
            mcpExecutable: executable, profile: profile, vault: vault,
            transcripts: TranscriptCapture(paths: paths, source: .fromEnvironment()),
            sleepGuard: SleepGuard(launcher: CaffeinateProcess.launcher()),
            modelProbe: gateway?.probeGate(runner: runner, claudePath: "claude"), gateway: gateway,
            gatewayProblem: gatewayProblem, ownerPresence: .system)
        do { try await orchestrator.start() } catch {
            await gateway?.stop()
            throw error
        }
        // Read before the engine starts, so the first tick's events are printed too.
        let printer = EventPrinter(store: store, startAfter: try store.maxEventId())

        // Handle SIGINT/SIGTERM/SIGHUP ourselves so in-flight turns are killed and recorded before we exit (a closed Terminal
        // window sends SIGHUP; each turn runs in its own session, so it would not get it: 1b fix round 1, B-I1).
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        let engine = Task { await orchestrator.runForever() }
        // The first signal stops the engine (its bounded shutdown, `EngineShutdown.bound`); a second one forces the exit: the
        // process groups the engine recorded are killed, in-flight turns recorded interrupted, and the process exits now (Task 9c).
        let quitSignals = SignalCount()
        let sources = [SIGINT, SIGTERM, SIGHUP].map { (sig: Int32) -> DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler {
                if quitSignals.add(Int(min(source.data, 1000))) > 1 {
                    let killed = EngineShutdown.force(store: store, paths: paths)
                    FileHandle.standardError.write(Data("brahma: second signal: \(killed.groups.terminated.count) process group(s) signalled; exiting now\n".utf8))
                    Darwin.exit(130)
                }
                engine.cancel()
            }
            source.resume()
            return source
        }

        let tier = store.planTier()
        print("brahma running (plan \(tier.rawValue), up to \(min(hardCap, tier.hardCap)) concurrent turns, "
              + "profile \(profile.map { "at most \($0.rawValue)" } ?? "per company")); Ctrl-C to stop")
        let printing = Task {
            while !Task.isCancelled {
                printer.drain()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        await engine.value
        printing.cancel()
        await printing.value
        printer.drain()
        sources.forEach { $0.cancel() }
        print("stopped")
    }
}

/// How many quit signals `brahma run` has received (signal sources run on a concurrent queue).
private final class SignalCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// Adds `n` and returns the new total.
    func add(_ n: Int) -> Int { lock.withLock { count += max(n, 1); return count } }
}

/// Prints new activity events as `HH:mm:ss [company-slug] text`.
final class EventPrinter: @unchecked Sendable {
    private let store: Store
    private var lastId: Int64
    /// Notices already printed by this process. Printing never marks anything: delivery belongs to the app.
    private var lastNoticeId: Int64 = 0
    private var printedAsks = Set<String>()
    private var slugs: [String: String] = [:]
    private let lock = NSLock()

    init(store: Store, startAfter: Int64) {
        self.store = store
        self.lastId = startAfter
    }

    func drain() {
        lock.lock(); defer { lock.unlock() }
        while let events = try? store.events(afterId: lastId, limit: 200), !events.isEmpty {
            for e in events {
                if slugs[e.companyId] == nil { slugs[e.companyId] = (try? store.company(id: e.companyId))?.slug ?? "?" }
                let gate = CLITextGate.of(store)
                print(gate.line("\(clock(e.createdAt, seconds: true)) [\(gate(slugs[e.companyId] ?? "?"))] \(gate(e.text))"))
                lastId = e.id ?? lastId
            }
            fflush(stdout)
        }
        drainNotices()
    }

    /// Prints each undelivered owner notice once, as `notice: [company] title: body`.
    private func drainNotices() {
        guard let notices = try? store.undeliveredNotices() else { return }
        for n in notices where (n.id ?? 0) > lastNoticeId {
            if let companyId = n.companyId, slugs[companyId] == nil { slugs[companyId] = (try? store.company(id: companyId))?.slug ?? "?" }
            let slug = n.companyId.flatMap { slugs[$0] } ?? "all"
            // A notice with no company can name any of them.
            let gate = CLITextGate.of(store)
            print(gate.line("notice: [\(n.companyId == nil ? slug : gate(slug))] \(gate(n.title)): \(gate(n.body))"))
            lastNoticeId = n.id ?? lastNoticeId
        }
        // Owner-pending asks, once each per process (read-only: the app's delivery plan owns `notifiedAt`).
        for company in (try? store.companies()) ?? [] {
            for ask in (try? store.asks(companyId: company.id, statuses: [.pendingOwner])) ?? [] where printedAsks.insert(ask.id).inserted {
                let gate = CLITextGate.of(store)
                print(gate.line("notice: [\(gate(company.slug))] \(ask.ref) \(ask.kind.title) waits for you: \(cliShownTitle(store, ask))"))
            }
        }
        fflush(stdout)
    }
}
