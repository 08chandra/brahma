import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 3: a real python server under the real Seatbelt runner (process tier), on this process's own port slice
/// (`RangePortAllocator`). The unit siblings are the rest of `WebAdapterTests` (fake sandbox and probes) and
/// `SeatbeltProfileLoopbackTests.rendersOwnPortsOnly` (the policy line that refuses the second bind).
@Suite(.scratch, .processTier) struct WebAdapterProcessTests {
    /// A real server under 5-lite's real Seatbelt runner, the real preview policy and the real probes (PR-13).
    @Test(.enabled(if: Toolchain.seatbeltAvailable && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no sandbox-exec or python3"))
    func realServerIfPythonAvailable() async throws {
        let home = try Scratch.homeDir().resolvedForSandbox
        defer { try? FileManager.default.removeItem(at: home) }
        let run = home.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        try "hello from the preview".write(to: run.appending(path: "index.html"), atomically: true, encoding: .utf8)
        let ws = home.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let layout = EngineLayout(workspace: ws)
        try EngineFiles.directory(workspace: ws, ".brahma/preview/logs")
        let port = try RangePortAllocator().allocate(excluding: [])
        let now = Date()
        let company = Company(id: "c1", name: "Acme", slug: "acme", goal: "g", workspacePath: ws.path, status: .running,
                              usageMode: .low, priorityWeight: 1, createdAt: now)
        let surface = PreviewSurface(id: "s1", companyId: "c1", name: "web", position: 0, build: nil,
                                     run: "python3 -m http.server {port} --bind 127.0.0.1", url: "http://127.0.0.1:{port}/",
                                     setById: "owner", createdAt: now, updatedAt: now)
        let policy = try #require(PreviewPolicy.server(layout, run: run, company: company, port: port))
        let realHome = FileManager.default.homeDirectoryForCurrentUser.resolvedForSandbox  // raw-temp-api: read-only, the home the policy denies
        let baseline = SandboxBaseline.current(paths: BrahmaPaths(home: realHome.appending(path: "Library/Application Support/Brahma"),
                                                                  workspaces: realHome.appending(path: "Brahma")),
                                               otherWorkspaces: [], backupTargets: [])
        let sandbox = SandboxRunners.platformDefault(baseline: { baseline }, proxies: EgressProxyPool())
        // The readiness GET goes through the helper's op code in process, over a real socket (Plan S Task S9).
        let deps = PreviewDependencies.live(sandbox: sandbox, helper: .fakePreviews(http: nil))
        let env = PreviewContext.environment(base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"], port: port)
        let context = try PreviewContext(surface: surface, company: company, layout: layout, run: run, commit: String(repeating: "a", count: 40),
                                         port: port, policy: policy, environment: env, logURL: layout.previewLog(name: "web"),
                                         timeouts: PreviewTimeouts(ready: .seconds(600), poll: .milliseconds(250)))
            .withTestSubjects()
        let update = await WebAdapter.startServer(context, deps: deps)
        #expect(update.status == .running, "\(update) log: \(PreviewLog.tail(layout, name: "web", lines: 20))")
        #expect(update.resolvedURL == "http://127.0.0.1:\(port)/")
        // A second bind, on another port, inside the same policy fails.
        let out = home.appending(path: "second.log")
        let second = await sandbox.run(command: "python3 -c 'import socket; s=socket.socket(); s.bind((\"127.0.0.1\", \(port + 1))); s.listen(1); print(\"bound\")'",
                                       cwd: run, environment: env, timeout: .seconds(60), outputURL: out, policy: policy)
        #expect(second.exitCode != 0, "\(second)")
        // Plan P Task 3: refused by the policy, not by whoever else may hold that port.
        let secondOutput = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        #expect((secondOutput + second.tail).contains("Operation not permitted"), "\(second) \(secondOutput)")
        if let pid = update.process, let p = deps.processes.process(pid) {
            await p.terminate(grace: .seconds(5))
            deps.processes.remove(pid)
            #expect(await WebAdapterTests.waitGone(pid))
        }
    }
}
