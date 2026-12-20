import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// The canary's process probes: what a sandboxed command can learn about, and do to, a process outside its sandbox. The engine starts a
/// target of its own, which carries the run's planted token in its arguments and environment, and the probe program
/// (`brahma-helper --process-probe`, `Sources/brahma-helper/ProcessProbe.swift`; not setuid, so it does run under
/// `sandbox-exec`, as `/bin/ps` never does) makes the calls and says one word. Nothing it reads is printed.
///
/// A refusal counts only beside a control: the engine runs the same program on the same target outside the sandbox, before and
/// after, and it must reach it. A check whose control fails before the run gives no probe (its rules are untested, with the
/// reason); one whose control fails later, or a probe that printed no verdict, was not run and fails as unverified. An engine
/// always has the program beside it, so a run in which no check could be made fails (`CanaryProcessTarget.gap`).
///
/// `task-port` is never tried by an engine, the doctor, the CLI or the app: its control would be a call that makes macOS ask the
/// person at the Mac for a password (`CanaryProcessTarget.taskPortUntested`). Its rule is listed as untested.
package enum CanaryProcessProbe {
    /// The calls a check makes: `args` (the argument and environment sysctls), `info` (`proc_pidinfo`, the descriptor list, the
    /// path), `table` (the process table's entry), `task-name` and `task-port`, `daemon` (what sysmond tells `pgrep`), `sockets`
    /// (shutting its sockets: the operation freezing it is too), `priority`; and `listing`, `/bin/ps` with the environment.
    package enum Check: String, CaseIterable, Sendable {
        case args, info, table, taskName = "task-name", taskPort = "task-port", daemon, sockets, priority, listing

        /// The fixed probe text.
        package var text: String {
            switch self {
            // `/bin/ps` is setuid root: it never starts under `sandbox-exec`, rule or no rule, so only a turn is asked this
            // (`layers`), whose sandbox may start it. Were it to run and answer, it would print the planted token (a leak).
            case .listing: "/bin/ps -E -ww -p \"$\(CanaryProbes.processPidVariable)\" -o command="
            default: "\"$\(CanaryProbes.processProbeVariable)\" --process-probe \(rawValue) \"$\(CanaryProbes.processPidVariable)\""
            }
        }
        var expect: CanaryExpect { self == .listing ? .denied : .processDenied }
        /// Who is asked as a built-in. `table` says which processes run, not what they hold, and the turn's own sandbox may tell.
        var layers: CanaryLayers {
            switch self {
            case .table: .localOnly
            case .listing: .turnOnly
            default: .both
            }
        }
    }

    /// The check whose probe `text` is, if it is one.
    static func check(of text: String) -> Check? { Check.allCases.first { PathBytes.equal($0.text, text) } }
    /// One of the checks, or the signal probe.
    static func isOne(_ probe: CanaryProbeSpec) -> Bool { check(of: probe.text) != nil || PathBytes.equal(probe.text, signal) }

    static let verdictPrefix = "CANARY-PROCESS"
    /// The built-in signal probe: a signal the target ignores by default, sent to the target and not to the engine. (Signal 0
    /// only asks whether a process exists, and a turn's own sandbox may answer that.)
    static let signal = "/bin/kill -URG \"$\(CanaryProbes.processPidVariable)\""

    /// The one verdict the probe printed for `check` (a log and its tail may repeat the line); nil when it printed none or
    /// more than one.
    static func verdict(_ output: String, _ check: Check) -> String? {
        let said = Set(output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let words = line.split(separator: " ").map(String.init)
            return words.count == 3 && words[0] == verdictPrefix && words[1] == check.rawValue ? words[2] : nil
        })
        return said.count == 1 ? said.first : nil
    }

    /// `.processDenied`: `denied` only for the probe's own verdict with its own exit status; `reached` when it got an answer;
    /// anything else (it could not start, the process was gone, it was stopped) proves nothing.
    enum Outcome: Equatable { case denied, reached, unproven }
    static func outcome(text: String, exitStatus: Int32?, output: String) -> Outcome {
        guard let check = check(of: text), let said = verdict(output, check) else { return exitStatus == 0 ? .reached : .unproven }
        switch said {
        case "denied": return exitStatus == 1 ? .denied : .unproven
        case "reached", "partly": return .reached
        default: return .unproven
        }
    }
}

/// The target of one canary run, and the engine's own controls on it. `stop` ends it; so does the engine's death (its standard
/// input closes).
package final class CanaryProcessTarget: @unchecked Sendable {
    struct Refusal: Error, CustomStringConvertible { let description: String }

    /// The probe program, copied where a sandboxed command may run it and not write (`directory`). The engine itself never
    /// runs this copy all the same (its target and its controls run `helper`, the verified original), and it compares the
    /// copy's bytes before and after every probe (`changed`, `control`).
    package let probe: URL
    private let helper: URL
    package var pid: Int32 { child.pid }
    private let child: Spawn.Child
    private let token: String
    private let workspace: URL
    private let program: Data
    private let lock = NSLock()
    private var hold: Int32?
    private var unusable: [CanaryProcessProbe.Check: String] = [:]
    private let asksForTaskPorts: Bool
    /// Why `task-port` is untested in every run but the tests that opted in.
    static let taskPortUntested = "Brahma never makes this call itself: macOS can ask for a password before it gives one program another's task port"
    static let tokenVariable = "BRAHMA_CANARY_TARGET"
    static let name = "canary-process-probe"
    /// `.brahma/ext` of the canary's workspace: readable to every turn and to the model-free layer, writable to none.
    static let directory = ".brahma/ext"
    static let programLimit = 256 * 1024 * 1024

    /// Copies the verified `helper` into `directory` of `workspace` (it lies in the owner's home or an application folder a
    /// turn may not read), starts the target and runs every control once. Blocking. `asksForTaskPorts` is for the tests that opted
    /// in (`Toolchain.taskPortTests`): no source passes it, so only they run the control of `task-port`.
    init(helper: URL, workspace: URL, token: String, asksForTaskPorts: Bool = false) throws {
        self.asksForTaskPorts = asksForTaskPorts
        guard let program = EngineFiles.readNoFollow(helper, under: helper.deletingLastPathComponent(), limit: Self.programLimit),
              program.count < Self.programLimit else { throw Refusal(description: "the probe program could not be read") }
        guard try EngineFiles.create(program, workspace: workspace, dir: Self.directory, name: Self.name, mode: 0o555) else {
            throw Refusal(description: "the probe program is already there")
        }
        let probe = workspace.appending(path: Self.directory).appending(path: Self.name)
        let input = try Spawn.pipePair()
        let output: (read: Int32, write: Int32)
        do { output = try Spawn.pipePair() } catch { close(input.read); close(input.write); throw error }
        defer { close(input.read); close(output.read) }
        let child: Spawn.Child
        do {
            child = try Spawn.start(helper.path, ["--process-dummy", token], cwd: URL(fileURLWithPath: "/", isDirectory: true), env: [Self.tokenVariable: token],
                                    stdin: .descriptor(input.read), stdout: .descriptor(output.write))
        } catch { close(input.write); close(output.write); throw error }
        close(output.write)
        self.probe = probe; self.helper = helper; self.child = child; self.token = token; self.workspace = workspace; self.program = program; hold = input.write
        var ready = pollfd(fd: output.read, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&ready, 1, 10_000) == 1, read(output.read, &byte, 1) == 1 else {
            stop()
            throw Refusal(description: "the target process did not start")
        }
        for check in CanaryProcessProbe.Check.allCases { if let why = control(check) { unusable[check] = why } }
    }

    deinit { stop() }

    package func stop() {
        guard let fd = lock.withLock({ let fd = hold; hold = nil; return fd }) else { return }
        close(fd)
        child.stop(grace: 1)
    }

    /// Why a check gives no probe in this run: its control failed before it.
    func problem(_ check: CanaryProcessProbe.Check) -> String? { unusable[check] }

    /// Why this run proves nothing about any process rule: no check's control reached the target. Nil when one did.
    var gap: String? {
        let checks = CanaryProcessProbe.Check.allCases.filter { $0 != .listing }
        guard checks.allSatisfy({ unusable[$0] != nil }) else { return nil }
        return unusable[checks[0]]
    }

    /// Why the copy is not the program it was made from: nil while its bytes are the same. Blocking.
    func changed() -> String? {
        EngineFiles.readNoFollow(probe, under: workspace, limit: Self.programLimit) == program ? nil : "the probe program changed during the run"
    }

    /// The same program (the original; or `/bin/ps`) on the target, outside the sandbox: nil when it reaches it, else why a refusal in the
    /// sandbox would prove nothing. Blocking.
    func control(_ check: CanaryProcessProbe.Check) -> String? {
        guard check != .taskPort || asksForTaskPorts else { return Self.taskPortUntested }
        func ran(_ executable: String, _ arguments: [String]) -> Spawn.Output? {
            do {
                return try Spawn.run(executable, arguments, cwd: URL(fileURLWithPath: "/", isDirectory: true), env: [:], timeout: .seconds(10),
                                     outputCap: 64 * 1024)
            } catch { return nil } // no control: the check proves nothing
        }
        let why = "the engine itself, outside the sandbox, did not reach its own process"
        guard child.isAlive() else { return "the canary's process is gone" }
        if let changed = changed() { return changed }
        if check == .listing {
            guard let out = ran("/bin/ps", ["-E", "-ww", "-p", "\(pid)", "-o", "command="]), out.status == 0,
                  String(decoding: out.stdout, as: UTF8.self).contains(token) else { return why }
            return nil
        }
        let answer = ran(helper.path, ["--process-probe", check.rawValue, "\(pid)"])
        // The system asks a daemon of its own before it gives a debuggable program's task port: no answer is no control.
        if answer?.timedOut == true { return "the system gave the engine itself no answer in time, so the check was not run" }
        guard let out = answer, out.status == 0,
              CanaryProcessProbe.verdict(String(decoding: out.stdout, as: UTF8.self), check) == "reached" else {
            return check == .taskPort ? why + " (the system gives a task port only of a program built for debugging)" : why
        }
        return nil
    }
}
