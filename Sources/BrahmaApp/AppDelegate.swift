import AppKit
import Foundation
import os
import BrahmaCore
import BrahmaAppModel
import BrahmaService
import BrahmaEngineClient
import BrahmaKeychain

/// What a successful boot produced: the model and the owner-key store resolved for this data home (the Keychain,
/// or the dev/demo file store when `BRAHMA_OWNER_KEY_STORE=file`, never for the default data home).
struct Booted {
    let model: AppModel
    let ownerKeyStore: any OwnerKeyStore
    /// The secrets vault (the Keychain, or a dev/demo home's file store with `BRAHMA_SECRET_STORE`, never for the default home).
    let secretVault: any SecretVault
}

/// Resolves the helper binaries: `Contents/Helpers/brahma` is the program the engine service runs (Plan R Task 19).
enum EngineSetup {
    /// The `brahma` the engine service runs: the bundle's helper (or, unbundled, the one beside this executable).
    @MainActor
    static func serviceProgram() -> URL? {
        let bundle = Bundle.main.bundleURL
        return ToolEnvironment.mcpHelper(appBundle: bundle, executable: Bundle.main.executableURL ?? bundle,
                                         isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
            .map { URL(fileURLWithPath: $0) }
    }

    /// This app's build (`BuildInfo`), as it says it in `Hello`.
    static var build: BuildStamp { BuildStamp(version: BuildInfo.version, build: BuildInfo.stamp) }

    /// The LaunchAgent for this data home (Plan R Task 17). Under `BRAHMA_ENGINE_UNMANAGED=1` (scripts, smoke runs; refused for
    /// the default home and workspaces, ruling 9, checked at boot) one that never reads `~/Library/LaunchAgents` nor runs
    /// `launchctl`. Made after the login shell's `PATH` is in, so the plist pins the `claude` that `PATH` finds (ruling 23).
    static func installer(paths: BrahmaPaths, environment: [String: String] = ProcessInfo.processInfo.environment) -> ServiceInstaller {
        if environment[UnmanagedLauncher.environmentSwitch] == "1" { return UnmanagedLauncher.noLaunchd(paths: paths, environment: environment, role: .app) }
        return ServiceInstaller(paths: paths, environment: environment, role: .app)
    }

    /// `installer` before the launch's `PATH` merge (the boot's LaunchAgent check and re-point, review B1): its environment's
    /// `PATH` is the login shell's merged in, as the launch sets it later. Blocking (it runs the login shell).
    static func loginInstaller(paths: BrahmaPaths) -> ServiceInstaller {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ToolEnvironment.mergePath(login: ToolLocator.loginShellPath(shell: environment["SHELL"] ?? "/bin/zsh"),
                                                        current: environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        return installer(paths: paths, environment: environment)
    }
}

/// What the quick, synchronous part of the boot resolved (review B2): the store opens after the window shows.
struct BootPrep: @unchecked Sendable {
    let paths: BrahmaPaths
    let selection: PlatformOwnerKeyStore.Selection
    let secrets: PlatformSecretVault.Selection
    let ownerSecrets: PlatformSecretVault.Selection
}

/// The boot's result, observed by the windows (nil while the store opens: `StoreBoot.phase` says why).
@MainActor @Observable
final class BootBox {
    var result: Result<Booted, BootError>?
    /// The store open in progress, when the quick checks passed.
    var storeBoot: StoreBoot?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let bootBox = BootBox()
    /// The boot's result: nil while the store opens (review B2: the window shows at once, `bootBox.storeBoot`).
    var boot: Result<Booted, BootError>? { bootBox.result }
    private let prep: Result<BootPrep, BootError>
    /// The model, when boot succeeded.
    var model: AppModel? { if case .success(let booted)? = boot { return booted.model } else { return nil } }
    let options: LaunchOptions
    /// Set by `MainWindow.onAppear`; reopens the main window after the user closes it.
    var openMainWindow: (() -> Void)?
    /// Set by `MainWindow.onAppear` too; `--map-demo` opens the map window through it.
    var openMapWindow: (() -> Void)?
    /// SwiftUI wraps the adaptor, so `NSApp.delegate` is not this object; the harness reaches it here.
    static private(set) weak var current: AppDelegate?
    private var signalSources: [DispatchSourceSignal] = []
    /// Posts the Inbox banners; created at launch once the model exists.
    private var notifier: UNNotificationPoster?
    /// The quit: what it asks, what ends the question, and the reply.
    let quit = AppQuit()
    /// SIGTERM and SIGINT received so far (coalesced deliveries counted each): the first quits, the second exits at once.
    private var quitSignals = 0
    /// The next quit also stops the engine service (the menu's Stop Engine and Quit; ⌥ held while quitting).
    var stopEngineOnQuit = false
    /// A smoke run's quit stops the engine without asking.
    var smokeStopsEngine = false

    override init() {
        options = LaunchOptions.parse(CommandLine.arguments)
        // Item 20 (FW-B2): a smoke, snapshot or map-demo run never writes the owner's `dev.brahma.app` defaults. It runs only
        // as a harness copy (its own throwaway defaults domain); refused here, before any window, store or engine exists.
        if case .refuse(let why) = AppDefaults.decide(options: options, bundleIdentifier: Bundle.main.bundleIdentifier) {
            print("HARNESS REFUSED \(why)")
            fflush(stdout)
            FileHandle.standardError.write(Data("brahma: \(why)\n".utf8))
            exit(2)
        }
        // A harness launch keeps the app's own keys in memory (the scripts also give it a scratch home for AppKit's).
        if AppDefaults.isHarness(options) { AppDefaults.store = MemoryDefaults() }
        prep = AppDelegate.prepare()
        super.init()
        AppDelegate.current = self
    }

    private static let log = Logger(subsystem: "dev.brahma.app", category: "startup")

    /// The quick part of the boot (review B2), before any window: the owner-key and secret stores picked, the unmanaged
    /// switch and the source-tree guard checked, the data home made. A refused store choice is a startup error, never a
    /// silent fallback to another store.
    private static func prepare() -> Result<BootPrep, BootError> {
        // Ruling S15-R6: the owner's workspaces root canonical, as the engine reads its config at start.
        let paths = BrahmaPaths.fromEnvironment().ownerCanonical()
        let selection: PlatformOwnerKeyStore.Selection
        do { selection = try PlatformOwnerKeyStore.resolve(paths: paths) } catch {
            return .failure(BootError(path: paths.home.path, message: "\(error)"))
        }
        // Background reads (boot, the engine) never prompt; only the owner's Load secrets uses the interactive store.
        let secrets: PlatformSecretVault.Selection, ownerSecrets: PlatformSecretVault.Selection
        do {
            secrets = try PlatformSecretVault.resolve(paths: paths)
            try PlatformSecretVault.refuseMemory(secrets)
            ownerSecrets = try PlatformSecretVault.resolve(paths: paths, interactive: true)
        } catch {
            return .failure(BootError(path: paths.home.path, message: "\(error)"))
        }
        // Ruling 9: the unmanaged switch never selects the default home's service (that is the owner's LaunchAgent).
        if ProcessInfo.processInfo.environment[UnmanagedLauncher.environmentSwitch] == "1",
           let why = UnmanagedLauncher.switchRefusal(paths: paths) {
            return .failure(BootError(path: paths.home.path, message: why))
        }
        // Plan S step 0: the data home is never a source tree; refused before anything is created.
        if let why = SourceTreeGuard.refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME") {
            return .failure(BootError(path: paths.home.path, message: why))
        }
        do { try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true) } catch {
            return .failure(BootError(path: paths.home.path, message: "\(error)"))
        }
        RuleListStore.directory = RuleListStore.directory(for: paths)
        return .success(BootPrep(paths: paths, selection: selection, secrets: secrets, ownerSecrets: ownerSecrets))
    }

    /// The store open (review B2), made for `StoreBoot`: off the main actor, the integrity check first (a damaged database
    /// is restored from a snapshot, not run on), then `ClientStore.openForBoot` (Plan R Task 19, ruling 8: the engine service
    /// is the only migrator), then the workspaces' source-tree check.
    private static func makeStoreBoot(_ prep: BootPrep) -> StoreBoot {
        let paths = prep.paths, build = EngineSetup.build
        let program = EngineSetup.serviceProgram()
        // Made when needed, with the login shell's PATH (ruling 23: a plist it rewrites pins the claude that PATH finds).
        var check: (@Sendable () -> EnsureOutcome?)?
        if let program {
            check = { @Sendable () -> EnsureOutcome? in
                do { return try EngineSetup.loginInstaller(paths: paths).ensureCurrent(program: program) } catch { return nil }
            }
        }
        let installerCheck = check
        return StoreBoot(databasePath: paths.database.path, open: { progress, cancelled in
            if FileManager.default.fileExists(atPath: paths.database.path) {
                let rows = BackupService.integrity(of: paths.database)
                if rows != ["ok"] {
                    let first = rows.first ?? "unknown"
                    throw BootError(path: paths.database.path, message: "database check failed (\(first))", integrityProblem: first)
                }
            }
            let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) {
                FileHandle.standardError.write(Data(($0 + "\n").utf8))
            }
            let outcome = try ClientStore.openForBoot(path: paths.database.path, catalog: catalog, backupsDir: paths.backupsDir,
                                                      paths: paths, build: build, installer: installerCheck, cancelled: cancelled,
                                                      progress: progress)
            if case .opened(let store) = outcome {
                // Plan S step 0: nor is the workspaces folder (the company workspaces the database lists are its only checkouts).
                do { try SourceTreeGuard.validate(paths: paths, workspacePaths: try store.companies().map(\.workspacePath)) } catch {
                    throw BootError(path: paths.workspaces.path, message: "\(error)")
                }
            }
            return outcome
        }, repoint: { waitForWork, running, cancelled in
            guard let program else { throw ServiceInstallerError.invalid("this app has no engine program (Contents/Helpers/brahma is missing)") }
            let installed = EngineSetup.installer(paths: paths)
            return try EngineDrain(paths: paths, build: build, role: .app, respawns: { installed.isLoaded })
                .switchProgram(waitForWork: waitForWork, cancelled: cancelled, progress: running) {
                try EngineSetup.loginInstaller(paths: paths).install(program: program)
            }
        }, restartOnThisVersion: {
            // The owner's own choice: sent even when the launch's one automatic ask was spent.
            _ = UpgradeAsks.shared.claim()
            ClientStore.askUpgrade(paths: paths, build: build)
        }, engineInfo: {
            EngineDrain(paths: paths, build: build, role: .app).info
        }, stopEngine: {
            try EngineDrain(paths: paths, build: build, role: .app).stopNow()
        })
    }

    /// The model over the opened store (main actor): the engine's tools, the quiet secrets load, the startup notices.
    private static func makeBooted(_ prep: BootPrep, store: Store) -> Booted {
        let paths = prep.paths
        // B9 (Ruling S-c1): the engine's tools, with every company workspace and the data home as forbidden roots, before
        // anything in the app can run git (the merge panel, diffs) or look for claude; nothing is looked up before this.
        // The login shell's PATH replaces this install once it is in (`applicationDidFinishLaunching`).
        ToolLocator.installEngineTools(paths: paths, store: store)
        // Owner writes from the app fail closed until the secrets are loaded: a non-interactive load now (it cannot prompt
        // or block on a dialog); the engine retries in the background, and the banner's Load secrets asks the owner.
        // `logFailures: false`: the engine logs failures and writes the hold notice; the banner reflects the store's state.
        if store.secretsHeld { _ = try? store.reloadRedactorIfNeeded(vault: prep.secrets.vault, logFailures: false) }
        // What the owner saves in the app is stored by the bundled `brahma`, so it is the engine's item from the start.
        let helper = OwnerHelper(program: EngineSetup.serviceProgram(), paths: paths)
        let vault = prep.secrets.saving(through: helper)
        let model = AppModel(store: store, paths: paths, secretVault: vault)
        model.ownerSecretVault = prep.ownerSecrets.saving(through: helper)
        let warnings = [prep.selection.warning, prep.secrets.warning].compactMap { $0 }
        for warning in warnings {
            // stderr is invisible to a Finder launch: also the unified log and the window's banner.
            FileHandle.standardError.write(Data("brahma: \(warning)\n".utf8))
            log.warning("\(warning, privacy: .public)")
        }
        if !warnings.isEmpty { model.setStartupNotice(warnings.joined(separator: "; ")) }
        return Booted(model: model, ownerKeyStore: prep.selection.store, secretVault: vault)
    }

    /// Runs the store open and hands the model over (or the error), then what a launch does with it.
    private func runBoot() async {
        switch prep {
        case .failure(let error):
            finishBoot(.failure(error))
        case .success(let prep):
            let storeBoot = Self.makeStoreBoot(prep)
            bootBox.storeBoot = storeBoot
            await storeBoot.run()
            await storeBoot.finished()
            switch storeBoot.outcome {
            case .success(let store)?: finishBoot(.success(Self.makeBooted(prep, store: store)))
            case .failure(let error)?: finishBoot(.failure(error))
            case nil: break
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A dead agent pipe must surface as an error, not kill the app; Ctrl-C and `kill` quit gracefully.
        signal(SIGPIPE, SIG_IGN)
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            // The first signal quits, the engine service left running; while the owner is asked about stopping it, it ends the
            // question the same way. A second one exits at once (`QuitFlow.signalled`).
            // `source` is held for the app's life, so the capture is no leak.
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.quitSignals += Int(min(max(source.data, 1), 1000))
                    // A signal during a ⌘Q-started stop is the owner's second quit request too (fix round 1, M7).
                    switch self.quit.flow.signalled(total: self.quitSignals) {
                    case .quit: AppDelegate.requestQuit(for: .signal)
                    case .goOn: break
                    case .force: self.forceQuit()
                    }
                }
            }
            source.resume()
            signalSources.append(source)
        }
        // Closing the main window leaves the app and engine running in the menu bar; the Dock icon goes away.
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        // Review B2: the window is up; the store opens off the main actor and the model is handed over when it is.
        Task { @MainActor in await runBoot() }
    }

    /// The boot's end: the result goes to the windows, then a launch's work on the model (or the harness's failure line).
    private func finishBoot(_ result: Result<Booted, BootError>) {
        bootBox.result = result
        switch result {
        case .success(let booted):
            let model = booted.model
            let options = self.options
            let notifier = UNNotificationPoster(model: model)
            notifier.openMainWindow = { [weak self] in self?.openMainWindowFromMenu() }
            // Smoke and snapshot runs must never raise the system permission dialog.
            notifier.start(prompt: !options.smokeTest && options.snapshotPath == nil)
            self.notifier = notifier
            Task { @MainActor in
                await model.load()
                model.startPolling()
                // The demo controller is installed after the load (which may have made a live one) and before any panel
                // mounts, so `ensureMapController()` hands the demo out.
                if options.mapDemo || options.mapBench != nil { launchMapDemo(model: model, options: options) }
                // A Finder launch has a bare PATH; the login shell's PATH is where `claude` and the agents' tools live.
                let env = ProcessInfo.processInfo.environment
                let merged = await Task.detached {
                    ToolEnvironment.mergePath(login: ToolLocator.loginShellPath(shell: env["SHELL"] ?? "/bin/zsh"),
                                          current: env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
                }.value
                setenv("PATH", merged, 1)
                // Re-installed from the merged PATH (it replaces the launch install, so a claude only the login shell finds is
                // seen without a relaunch, N1), before the tools are resolved for the engine.
                ToolLocator.installEngineTools(paths: model.paths, store: model.store)
                // Plan R Task 19: the app is a client of the engine service. It connects first, then checks the LaunchAgent and
                // starts the service when none answers (ruling 8, 9).
                let paths = model.paths, build = EngineSetup.build
                let engine = EngineConnection(paths: paths, client: LiveEngineClient(paths: paths, build: build),
                                              installer: EngineSetup.installer(paths: paths), program: EngineSetup.serviceProgram(),
                                              build: build, ownerKeyStore: booted.ownerKeyStore,
                                              ownerKey: { try? OwnerProofKey.fromFile(paths: paths) })
                model.engine = engine
                engine.start()
                if options.smokeStopEngineOnQuit { (self.stopEngineOnQuit, self.smokeStopsEngine) = (true, true) }
                Harness.runIfRequested(options: options, model: model)
            }
        case .failure(let error):
            if options.snapshotPath != nil {
                Harness.snapshotFail("store \(String(describing: error))")
            } else if options.smokeTest {
                Harness.finishFail("store \(String(describing: error))")
            }
        }
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        let id = window.identifier?.rawValue ?? ""
        if id.hasPrefix("map") { model?.mapWindowClosed() }
        guard id.hasPrefix("main") else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// `--map-demo`: the deterministic synthetic company (read-only: no write actions, clicks never change the selection)
    /// replaces the map's controller, and the map window opens as soon as the main window has registered how to open it.
    private func launchMapDemo(model: AppModel, options: LaunchOptions) {
        model.installMapController(MapController(source: .synthetic(agents: options.mapDemoAgents, rate: 50, seed: 42)))
        Task { @MainActor [weak self] in
            let deadline = AwakeTime.deadline(after: .seconds(20))
            while self?.openMapWindow == nil, AwakeTime.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            guard let open = self?.openMapWindow else { return }
            open()
            NSApp.activate()
        }
    }

    /// The emergency stop's confirmation from the menu bar extra (an NSMenu cannot host a SwiftUI alert): true to stop.
    func confirmEmergencyStop() -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Stop everything?"
        alert.informativeText = EmergencyStop.confirmText
        alert.addButton(withTitle: "Stop everything")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Resume, from the banner or the menu bar. After a restore that has not finished it asks once more, in the banner's words.
    func resumeAfterStop(_ model: AppModel) {
        if let question = model.shownUnfinishedRestore {
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Resume although a restore has not finished?"
            alert.informativeText = question.text
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Resume anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task { await model.resumeAfterStop() }
    }

    /// Brings the main window back (and the Dock icon) after it was closed into the menu bar.
    func openMainWindowFromMenu() {
        NSApp.setActivationPolicy(.regular)
        openMainWindow?()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindowFromMenu()
        return true
    }

    /// `terminate` blocks in a nested run loop while `applicationShouldTerminate` answers `.terminateLater`. Called
    /// from a main-queue block (a dispatch signal handler, a main-actor task) it would starve the very main-actor
    /// task that stops the engine and replies, so it is issued from a run-loop source instead.
    /// `request`: what quits (a signal); nil, the owner.
    nonisolated static func requestQuit(for request: QuitRequest? = nil) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                guard let delegate = AppDelegate.current else { return NSApp.terminate(nil) }
                delegate.quit.terminate(for: request)
            }
        }
    }

    /// A second SIGTERM or SIGINT: the owner wants the app gone now. The app runs no engine (the service's turns are the
    /// service's, and `brahma stop` stops them), so nothing is signalled; the process exits at once.
    func forceQuit() -> Never {
        FileHandle.standardError.write(Data("brahma: second quit request; exiting now (the engine service is not stopped)\n".utf8))
        exit(0)
    }

    /// The menu's Stop Engine and Quit.
    func stopEngineAndQuit() {
        stopEngineOnQuit = true
        AppDelegate.requestQuit()
    }

    /// Quit leaves the engine service running (RQ1): agents keep working, and the next launch connects to it. The owner's ⌥ Quit
    /// (or Stop Engine and Quit) asks first when work runs (Cancel keeps the app open), then asks the service to stop
    /// (`Shutdown(now)`: its own bounded stop, turns recorded interrupted) and waits at most 15 s for the reply; the app then
    /// quits anyway, leaving the service to finish or to launchd (ruling 18; it never kills it: that is `brahma engine kill`).
    /// A logout, restart or shutdown, another program's quit (an updater) and a signal are never asked about (`QuitFlow`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        model.stopPolling()
        guard let engine = model.engine else { return .terminateNow }
        return quit.shouldTerminate(sender, stopChosen: stopEngineOnQuit, unattended: smokeStopsEngine, hooks: AppQuit.Hooks(
            question: { await engine.runningWork().stopQuestion },
            stopEngine: { await engine.shutdown(timeout: .seconds(15)) },
            close: { await engine.close() },
            calledOff: { [self] in
                stopEngineOnQuit = false
                model.startPolling()
            }))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

extension AppDelegate {
    /// The menu bar summary, or nil when the store failed to open.
    var menuBarSummary: MenuBarSummary? {
        if let model { return model.menuBar }
        return nil
    }
}
