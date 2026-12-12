import Testing
import Foundation
@testable import BrahmaCore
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
}
