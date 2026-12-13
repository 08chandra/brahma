import Foundation

/// A web preview: the surface's build (if any) to completion, then its server as a long-running process, both under the
/// context's sandbox policy, in the context's fresh export; ready once its URL answers, and only if it listens on the
/// loopback. Every message is engine-composed (never the server's output, which goes only to the log).
public struct WebAdapter: PreviewAdapter {
    /// SIGTERM to a preview's group, then this much awake time before SIGKILL.
    public static let stopGrace: Duration = .seconds(5)
    /// A spawned process whose start time could not be read (final review I2): it is stopped at once, never recorded.
    static let startNotRecordedMessage = "its process's start time could not be read, so it was stopped before it ran"
    /// How many times the listen addresses are asked for before an empty answer counts as "could not tell" (deferred minor 3).
    static let listenProbes = 3
    /// One readiness request's own timeout.
    static let probeTimeout: Duration = .seconds(2)

    public let deps: PreviewDependencies

    public init(deps: PreviewDependencies) { self.deps = deps }

    public var kind: PreviewKind { .web }
    public func availability() -> String? { nil }
    /// Through the runner `deps.runner(for: c)` picks (PR-5), telling `c.onSpawn` the server's pid.
    public func start(_ c: PreviewContext) async -> PreviewUpdate {
        await Self.startServer(c, deps: deps, onSpawn: c.onSpawn)
    }

    /// One request's own timeout for a demo.
    static let demoTimeout: Duration = .seconds(10)

    /// One GET of the running preview's URL: ok when it answers below 400, `"<name>: HTTP <status>"`; no answer is
    /// `"<name>: not reachable"`, no URL `"<name>: not running"`. Never the body. Plan S Task S9: the GET is one helper call
    /// to the preview's own port (`PreviewLoopback`); a helper error is `"<name>: unavailable (helper: …)"`. S9 fix round 2
    /// (m-b): the group asked about is the recorded pid only while it is still started at its recorded `pidStart`
    /// (`PreviewLoopback.provenGroup`), else the demo is refused and nothing sent.
    public func demo(_ c: PreviewContext, state: PreviewState) async -> DemoCapture {
        let name = c.surface.name
        guard let text = state.resolvedURL, let url = URL(string: text) else { return DemoCapture(ok: false, line: "\(name): not running") }
        let answer: LoopbackResponse
        do { answer = try await PreviewLoopback.get(c, deps: deps, group: PreviewLoopback.provenGroup(state), url, timeout: Self.demoTimeout) } catch {
            return DemoCapture(ok: false, line: "\(name): \(error.description)")
        }
        guard let status = answer.status else { return DemoCapture(ok: false, line: "\(name): not reachable") }
        return DemoCapture(ok: status < 400, line: "\(name): HTTP \(status)")
    }

    public func stop(_ c: PreviewContext, state: PreviewState) async {
        guard let pid = state.pid, let process = deps.processes.process(pid) else { return }
        await process.terminate(grace: Self.stopGrace)
        deps.processes.remove(pid)
    }

    public static func startServer(_ c: PreviewContext, deps: PreviewDependencies) async -> PreviewUpdate {
        await startServer(c, deps: deps, onSpawn: nil)
    }

    /// The start, in order:
    /// 1. `build`, if set, through `deps.runner(for: c)` in `c.run` (the sandbox under `c.policy`, or a Full company's
    ///    unsandboxed runner with its opt-out, PR-5) with `c.timeouts.build` (output to the log):
    ///    a non-zero exit is `failed("build failed (exit <n>)")`, a timeout `failed("build timed out")`, a run that could not
    ///    happen at all `failed("build could not run")`;
    /// 2. `run` with `{port}` substituted, spawned the same way (its process is put in `deps.processes`; `onSpawn` hears its
    ///    pid); a missing sandbox is `unavailable`;
    /// 3. `GET` of the resolved URL's target on the preview's own port (`c.port`) every `poll`, each one helper call (Plan S
    ///    Task S9), until any status answers; each poll first proves the port's listener is the server's own process group
    ///    (`PortOwnership`, Ruling S9-R1): none yet is polled again, another process's fails the start with the
    ///    engine's reason and no request sent; an exit first is `failed("exited during start (exit <n>)")`, `ready` elapsing
    ///    is `failed("not reachable at <url> after <s> s")`, a helper error other than busy or timed out is
    ///    `unavailable("unavailable (helper: …)")`;
    /// 4. any listen address on the port that is not the loopback is `failed("listens on <addr>; bind to 127.0.0.1 (the
    ///    engine sets HOST and PORT)")`; none known after `listenProbes` asks fails closed the same way ("could not tell");
    /// 5. otherwise `running` at the resolved URL.
    /// Every failure after the spawn terminates the group and removes it from the table first. Cancellation stops the start.
    static func startServer(_ c: PreviewContext, deps: PreviewDependencies, onSpawn: (@Sendable (Int32, Double) async -> Void)?) async -> PreviewUpdate {
        guard let urlText = c.surface.url, let run = c.surface.run, let url = LoopbackURL.resolve(urlText, port: c.port) else {
            return PreviewUpdate(status: .failed, message: "a web preview needs run and url")
        }
        if let build = c.surface.build {
            let outcome = await deps.runner(for: c).run(command: build, cwd: c.run, environment: c.environment, timeout: c.timeouts.build,
                                                        outputURL: c.logURL)
            if Task.isCancelled { return PreviewUpdate(status: .stopped, message: nil) }
            if outcome.timedOut { return PreviewUpdate(status: .failed, message: "build timed out") }
            guard let code = outcome.exitCode else { return PreviewUpdate(status: .failed, message: "build could not run") }
            if code != 0 { return PreviewUpdate(status: .failed, message: "build failed (exit \(code))") }
        }
        let command = run.replacingOccurrences(of: LoopbackURL.placeholder, with: String(c.port))
        let process: any SandboxedProcess
        do {
            process = try deps.runner(for: c).spawn(command: command, cwd: c.run, environment: c.environment, logURL: c.logURL)
        } catch SandboxError.unavailable {
            return PreviewUpdate(status: .unavailable, message: UnavailableSandboxRunner.tail)
        } catch {
            return PreviewUpdate(status: .failed, message: "could not start: \(Store.flat("\(error)", max: 200))")
        }
        deps.processes.insert(process)
        // Its exact start time, read at the spawn, is what lets a later stop prove the process is still this one (final review
        // I2); without it the server is stopped now, before anything records a pid no stop could prove.
        guard let start = process.leaderStart else {
            await process.terminate(grace: stopGrace)
            deps.processes.remove(process.pid)
            return PreviewUpdate(status: .failed, message: startNotRecordedMessage)
        }
        await onSpawn?(process.pid, start)

        func fail(_ message: String?, status: PreviewStatus = .failed) async -> PreviewUpdate {
            await process.terminate(grace: stopGrace)
            deps.processes.remove(process.pid)
            return PreviewUpdate(status: status, message: message)
        }

        let deadline = AwakeTime.deadline(after: c.timeouts.ready)
        while true {
            if Task.isCancelled { return await fail(nil, status: .stopped) }
            if !process.isAlive() {
                let code = await exitCode(process)
                deps.processes.remove(process.pid)
                return PreviewUpdate(status: .failed, message: "exited during start (exit \(code))")
            }
            // Ruling S9-R1: each poll first asks whose listener the port is. Nothing of the preview's own yet: poll again,
            // no request sent; another process's (a literal port another company, the engine or the owner listens on):
            // the start fails, no request ever sent there.
            var answered = false
            switch await PreviewLoopback.ownership(c, deps: deps, group: process.pid) {
            case .foreign(let why): return await fail(why)
            case .notListening: break
            case .own:
                // Plan S Task S9: one helper call with one GET to the preview's own port. A helper that is busy or ran out of
                // time is asked again at the next poll; any other helper error ends the start (never a ready).
                do { answered = try await PreviewLoopback.get(c, deps: deps, group: process.pid, url, timeout: probeTimeout).status != nil } catch {
                    switch error {
                    case .helper(.busy), .helper(.timedOut), .notOwnListener: answered = false
                    case .helper: return await fail(error.description, status: .unavailable)
                    }
                }
            }
            if answered { break }
            if AwakeTime.now >= deadline {
                return await fail("not reachable at \(url.absoluteString) after \(c.timeouts.ready.components.seconds) s")
            }
            try? await AwakeTime.sleep(for: c.timeouts.poll)
        }

        // Where it listens: an empty answer means none or "could not tell", so it is asked again, then fails closed.
        var addresses: [String] = []
        for attempt in 0..<listenProbes {
            if attempt > 0 { try? await AwakeTime.sleep(for: c.timeouts.poll) }
            addresses = await offPool { deps.listen.listenAddresses(port: c.port) }
            if !addresses.isEmpty { break }
        }
        let refusalTail = PortOwnership.bindLoopback
        if addresses.isEmpty { return await fail("could not tell where it listens on port \(c.port); \(refusalTail)") }
        if let outside = addresses.first(where: { !LoopbackURL.isLoopback(host: $0) }) {
            return await fail("listens on \(Store.flat(outside, max: 60)); \(refusalTail)")
        }
        return PreviewUpdate(status: .running, message: nil, process: process.pid, resolvedURL: url.absoluteString)
    }

    /// The exit code once the reaper has it (it is reaped right after the leader exits).
    static func exitCode(_ process: any SandboxedProcess) async -> Int32 {
        for _ in 0..<100 {
            if let code = process.exitStatus() { return code }
            try? await AwakeTime.sleep(for: .milliseconds(20))
        }
        return process.exitStatus() ?? -1
    }

    /// Runs a blocking probe (`lsof`) on a thread of its own, never the cooperative pool.
    static func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: body()) }
            thread.name = "brahma-preview-probe"
            thread.start()
        }
    }
}
