import Foundation
import BrahmaCore
import BrahmaEngineClient

/// One Settings › Engine row as drawn.
public struct ShownEngineRow: Equatable, Sendable {
    public var label: Shown
    public var value: Shown
}

/// Settings › Engine (Plan R Task 19) as drawn: the service's state, its holds, its doctor and canary, the LaunchAgent, and
/// the log's last lines. Every text the service supplied goes through the app-wide gate (any company's stored value may be in
/// it); every other word is the engine's.
public struct ShownEngineSettings: Equatable, Sendable {
    public var state: Shown
    public var isProblem: Bool
    public var rows: [ShownEngineRow]
    public var holds: [ShownEngineRow]
    /// The last action's failure.
    public var problem: Shown?
    /// Ruling 9: the LaunchAgent names another `brahma` that exists; the owner chooses.
    public var repoint: Shown?
    public var installer: InstallerStatus?
    public var autostart: Bool
    public var working: Bool
    public var isRunning: Bool
    public var canInstall: Bool { installer == .notInstalled }
    public var canUninstall: Bool { installer == .installed || installer == .loaded || installer == .disabledByUser }
    public var logLines: [Shown]
    /// Fix-check: an action asked while work runs: "wait for them to finish, or interrupt them" (a stop: what it interrupts).
    public var question: Shown? = nil
    /// The action `question` is about.
    public var pendingAction: EngineAction? = nil
    /// An action waiting for running work to finish.
    public var waiting: Shown? = nil
    /// The owner kept the LaunchAgent's program (review M1): `repoint` says which, and only this app's engine is offered.
    public var repointKept = false
    /// That program is gone or cannot be run (review P1): `repoint` says so, and only this app's engine is offered.
    public var repointGone = false
}

extension EngineStatus {
    /// The state in engine words; the service's own texts (a failure, a suspension's reason) through `gate`.
    func shown(gate: DisplayGate) -> Shown {
        switch self {
        case .starting: .engine("Starting")
        case .service: .engine("Running")
        case .suspended(let reason): gate.line("Paused for an owner command: \(reason)", max: 400)
        case .waitingForLock(let pid): EngineHeldText.state(pid: pid)
        case .stopping: .engine("Stopping")
        case .stopped: .engine("Stopped")
        case .updatePending: .engine("Updating: running work finishes, then the engine restarts on this version")
        case .olderElsewhere(kept: false):
            .engine("An older Brahma engine from another copy of Brahma is running: choose in Engine settings which one runs")
        case .olderElsewhere(kept: true): .engine("Running the older Brahma engine you kept, from another copy of Brahma")
        case .newerEngine: .engine("A newer Brahma engine is running: update this app")
        case .otherBuild: .engine("Another build of Brahma runs the engine: Restart runs this version")
        case .crashLoop: .engine("Stopped after repeated crashes; Recheck starts it again")
        case .failed(let why): gate.line("Failed: \(why)", max: 400)
        }
    }

    var isProblem: Bool {
        switch self {
        case .failed, .crashLoop, .stopped, .newerEngine, .otherBuild: true
        // Kept by the owner (review M1): their choice, not a problem.
        case .olderElsewhere(let kept): !kept
        case .starting, .service, .suspended, .waitingForLock, .stopping, .updatePending: false
        }
    }
}

extension InstallerStatus {
    var shown: Shown {
        switch self {
        case .notInstalled: .engine("Not installed: Brahma starts the engine while it is open")
        case .installed: .engine("Installed")
        case .loaded: .engine("Installed and loaded")
        case .disabledByUser: .engine("Turned off in System Settings › Login Items; Brahma starts the engine itself")
        case .unmanaged: .engine("Not used for this data home (unmanaged)")
        }
    }
}

extension AppModel {
    /// Settings › Engine, or nil without a connection.
    public var engineSettings: ShownEngineSettings? {
        guard let engine else { return nil }
        let gate = appWideGate
        var rows: [ShownEngineRow] = []
        var holds: [ShownEngineRow] = []
        if let report = engine.report {
            rows.append(ShownEngineRow(label: .engine("Process"), value: .engine("pid \(Int(report.pid))")))
            rows.append(ShownEngineRow(label: .engine("Build"), value: gate.line("\(report.build.version) (\(report.build.build))", max: 120)))
            rows.append(ShownEngineRow(label: .engine("Started"), value: .engine("\(report.startedAt, format: .dateTime.month().day().hour().minute())")))
            let running = report.runningByCompany.values.reduce(0, +)
            rows.append(ShownEngineRow(label: .engine("Running turns"), value: .engine("\(running)")))
            if let doctor = report.doctor {
                rows.append(ShownEngineRow(label: .engine("Doctor"),
                                           value: .engine("\(doctor.passed) passed, \(doctor.warned) warnings, \(doctor.failed) failed")))
            }
            if let toolPath = report.toolPath {
                rows.append(ShownEngineRow(label: .engine("Tools PATH"), value: gate.line(toolPath.detail, max: 400)))
            }
            if let canary = report.canary {
                let when = canary.at.map { " " + $0.formatted(.dateTime.month().day().hour().minute()) } ?? ""
                rows.append(ShownEngineRow(label: .engine("Sandbox canary"),
                                           value: gate.line((canary.passed ? "passed" : "failed") + when
                                                            + (canary.detail.isEmpty ? "" : ": " + canary.detail), max: 400)))
            }
            if !report.secretsHeldNames.isEmpty {
                rows.append(ShownEngineRow(label: .engine("Secrets it can't read"), value: .engine("\(report.secretsHeldNames.count)")))
            }
            holds = report.holds.map { ShownEngineRow(label: gate.line($0.kind, max: 80), value: gate.line($0.detail, max: 400)) }
        }
        if let installer = engine.installerStatus {
            rows.append(ShownEngineRow(label: .engine("Login service"), value: installer.shown))
            if installer != .unmanaged {
                rows.append(ShownEngineRow(label: .engine("Starts at login"), value: engine.autostart ? .engine("On") : .engine("Off")))
            }
        }
        // Review M1. A service that answers is running whatever its build: Restart and Stop are offered.
        let running: Bool = switch engine.status {
        case .service, .olderElsewhere, .otherBuild: true
        default: false
        }
        // Another build, and the LaunchAgent names another program: Restart could start either (`restartService` refuses),
        // so the line names what does run this version.
        let state: Shown = engine.status == .otherBuild && engine.repointCandidate != nil
            ? .engine("Another build of Brahma runs the engine: Use this app's engine, below, runs this version")
            : engine.status.shown(gate: gate)
        let kept = engine.keptRecordedProgram, gone = engine.repointCandidateGone
        var settings = ShownEngineSettings(
            state: state, isProblem: engine.status.isProblem, rows: rows, holds: holds,
            problem: engine.problem.map { gate.line($0, max: 600) },
            repoint: engine.repointCandidate.map {
                gone ? gate.line("The login service's engine (\($0.path)) is gone or can't be run. Use this app's engine instead?", max: 600)
                    : kept ? gate.line("You kept the login service's engine: \($0.path). Restart starts that one again.", max: 600)
                    : gate.line("The login service runs \($0.path). Use this app's engine instead?", max: 600)
            },
            installer: engine.installerStatus, autostart: engine.autostart, working: engine.working,
            isRunning: running, logLines: engineLogLines.map { gate.line($0, max: 400) },
            question: engine.pending?.question.map { gate.line($0, max: 200) }, pendingAction: engine.pending?.action,
            waiting: engine.waitingForWork.map {
                $0 == 1 ? .engine("Waiting for 1 turn or other work to finish first; nothing new starts meanwhile.")
                    : .engine("Waiting for \($0) turns or other work to finish first; nothing new starts meanwhile.")
            })
        settings.repointKept = kept && engine.repointCandidate != nil
        settings.repointGone = gone && engine.repointCandidate != nil
        return settings
    }

    /// Reads the service's log tail again (off the main actor) for Settings › Engine.
    public func refreshEngineLog() async {
        let paths = self.paths
        engineLogLines = await Task.detached { EngineConnection.logTail(paths: paths, maxLines: 200) }.value
    }

    /// Plan G11: a suspension's reason, gated (the service's text).
    public var shownEngineSuspension: Shown? {
        guard case .suspended(let reason)? = engine?.status else { return nil }
        return appWideGate.line(reason, max: 400)
    }
}
