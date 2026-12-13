import AppKit
import Foundation
import os
import BrahmaCore
import BrahmaAppModel
import BrahmaKeychain

struct BootError: Error {
    var path: String
    var message: String
    /// The first row of a failed `PRAGMA integrity_check`: the database was not opened (the view offers a restore).
    var integrityProblem: String? = nil
    /// DB1-R16 wave: the database's schema is not this build's (a newer Brahma wrote it, or a migration is pending this process
    /// does not run): the view offers to stop the agents another engine still runs (`EmergencyStop.signalWithoutDatabase`).
    var schemaMismatch = false
}

/// What a successful boot produced: the model and the owner-key store resolved for this data home (the Keychain,
/// or the dev/demo file store when `BRAHMA_OWNER_KEY_STORE=file`, never for the default data home).
struct Booted {
    let model: AppModel
    let ownerKeyStore: any OwnerKeyStore
    /// The secrets vault (the Keychain, or a dev/demo home's file store with `BRAHMA_SECRET_STORE`, never for the default home).
    let secretVault: any SecretVault
}

/// Resolves the helper binaries the embedded engine needs.
enum EngineSetup {
    @MainActor
    static func resolveTools() -> Result<EngineTools, EngineSetupError> {
        // B9: the bare name `claude` (resolved through ToolPaths at each start) or the owner's absolute BRAHMA_CLAUDE.
        let claude: String
        switch ToolLocator.claude(environment: ProcessInfo.processInfo.environment) {
        case .success(let found): claude = found
        case .failure(let problem): return .failure(problem)
        }
        let bundle = Bundle.main.bundleURL
        guard let helper = ToolLocator.mcpHelper(appBundle: bundle, executable: Bundle.main.executableURL ?? bundle) else {
            return .failure(.helperMissing(path: bundle.appending(path: "Contents/Helpers/brahma").path))
        }
        return .success(EngineTools(claudePath: claude, mcpExecutable: helper))
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let boot: Result<Booted, BootError>
    /// The model, when boot succeeded.
    var model: AppModel? { if case .success(let booted) = boot { return booted.model } else { return nil } }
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
    /// Set once the bounded engine stop has begun; later quit requests wait on it instead of exiting early.
    private(set) var quitting = false
    /// SIGTERM and SIGINT received so far (coalesced deliveries counted each): the first quits, the second forces the exit.
    private var quitSignals = 0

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
        boot = AppDelegate.makeBoot()
        super.init()
        AppDelegate.current = self
    }

    private static let log = Logger(subsystem: "dev.brahma.app", category: "startup")

    /// Picks the owner-key store, then opens the database like the CLI's `openStore()`. A refused store choice is a
    /// startup error, never a silent fallback to another store.
    private static func makeBoot() -> Result<Booted, BootError> {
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
        // Plan S step 0: the data home is never a source tree; refused before anything is created.
        if let why = SourceTreeGuard.refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME") {
            return .failure(BootError(path: paths.home.path, message: why))
        }
        do {
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            // Before anything opens (and migrates) the database: a damaged one is restored from a snapshot, not run on.
            if FileManager.default.fileExists(atPath: paths.database.path) {
                let rows = BackupService.integrity(of: paths.database)
                if rows != ["ok"] {
                    let first = rows.first ?? "unknown"
                    return .failure(BootError(path: paths.database.path, message: "database check failed (\(first))", integrityProblem: first))
                }
            }
            let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) {
                FileHandle.standardError.write(Data(($0 + "\n").utf8))
            }
            let store = try Store(path: paths.database.path, catalog: catalog, backupsDir: paths.backupsDir, migrations: .apply)
            // Plan S step 0: nor is the workspaces folder (the company workspaces the database lists are its only checkouts).
            do { try SourceTreeGuard.validate(paths: paths, workspacePaths: try store.companies().map(\.workspacePath)) } catch {
                return .failure(BootError(path: paths.workspaces.path, message: "\(error)"))
            }
            // B9 (Ruling S-c1): the engine's tools, with every company workspace and the data home as forbidden roots, before
            // anything in the app can run git (the merge panel, diffs) or look for claude; nothing is looked up before this.
            // The login shell's PATH replaces this install once it is in (`applicationDidFinishLaunching`).
            ToolLocator.installEngineTools(paths: paths, store: store)
            // Owner writes from the app fail closed until the secrets are loaded: a non-interactive load now (it cannot prompt
            // or block on a dialog); the engine retries in the background, and the banner's Load secrets asks the owner.
            // `logFailures: false`: the engine logs failures and writes the hold notice; the banner reflects the store's state.
            if store.secretsHeld { _ = try? store.reloadRedactorIfNeeded(vault: secrets.vault, logFailures: false) }
            let model = AppModel(store: store, paths: paths, secretVault: secrets.vault)
            model.ownerSecretVault = ownerSecrets.vault
            let warnings = [selection.warning, secrets.warning].compactMap { $0 }
            for warning in warnings {
                // stderr is invisible to a Finder launch: also the unified log and the window's banner.
                FileHandle.standardError.write(Data("brahma: \(warning)\n".utf8))
                log.warning("\(warning, privacy: .public)")
            }
            if !warnings.isEmpty { model.setStartupNotice(warnings.joined(separator: "; ")) }
            return .success(Booted(model: model, ownerKeyStore: selection.store, secretVault: secrets.vault))
        } catch let error as StoreError {
            var mismatch = false
            switch error {
            case .newerSchema, .migrationPending: mismatch = true
            default: break
            }
            return .failure(BootError(path: paths.database.path, message: "\(error)", schemaMismatch: mismatch))
        } catch {
            return .failure(BootError(path: paths.database.path, message: "\(error)"))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A dead agent pipe must surface as an error, not kill the app; Ctrl-C and `kill` quit gracefully.
        signal(SIGPIPE, SIG_IGN)
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            // The first signal quits (the bounded engine stop); a second one, during that stop or coalesced with the first,
            // forces the exit (Task 9c). `source` is held for the app's life, so the capture is no leak.
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.quitSignals += Int(min(max(source.data, 1), 1000))
                    // A signal during a ⌘Q-started stop is the owner's second quit request too (fix round 1, M7).
                    if self.quitting || self.quitSignals > 1 { self.forceQuit() } else { AppDelegate.requestQuit() }
                }
            }
            source.resume()
            signalSources.append(source)
        }
        // Closing the main window leaves the app and engine running in the menu bar; the Dock icon goes away.
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        switch boot {
        case .success(let booted):
            let model = booted.model
            let options = self.options
            // The live map reloads the redactor from this engine's vault too (`AppModel.mapVault`), so a secret set while the
            // engine is not running here (a terminal `brahma run` owns it) is still redacted on the map.
            let engine = EngineHost(paths: model.paths, store: model.store, ownerKeyStore: booted.ownerKeyStore,
                                    secretVault: booted.secretVault)
            model.engine = engine
            // After a restore the model has a new store: the engine is rebuilt on it.
            model.restartEngine = { [weak model, ownerKeyStore = booted.ownerKeyStore, secretVault = booted.secretVault] store in
                guard let model else { return nil }
                let engine = EngineHost.rebuilt(paths: model.paths, store: store, ownerKeyStore: ownerKeyStore, secretVault: secretVault)
                // The restored store's companies are the forbidden roots now (B9, Ruling S-c1).
                ToolLocator.installEngineTools(paths: model.paths, store: store)
                await engine.start(tools: EngineSetup.resolveTools())
                return engine
            }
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
                    ToolLocator.mergePath(login: ToolLocator.loginShellPath(shell: env["SHELL"] ?? "/bin/zsh"),
                                          current: env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
                }.value
                setenv("PATH", merged, 1)
                // Re-installed from the merged PATH (it replaces the launch install, so a claude only the login shell finds is
                // seen without a relaunch, N1), before the tools are resolved for the engine.
                ToolLocator.installEngineTools(paths: model.paths, store: model.store)
                await engine.start(tools: EngineSetup.resolveTools())
                Harness.runIfRequested(options: options, model: model)
            }
        case .failure(let error):
            if options.snapshotPath != nil {
                Harness.snapshotFail("store \(error.message)")
            } else if options.smokeTest {
                Harness.finishFail("store \(error.message)")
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
    nonisolated static func requestQuit() {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                // A second ⌘Q / menu Quit / SIGTERM while the engine is stopping changes nothing.
                if AppDelegate.current?.quitting == true { return }
                NSApp.terminate(nil)
            }
        }
    }

    /// A second SIGTERM or SIGINT (Task 9c): the owner wants the app gone now. When this app is the engine, every process group
    /// it recorded is killed (turns, checks, merges, previews, its litestream), in-flight turns are recorded interrupted
    /// (`EngineHost.forceStop`); when it is not (a terminal engine owns the processes, or none started), nothing is signalled.
    /// Either way the process exits at once, without waiting out the bounded stop. Only engine-written text is logged.
    func forceQuit() -> Never {
        let killed = model?.engine?.forceStop()
        let what = killed.map { "\($0.groups.terminated.count) process group(s) signalled\($0.litestream.map { "; \($0)" } ?? "")" }
            ?? "not the engine here, nothing signalled"
        FileHandle.standardError.write(Data("brahma: second quit request: \(what); exiting now\n".utf8))
        exit(0)
    }

    /// Quit pauses the engine: in-flight turns are interrupted (their agents return to ready) and the
    /// next launch resumes them. Company status is never written.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Re-entered (e.g. the app menu's ⌘Q) while the stop runs: the pending reply below completes the quit.
        if quitting { return .terminateLater }
        guard let model else { return .terminateNow }
        model.stopPolling()
        guard let engine = model.engine, engine.status == .embedded || engine.status == .starting else {
            return .terminateNow
        }
        quitting = true
        Task { @MainActor in
            await engine.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
