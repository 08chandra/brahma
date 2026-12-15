import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S8 (spec §9.2): the helper's budget, measured on the built binary through the real client (spawn under
/// Seatbelt, request, response, sweep, cleanup). Run with `BRAHMA_BENCH=1 swift test -c release --filter HelperBenchTests`;
/// it prints the table for the commit message and spec §9.2's "Measured" column. Re-run in S10–S12 with their ops. S9 adds
/// `loopbackHTTP`'s overhead (`loopbackOverhead`).
@Suite(.scratch, .serialized, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_BENCH"] == "1" && Toolchain.seatbeltAvailable,
                                       "BRAHMA_BENCH=1 only (a release build), with sandbox-exec"))
struct HelperBenchTests {
    static let runs = 40, warmUps = 3

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
    }

    @Test func budgets() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let peaks = HelperClientTests.Lines()
        let client = try HelperLiveTests.live(dataHome, onReap: { peaks.add("\($0 ?? -1)") })
        var samples: [Double] = []
        for i in 0..<(Self.warmUps + Self.runs) {
            let start = AwakeTime.uptime()
            let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: []),
                                                                           principals: HelperLiveTests.engineSet, places: HelperTargets(),
                                                                           network: .none)
            reply.finish()
            if i >= Self.warmUps { samples.append((AwakeTime.uptime() - start) * 1000) }
        }
        let sorted = samples.sorted()
        let p50 = Self.percentile(sorted, 0.5), p95 = Self.percentile(sorted, 0.95)
        let peakRSS = peaks.all.compactMap(Int.init).max() ?? -1
        let budget = Double(HelperBudgets.selftest.components.seconds) * 1000 + Double(HelperBudgets.selftest.components.attoseconds) / 1e15
        print("""
            helper budget (\(Self.runs) runs after \(Self.warmUps) warm-ups)
            | Metric | Budget (p95) | p50 | p95 |
            |---|---|---|---|
            | selftest round trip | ≤ \(Int(budget)) ms | \(String(format: "%.1f", p50)) ms | \(String(format: "%.1f", p95)) ms |
            | selftest peak RSS (max of \(peaks.all.count)) | ≤ \(HelperBudgets.selftestPeakRSS >> 20) MiB | — | \(String(format: "%.1f", Double(peakRSS) / 1_048_576)) MiB |
            """)
        #expect(p95 <= budget, "selftest p95 \(p95) ms is over its \(budget) ms budget")
        #expect(peakRSS > 0 && peakRSS <= HelperBudgets.selftestPeakRSS, "selftest peak RSS \(peakRSS) bytes is over its budget")
    }

    /// Plan S Task S9 (spec §9.2, B6): a one-GET `loopbackHTTP` call through the built helper against a local server, less the
    /// same GET sent in process (`LoopbackHTTP.send`, the server's own time): p95 ≤ 60 ms.
    @Test func loopbackOverhead() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let client = try HelperLiveTests.live(dataHome)
        let server = try LoopbackHelperTests.Server()
        defer { server.stop() }
        let get = LoopbackRequest(method: "GET", path: "/", timeoutMs: 5000)
        var direct: [Double] = [], viaHelper: [Double] = []
        for i in 0..<(Self.warmUps + Self.runs) {
            var start = AwakeTime.uptime()
            #expect(LoopbackHTTP.send(get, port: server.port).status == 200)
            if i >= Self.warmUps { direct.append((AwakeTime.uptime() - start) * 1000) }
            start = AwakeTime.uptime()
            let reply: HelperReply<LoopbackHTTPResult> = try await client.run(.loopbackHTTP, args: LoopbackHTTPArgs(port: server.port, requests: [get]),
                                                                               principals: HelperLiveTests.engineSet, places: HelperTargets(),
                                                                               network: .loopback(server.port))
            reply.finish()
            #expect(reply.result.responses.first?.status == 200)
            if i >= Self.warmUps { viaHelper.append((AwakeTime.uptime() - start) * 1000) }
        }
        let server50 = Self.percentile(direct.sorted(), 0.5)
        let overhead = viaHelper.map { $0 - server50 }.sorted()
        let p50 = Self.percentile(overhead, 0.5), p95 = Self.percentile(overhead, 0.95)
        let budget = Double(HelperBudgets.loopbackHTTPOverhead.components.seconds) * 1000
            + Double(HelperBudgets.loopbackHTTPOverhead.components.attoseconds) / 1e15
        print("""
            | loopbackHTTP overhead per call (server p50 \(String(format: "%.1f", server50)) ms) | ≤ \(Int(budget)) ms | \(String(format: "%.1f", p50)) ms | \(String(format: "%.1f", p95)) ms |
            """)
        #expect(p95 <= budget, "loopbackHTTP overhead p95 \(p95) ms is over its \(budget) ms budget")
    }

    /// Plan S Task S10 (spec §9.1/§9.2): the 10 000-file fixture (100 directories × 100 files of 40 lines, 5 modified, 1 new)
    /// and a 1 000-file one, diffed and status-checked through the built helper under Seatbelt.
    static func fixture(dirs: Int) throws -> (root: URL, wt: URL, base: String) {
        let f = try GitFixture()
        let wt = try f.ws.addWorktree(key: "ENG-1")
        let body = (1...40).map { "line \($0) of a benchmark file" }.joined(separator: "\n") + "\n"
        for d in 0..<dirs {
            for n in 0..<100 { try f.write("d\(d)/f\(n).txt", body, in: wt) }
        }
        try f.git(["add", "-A"], in: wt)
        try f.git(["commit", "-q", "-m", "bench"], in: wt)
        let base = try f.git(["rev-parse", "HEAD"], in: wt)
        for n in 0..<5 { try f.write("d0/f\(n).txt", body + "modified\n", in: wt) }
        try f.write("d0/new.txt", "new\n", in: wt)
        return (URL(fileURLWithPath: SandboxPath.resolve(f.root.path), isDirectory: true),
                URL(fileURLWithPath: SandboxPath.resolve(wt.path), isDirectory: true), base)
    }

    static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

    func measure(_ op: HelperOp, dirs: Int, budget: Duration) async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let (root, wt, base) = try Self.fixture(dirs: dirs)
        let verdict = HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome])
        // S10 fix round 1: the engine's git, resolved as the engine resolves it (a worktree call without it is refused `badGit`).
        guard case .success(let tools) = ToolPaths.resolve(path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", forbiddenRoots: [],
                                                         xcrunFind: ToolPaths.systemXcrunFind) else { Issue.record("no engine git"); return }
        let client = HelperClient.live(binary: verdict, tools: tools, home: dataHome, baseline: {
            var b = SeatbeltRunnerTests.baseline(engineHomes: [dataHome])
            b.companyWorkspaces = [root]
            return b
        }, groups: nil, gate: { _ in .allow((), because: "test") })
        let common = try GitWorkspace(root: root).helperCommonDir()
        let place = try Place.verify(wt, kind: .directory, under: root)
        let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
        let places = HelperTargets(targets: [place], engine: [common])
        var samples: [Double] = []
        for i in 0..<(Self.warmUps + Self.runs) {
            let start = AwakeTime.uptime()
            switch op {
            case .worktreeStatus:
                let args = WorktreeStatusArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, head: base, excludeEngineDir: true)
                let reply: HelperReply<WorktreeStatusResult> = try await client.run(op, args: args, principals: engine, places: places, network: .none)
                #expect(reply.result.dirty)
                reply.finish()
            case .worktreeCommit:
                // Plan S Task S10b: the commit of the changes on the tip (nothing moves: the engine's import is not timed).
                let args = WorktreeCommitArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, tip: base,
                                              message: "ENG-1: bench", roots: [place.resolvedPath])
                let reply: HelperReply<WorktreeCommitResult> = try await client.run(op, args: args, principals: engine, places: places, network: .none)
                #expect(!reply.result.nothingToCommit)
                reply.finish()
            default:
                let args = WorktreeDiffArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, base: base, caps: WorktreeDiffCaps())
                let reply: HelperReply<WorktreeDiffResult> = try await client.run(op, args: args, principals: engine, places: places, network: .none)
                #expect(reply.result.count == 6)
                reply.finish()
            }
            if i >= Self.warmUps { samples.append((AwakeTime.uptime() - start) * 1000) }
        }
        let sorted = samples.sorted()
        let p50 = Self.percentile(sorted, 0.5), p95 = Self.percentile(sorted, 0.95)
        print("| \(op) \(dirs * 100) files | ≤ \(Int(Self.ms(budget))) ms | \(String(format: "%.1f", p50)) ms | \(String(format: "%.1f", p95)) ms |")
        // Over budget, B10 (the adaptive interval) applies: recorded, not a failure (plan S10 step 4).
        if p95 > Self.ms(budget) { print("B10 applies: \(op) \(dirs * 100) p95 \(p95) ms is over \(Self.ms(budget)) ms") }
    }

    @Test func worktreeDiff10k() async throws { try await measure(.worktreeDiff, dirs: 100, budget: HelperBudgets.worktreeDiff10k) }
    @Test func worktreeDiff1k() async throws { try await measure(.worktreeDiff, dirs: 10, budget: HelperBudgets.worktreeDiff1k) }
    @Test func worktreeStatus10k() async throws { try await measure(.worktreeStatus, dirs: 100, budget: HelperBudgets.worktreeStatus10k) }
    @Test func worktreeCommit10k() async throws { try await measure(.worktreeCommit, dirs: 100, budget: HelperBudgets.worktreeCommit10k) }

    /// Plan S Task S11 (spec §9.2): a 20 MB file staged through the built helper (`stageCopy`: open by descriptor, copy into
    /// `out/`, sniff, hash) and the reply's shape checked by the client: p95 ≤ 400 ms.
    @Test func stageCopy20MB() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home"), ws = scratch.appending(path: "ws")
        for dir in [dataHome, ws] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let line = Data("a line of a twenty-megabyte benchmark document, plain text\n".utf8)
        var body = Data(capacity: 20 << 20)
        while body.count < 20 << 20 { body.append(line) }
        try body.prefix(20 << 20).write(to: ws.appending(path: "big.txt"))
        let client = try HelperLiveTests.live(dataHome)
        let place = try Place.verify(ws.appending(path: "big.txt"), kind: .file, under: ws)
        let args = StageCopyArgs(source: place.resolvedPath, mode: .file, ext: "txt", entry: "big.txt", remainingQuota: 1 << 30)
        var samples: [Double] = []
        for i in 0..<(Self.warmUps + Self.runs) {
            let start = AwakeTime.uptime()
            let reply: HelperReply<StageCopyResult> = try await client.run(.stageCopy, args: args, principals: HelperLiveTests.engineSet,
                                                                           places: HelperTargets(targets: [place]), network: .none)
            #expect(reply.files.first?.size == 20 << 20)
            reply.finish()
            if i >= Self.warmUps { samples.append((AwakeTime.uptime() - start) * 1000) }
        }
        let sorted = samples.sorted()
        let p50 = Self.percentile(sorted, 0.5), p95 = Self.percentile(sorted, 0.95), budget = Self.ms(HelperBudgets.stageCopy20MB)
        print("| stageCopy 20 MB | ≤ \(Int(budget)) ms | \(String(format: "%.1f", p50)) ms | \(String(format: "%.1f", p95)) ms |")
        #expect(p95 <= budget, "stageCopy 20 MB p95 \(p95) ms is over its \(budget) ms budget")
    }

    /// Plan S Tasks S12/S12b (spec §9.2): a 5 MB docx's text through the built helper (`extractText`, the engine's own path:
    /// `TextExtract.extract` over `SandboxedUnzipReader`), each run ≤ 2 s; and the same file's members for the secret scan.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/zip"), "no /usr/bin/zip"))
    func extractText5MBDocx() throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home"), held = dataHome.appending(path: "tmp")
        try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
        let reader = SandboxedUnzipReader(runner: UnavailableSandboxRunner(), scratch: {
            let d = held.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a private dir, as Vault.makeTempDir
            return d
        }, helper: try HelperLiveTests.live(dataHome))
        let (docx, xml) = try ExtractTextHelperTests.fiveMBDocx()
        var text: [Double] = [], members: [Double] = []
        for i in 0..<(Self.warmUps + 10) {
            var start = AwakeTime.uptime()
            let extracted = try TextExtract.extract(kind: .document, ext: "docx", data: docx, archives: reader)
            #expect(extracted.utf8.count > 1 << 20)
            if i >= Self.warmUps { text.append((AwakeTime.uptime() - start) * 1000) }
            start = AwakeTime.uptime()
            let read = try reader.members(of: docx, wanted: { _ in true }, limits: .standard)
            #expect(read.first?.data.count == xml)
            if i >= Self.warmUps { members.append((AwakeTime.uptime() - start) * 1000) }
        }
        let t = text.sorted(), m = members.sorted()
        print("| extractText \(docx.count >> 10) KiB docx (\(xml >> 20) MiB of XML), built helper | ≤ 2000 ms | "
              + "\(String(format: "%.0f", Self.percentile(t, 0.5))) ms | \(String(format: "%.0f", Self.percentile(t, 0.95))) ms |")
        print("| extractText members of the same docx (S12b), built helper | — | "
              + "\(String(format: "%.0f", Self.percentile(m, 0.5))) ms | \(String(format: "%.0f", Self.percentile(m, 0.95))) ms |")
        #expect(Self.percentile(t, 0.95) <= 2000, "a 5 MB docx's text took \(Self.percentile(t, 0.95)) ms (p95)")
    }
}
