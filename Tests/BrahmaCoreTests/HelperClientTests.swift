import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan S Task S8 (spec §6.4.5–§6.4.7): `HelperClient` runs one helper call end to end (gate, pool, call dir, policy, spawn,
/// sweep, strict decode, verified `out/` files, cleanup), and a misbehaving helper never yields a success-shaped value.
@Suite(.scratch, .serialized) struct HelperClientTests {
    static let engineSet = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
    static let okResponse = #"{"v":1,"result":{"ok":{"verdicts":{}}},"files":[]}"#
    static let protocolAnswer = #"if [ "$1" = "--protocol" ]; then echo 1; exit 0; fi"#

    /// A data home for the call dirs, resolved.
    static func home() throws -> URL { try tempDir().resolvedForSandbox }

    /// A baseline under which the temp trees run: no owner home of theirs, the data home as the engine home.
    static func baseline(_ home: URL) -> SandboxBaseline {
        SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [], darwinUserTemp: nil,
                        darwinUserCache: nil, engineHomes: [home])
    }

    /// The git an in-process transport says the engine resolved, and the only candidate the clients below accept (M5).
    /// S10: a real git (the client resolves it as the one program a worktree op may start).
    static var engineGit: String { WorktreeTestHelper.engineGit }

    /// A client over `transport` that accepts exactly `engineGit` as the engine's git.
    static func client(_ transport: any HelperTransport, home: URL, pool: HelperPool = HelperPool(),
                       gate: @escaping @Sendable (HelperOp) -> Decision<Void> = { _ in .allow((), because: "test") }) -> HelperClient {
        HelperClient(transport: transport, home: home, pool: pool, gate: gate, limits: { HelperLimits.forOp($0) }, log: { _ in },
                     gitCandidates: { [engineGit] })
    }

    struct HelperTestError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ s: String) { lock.withLock { lines.append(s) } }
        var all: [String] { lock.withLock { lines } }
    }

    /// A client over the real Seatbelt transport running `executable`.
    static func seatbeltClient(_ executable: URL, home: URL, wall: Duration = .seconds(5), log: Lines = Lines(),
                               sweep: (@Sendable (String, Double) -> SweepResult)? = nil,
                               onReturn: (@Sendable () -> Void)? = nil) -> HelperClient {
        var transport = SeatbeltHelperTransport(executable: executable, tools: nil, baseline: { baseline(home) }, groups: nil,
                                                log: { log.add($0) })
        if let sweep { transport.sweep = sweep }
        transport.onReturn = onReturn
        return HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") },
                            limits: { op in var l = HelperLimits.forOp(op); l.wall = wall; return l }, log: { log.add($0) })
    }

    static func selftest(_ client: HelperClient, _ probes: [SelftestProbe] = []) async throws(HelperError) -> HelperReply<SelftestResult> {
        try await client.run(.selftest, args: SelftestArgs(probes: probes), principals: engineSet, places: HelperTargets(),
                             network: .none)
    }

    /// The call dirs left under `<home>/run/helper` (quarantined ones included).
    static func callDirs(_ home: URL) throws -> [String] {
        try SandboxPath.entries(home.appending(path: HelperClient.callDirRelative).path)
    }

    // MARK: A misbehaving helper never yields success

    /// The outer bound on a timed-out call's delivery (S8-7b): a HANG guard, not a latency claim. The property is the kill
    /// time, measured at the transport's sweep (Ruling S8-7: within the wall, the kill escalation and 2 s); the error's
    /// arrival in this task also waits on the test process's own scheduling, which a loaded full-suite run has delayed by
    /// far more than the old 13 s bound (110 s seen, beside a 198 s `demoTimeout`; 3/3 alone). As in
    /// `PreviewSupervisionTests.stopKillsProcessGroup`, this only catches a call that never comes back. The transport's own
    /// return (its `onReturn` stamp, on the run thread before the continuation resumes) is held to the bound below; what
    /// is left past it is the cooperative pool picking the task up again, which a starved pool (a full suite at load ~60)
    /// delayed past the old 120 s guard, hence 600.
    static let deliveryHangGuard: Double = 600

    /// Slack on the return stamp past the kill bound: the sweep, the reader's drain and the call dir's removal.
    static let returnSlack: Double = 3

    /// The bound holds on the transport when the cooperative pool is starved: the run is on its own thread, so a pool whose
    /// every thread is blocked delays only the task's resumption, never the kill or the transport's return.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func helperBoundHoldsWhilePoolStarved() async throws {
        let home = try Self.home()
        let returned = Lines()
        let client = Self.seatbeltClient(try HelperFake.install("sleeps"), home: home, wall: .seconds(1),
                                         onReturn: { returned.add("\(AwakeTime.uptime())") })
        let call = Task { () -> HelperError? in
            do throws(HelperError) { _ = try await Self.selftest(client); return nil } catch { return error }
        }
        // Measured from the run's call dir (made just before the transport starts its thread, no suspension between):
        // a loaded suite may schedule the call late, which is the pool's delay, not the transport's.
        var waited = 0
        while try Self.callDirs(home).isEmpty, waited < 60_000 { usleep(10_000); waited += 10 }
        let start = AwakeTime.uptime()
        // ~300 ms into the run, block every pool thread (and two more) for ~6 s, past the whole bound.
        usleep(300_000)
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount + 2) {
            Task.detached { usleep(6_000_000) } // scope-escape: only sleeps; makes no scratch dir
        }
        let error = await call.value
        #expect(error == .timedOut, "\(String(describing: error))")
        let bound = 1 + Double(HelperLimits.killGrace.components.seconds) + 2
        let returnedAfter = try #require(returned.all.first.flatMap(Double.init), "the transport never returned") - start
        #expect(returnedAfter < bound + Self.returnSlack, "the transport returned only after \(returnedAfter) s (bound \(bound) s)")
        #expect(try Self.callDirs(home).isEmpty)
    }

    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func misbehavingHelperNeverYieldsSuccess() async throws {
        // Never answers (and, M8, ignores SIGTERM): timed out, killed within its wall, the kill escalation and 2 s.
        for mode in ["sleeps", "termignore"] {
            let home = try Self.home()
            // When the helper was gone: the transport sweeps right after the run's leader exited (or was killed).
            let gone = Lines()
            let returned = Lines()
            let client = Self.seatbeltClient(try HelperFake.install(mode), home: home, wall: .seconds(1),
                                             sweep: { marker, since in
                                                 gone.add("\(AwakeTime.uptime())")
                                                 return SandboxSweep.run(probe: SandboxProbe(machMarker: marker), since: since)
                                             },
                                             onReturn: { returned.add("\(AwakeTime.uptime())") })
            let start = AwakeTime.uptime()
            do {
                let value = try await Self.selftest(client)
                Issue.record("\(mode): a helper that never answered returned \(value.result)")
            } catch {
                #expect(error == .timedOut, "\(mode): \(error)")
            }
            // The bound is on the helper: it was gone (killed, swept) within wall + killGrace + 2 s (a SIGTERM-ignoring one
            // needs the SIGKILL `killGrace` later).
            let killedAfter = try #require(gone.all.first.flatMap(Double.init), "\(mode): the run was never swept") - start
            let bound = 1 + Double(HelperLimits.killGrace.components.seconds) + 2
            #expect(killedAfter < bound, "\(mode): the helper was gone only after \(killedAfter) s (bound \(bound) s)")
            // The transport handed its answer back promptly once the run was swept (the drain and the call dir's removal).
            let sweptAt = try #require(gone.all.first.flatMap(Double.init))
            let returnedAfterSweep = try #require(returned.all.first.flatMap(Double.init), "\(mode): the transport never returned") - sweptAt
            #expect(returnedAfterSweep < Self.returnSlack, "\(mode): the transport returned \(returnedAfterSweep) s after the sweep")
            #expect(AwakeTime.uptime() - start < Self.deliveryHangGuard, "\(mode): the call hung (\(AwakeTime.uptime() - start) s)")
            #expect(try Self.callDirs(home).isEmpty)
        }
        // Prints 300 MB: killed at its response cap, failed.
        do {
            let home = try Self.home()
            let client = Self.seatbeltClient(try HelperFake.install("floods"), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("a flooding helper returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
        }
        // Exits 0 with `{}`, garbage, a v2 response, or an ok response with status 3: no value.
        for mode in ["empty", "garbage", "v2", "exit3"] {
            let home = try Self.home()
            let client = Self.seatbeltClient(try HelperFake.install(mode), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("\(mode) returned \(value.result)")
            } catch {
                switch error {
                case .failed: break
                case .refused(let r) where mode == "v2": #expect(r.code == HelperRefusal.badVersion)
                default: Issue.record("\(mode): expected failed, got \(error)")
                }
            }
            #expect(try Self.callDirs(home).isEmpty, "\(mode) left its call dir")
        }
        // Tries to fork a `sleep 1000` out of its process group: the deny-default helper profile refuses the fork (I3: no
        // process-fork for an op without a confined tool), so nothing outlives the call, and the response is honoured.
        do {
            let home = try Self.home()
            let log = Lines()
            let client = Self.seatbeltClient(try HelperFake.install("forks"), home: home, log: log)
            let reply = try await Self.selftest(client)
            #expect(reply.result.verdicts.isEmpty)
            reply.finish()
            #expect(log.all.contains { $0.contains("fork=denied") }, "the helper forked: \(log.all)")
            if let line = log.all.first(where: { $0.contains("straggler=") }),
               let pid = Int32(line.components(separatedBy: "straggler=").last?.prefix { $0.isNumber } ?? "") {
                kill(pid, SIGKILL)
            }
        }
        // A straggler that could not be killed (the sweep's survivors): failed, and the call dir quarantined.
        do {
            let home = try Self.home()
            let client = Self.seatbeltClient(try HelperFake.install("ok"), home: home,
                                             sweep: { _, _ in SweepResult(killed: [], survivors: [99_999], tableUnreadable: false) })
            do {
                let value = try await Self.selftest(client)
                Issue.record("a call that left a survivor returned \(value.result)")
            } catch {
                guard case .failed(let why) = error else { Issue.record("expected failed, got \(error)"); return }
                #expect(why.contains("could not be killed"), "\(why)")
            }
            let left = try Self.callDirs(home)
            #expect(left.count == 1 && left[0].hasPrefix(HelperClient.quarantinePrefix), "\(left)")
        }
        // Writes a link into `out/` and lists it: failed, never read.
        do {
            let home = try Self.home()
            let client = Self.seatbeltClient(try HelperFake.install("links"), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("a helper listing a link returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
            #expect(try Self.callDirs(home).isEmpty)
        }
    }

    /// Ruling S8-R1's extension point (S9–S12: an op's own tool as a confined child executable). With a child executable
    /// the helper may fork; a `setsid` straggler it leaves behind still carries the run's sandbox, and the transport's sweep
    /// kills it before the response is taken, which is then honoured. Built here by hand: no S8 op has a tool yet.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func stragglerOfAToolRunIsSwept() async throws {
        let home = try Self.home()
        let log = Lines()
        let helper = try HelperFake.install("forks")
        let transport = SeatbeltHelperTransport(executable: helper, tools: nil, baseline: { Self.baseline(home) }, groups: nil,
                                                log: { log.add($0) })
        let dir = try CallDir.make(home: home)
        defer { dir.remove(log: { _ in }) }
        var policy = SandboxPolicy(writable: [dir.url], readable: [helper.deletingLastPathComponent()], network: .none, toolchain: false)
        policy.confined = SandboxConfinement(executables: [helper], readableFiles: [], listableDirectories: [], writableFiles: [],
                                             writableTrees: [dir.url], childExecutables: [URL(fileURLWithPath: "/bin/sleep")])
        let validated = try SandboxPolicyCheck.validate(policy, baseline: Self.baseline(home))
        #expect(SeatbeltProfile.render(validated, baseline: Self.baseline(home), proxyPort: nil).contains("(allow process-fork)"))
        let reply: HelperTransportReply<SelftestResult> = try await transport.call(.selftest, args: SelftestArgs(probes: []), git: nil,
                                                                                    policy: validated, callDir: dir.url,
                                                                                    limits: HelperLimits.forOp(.selftest))
        #expect(reply.result.verdicts.isEmpty)
        let line = try #require(log.all.first { $0.contains("straggler=") }, "no straggler line: \(log.all)")
        let pid = try #require(Int32(line.components(separatedBy: "straggler=").last?.prefix { $0.isNumber } ?? ""))
        var gone = false
        for _ in 0..<100 where !gone {
            gone = ProcessTable.entry(pid).map { $0.isZombie } ?? true
            if !gone { usleep(20_000) }
        }
        #expect(gone, "the straggler \(pid) survived the call")
        if !gone { kill(pid, SIGKILL) }
        #expect(log.all.contains { $0.contains("killed 1 straggler") }, "\(log.all)")
    }

    /// The listed `out/` files are read through `EngineFiles` (regular, one link, size and SHA-256 as listed); a mismatch
    /// fails the call, a match is readable through the reply until it is finished.
    @Test func outFilesAreVerified() async throws {
        let home = try Self.home()
        let bytes = Data("hello".utf8)
        let good = HelperOutFile(name: "a.txt", size: bytes.count, sha256: SHA256.hex(bytes))
        for (listed, ok) in [(good, true), (HelperOutFile(name: "a.txt", size: 4, sha256: good.sha256), false),
                             (HelperOutFile(name: "a.txt", size: 5, sha256: String(repeating: "1", count: 64)), false),
                             (HelperOutFile(name: "missing.txt", size: 5, sha256: good.sha256), false),
                             (HelperOutFile(name: "sub/a.txt", size: 5, sha256: good.sha256), false)] {
            let transport = ScriptedTransport(helperDirectory: home) { callDir in
                try bytes.write(to: callDir.appending(path: "out/a.txt"))
                return HelperTransportReply(result: SelftestResult(verdicts: [:]), files: [listed])
            }
            let client = HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
            do {
                let reply = try await Self.selftest(client)
                #expect(ok, "\(listed) was taken")
                #expect(try reply.read(good, limit: 64) == bytes)
                reply.finish()
                #expect(throws: HelperError.self) { try reply.read(good, limit: 64) }
            } catch {
                #expect(!ok, "\(listed): \(error)")
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); continue }
            }
            #expect(try Self.callDirs(home).isEmpty)
        }
    }

    // MARK: Call dirs

    @Test func callDirRemovedAndStaleSwept() async throws {
        let home = try Self.home()
        let seen = Lines()
        let transport = ScriptedTransport(helperDirectory: home) { callDir in
            seen.add(callDir.path)
            // Created by the engine: home, tmp and out, 0700.
            for sub in ["", "/home", "/tmp", "/out"] {
                var st = stat()
                #expect(lstat(callDir.path + sub, &st) == 0 && st.st_mode & 0o777 == 0o700 && st.st_mode & S_IFMT == S_IFDIR, "\(sub)")
            }
            return HelperTransportReply(result: SelftestResult(verdicts: [:]), files: [])
        }
        let client = HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        // Kept while the reply is held; gone after `finish()`.
        let reply = try await Self.selftest(client)
        let dir = try #require(seen.all.first)
        #expect(URL(fileURLWithPath: dir).deletingLastPathComponent().path == home.appending(path: HelperClient.callDirRelative).path)
        #expect(SandboxPath.kind(dir) == .directory)
        reply.finish()
        #expect(SandboxPath.kind(dir) == .missing)
        // Gone when the reply goes too.
        do { _ = try await Self.selftest(client) }
        #expect(seen.all.count == 2 && SandboxPath.kind(seen.all[1]) == .missing)
        // A refused call removes its dir at once.
        let refusing = ScriptedTransport<SelftestResult>(helperDirectory: home) { _ in throw HelperError.refused(HelperRefusal(code: "x", detail: "no")) }
        let refusingClient = HelperClient(transport: refusing, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        do { _ = try await Self.selftest(refusingClient); Issue.record("a refusal returned a value") } catch {}
        #expect(try Self.callDirs(home).isEmpty)

        // Start-up sweep: an earlier engine's dirs older than an hour go, and every quarantined one; fresh ones stay.
        let root = home.appending(path: HelperClient.callDirRelative)
        let old = root.appending(path: UUID().uuidString.lowercased()), fresh = root.appending(path: UUID().uuidString.lowercased())
        let quarantined = root.appending(path: HelperClient.quarantinePrefix + UUID().uuidString.lowercased())
        for d in [old, fresh, quarantined] { try FileManager.default.createDirectory(at: d.appending(path: "out"), withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: old.appending(path: "out/f"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 3600)], ofItemAtPath: old.path)
        let problems = HelperClient.removeStaleCallDirs(home: home)
        #expect(problems.isEmpty, "\(problems)")
        #expect(try Self.callDirs(home) == [fresh.lastPathComponent])
        // A link at the call-dir root is never followed.
        let elsewhere = try tempDir()
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: elsewhere)
        try FileManager.default.createDirectory(at: elsewhere.appending(path: HelperClient.quarantinePrefix + "x"), withIntermediateDirectories: true)
        #expect(!HelperClient.removeStaleCallDirs(home: home).isEmpty)
        #expect(SandboxPath.kind(elsewhere.appending(path: HelperClient.quarantinePrefix + "x").path) == .directory)
        do { _ = try await Self.selftest(client); Issue.record("a call ran through a linked call-dir root") } catch {
            guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
        }
    }

    // MARK: The pool

    @Test func poolLimitsConcurrency() async throws {
        let home = try Self.home()
        let counter = Concurrency()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.delay = .seconds(1)
        transport.onCall = { _ in counter.enter() }
        transport.onReturn = { _ in counter.leave() }
        let client = HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    do { let r = try await Self.selftest(client); r.finish(); return true } catch { return false }
                }
            }
            var out: [Bool] = []
            for await r in group { out.append(r) }
            return out
        }
        #expect(results == Array(repeating: true, count: 6), "the 5th and 6th wait for a slot: \(results)")
        #expect(counter.peak == HelperPool.capacity, "peak \(counter.peak)")
        // With the wait lowered to 0.2 s, the calls that cannot get a slot in time are busy.
        let impatient = HelperClient(transport: transport, home: home, pool: HelperPool(capacity: 4, maxWait: .milliseconds(200)),
                                     gate: { _ in .allow((), because: "test") })
        let errors = await withTaskGroup(of: HelperError?.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    do throws(HelperError) { let r = try await Self.selftest(impatient); r.finish(); return nil } catch { return error }
                }
            }
            var out: [HelperError?] = []
            for await e in group { out.append(e) }
            return out
        }
        #expect(errors.filter { $0 == .busy }.count == 2, "\(errors)")
        #expect(errors.filter { $0 == nil }.count == 4)
        // Waiters are served first in, first out.
        let pool = HelperPool(capacity: 1, maxWait: .seconds(5))
        try await pool.acquire()
        let order = Lines()
        let first = Task { try await pool.acquire(); order.add("first"); pool.release() }
        try await Task.sleep(for: .milliseconds(50))
        let second = Task { try await pool.acquire(); order.add("second"); pool.release() }
        try await Task.sleep(for: .milliseconds(50))
        pool.release()
        _ = try await (first.value, second.value)
        #expect(order.all == ["first", "second"])
    }

    final class Concurrency: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0, max = 0
        func enter() { lock.withLock { now += 1; max = Swift.max(max, now) } }
        func leave() { lock.withLock { now -= 1 } }
        var peak: Int { lock.withLock { max } }
    }

    // MARK: The gate

    /// The emergency stop refuses every op but the read-only ones (spec §6.4.5 step 1); a stop that cannot be read refuses all.
    @Test func emergencyStopRefusesWriteOps() async throws {
        let home = try Self.home()
        let reached = Lines()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.onCall = { reached.add($0.rawValue) }
        transport.engineGit = Self.engineGit
        func client(_ stopped: Result<Bool, any Error>) -> HelperClient {
            Self.client(transport, home: home, gate: { HelperGate.decide($0, stopped: stopped) })
        }
        let stopped = client(.success(true))
        for op in [HelperOp.stageCopy, .worktreeCommit, .loopbackHTTP, .httpsProbe, .selftest] {
            do {
                let r: HelperReply<HelperOpaque> = try await stopped.run(op, args: HelperOpaque.object([:]), principals: Self.engineSet,
                                                                          places: HelperTargets(), network: op == .httpsProbe ? .fixed(["a.example"]) : (op == .loopbackHTTP ? .loopback(4000) : .none))
                Issue.record("\(op) ran during the stop: \(r.result)")
            } catch {
                guard case .unavailable = error else { Issue.record("\(op): expected unavailable, got \(error)"); continue }
            }
        }
        #expect(reached.all.isEmpty, "\(reached.all)")
        // The read-only ops pass the gate (here the in-process helper then refuses: not implemented until S10–S12).
        for op in HelperGate.readOnlyDuringStop.sorted(by: { $0.rawValue < $1.rawValue }) {
            do {
                let r: HelperReply<HelperOpaque> = try await stopped.run(op, args: HelperOpaque.object([:]), principals: Self.engineSet,
                                                                          places: HelperTargets(), network: .none)
                r.finish()
            } catch {
                if case .unavailable = error { Issue.record("\(op) was refused by the stop") }
            }
        }
        #expect(Set(reached.all) == Set(HelperGate.readOnlyDuringStop.map(\.rawValue)))
        #expect(HelperGate.readOnlyDuringStop == [.worktreeDiff, .worktreeStatus, .extractText])
        // A stop that cannot be read refuses everything, the read-only ops too (fail closed).
        struct Unreadable: Error {}
        do {
            _ = try await Self.selftest(client(.failure(Unreadable())))
            Issue.record("a call ran while the stop could not be read")
        } catch {
            guard case .unavailable = error else { Issue.record("expected unavailable, got \(error)"); return }
        }
        guard case .deny = HelperGate.decide(.worktreeDiff, stopped: .failure(Unreadable())) else { Issue.record("diff ran on an unreadable stop"); return }
        // No stop: everything passes the gate.
        for op in HelperOp.allCases {
            guard case .allow = HelperGate.decide(op, stopped: .success(false)) else { Issue.record("\(op) refused without a stop"); continue }
        }
    }

    /// S8 fix round 1, I2: the stop is checked again once a slot is granted. A write op that queued for a slot before the
    /// owner's stop never starts after it: it gets `.unavailable`, its slot goes back, and the transport is never reached.
    @Test func stopIsRecheckedAfterThePoolWait() async throws {
        let home = try Self.home()
        let reached = Lines()
        let stopped = Flag()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.onCall = { reached.add($0.rawValue) }
        let pool = HelperPool(capacity: 1, maxWait: .seconds(20))
        let client = HelperClient(transport: transport, home: home, pool: pool,
                                  gate: { HelperGate.decide($0, stopped: .success(stopped.value)) })
        try await pool.acquire()
        let queued = Task { () -> HelperError? in
            do throws(HelperError) {
                let r: HelperReply<HelperOpaque> = try await client.run(.stageCopy, args: HelperOpaque.object([:]), principals: Self.engineSet,
                                                                         places: HelperTargets(), network: .none)
                r.finish()
                return nil
            } catch {
                return error
            }
        }
        // The call is in line for the one slot (it passed the gate before the stop).
        try await Task.sleep(for: .milliseconds(300))
        #expect(reached.all.isEmpty)
        stopped.set(true)
        pool.release()
        let error = await queued.value
        guard case .unavailable? = error else { Issue.record("a write op queued before the stop ran after it: \(String(describing: error))"); return }
        #expect(reached.all.isEmpty, "\(reached.all)")
        #expect(pool.inUse == 0, "the refused call kept its slot")
    }

    /// S10 fix round 1 (MUST 2): a slot released while a blocking waiter joins the line reaches that waiter; it never waits
    /// out `maxWait` (and is refused `.busy`) for a slot that is already free.
    @Test func blockingWaiterGetsASlotReleasedAsItJoins() throws {
        let pool = HelperPool(capacity: 1, maxWait: .seconds(3))
        try pool.acquireBlocking()
        pool.afterFirstLook = { [unowned pool] in pool.release() }
        defer { pool.afterFirstLook = nil }
        let start = AwakeTime.uptime()
        try pool.acquireBlocking()
        #expect(AwakeTime.uptime() - start < 2, "the waiter waited out its time for a free slot")
        #expect(pool.inUse == 1)
        pool.release()
        #expect(pool.inUse == 0)
    }

    /// S10 fix round 2 (minor): a blocking waiter whose time runs out just as `release` has taken it off the line (but not yet
    /// handed it the slot) takes the slot it was given: the slot never leaks (`inUse` back to 0 once it is released).
    @Test func blockingWaiterTimedOutAsItIsServedLeaksNoSlot() throws {
        let pool = HelperPool(capacity: 1, maxWait: .milliseconds(100))
        try pool.acquireBlocking()
        let joined = DispatchSemaphore(value: 0)
        pool.afterFirstLook = { joined.signal() }
        // `release` takes the waiter off the line, then is slow to hand it the slot: the waiter's time runs out meanwhile.
        pool.afterDequeue = { usleep(400_000) }
        defer { pool.afterFirstLook = nil; pool.afterDequeue = nil }
        let outcome = Flag()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {   // scope-escape: waits on the pool, no scratch dirs
            do { try pool.acquireBlocking(); outcome.set(true) } catch { outcome.set(false) }
            done.signal()
        }
        joined.wait()
        pool.release()
        done.wait()
        if outcome.value { pool.release() }
        #expect(pool.inUse == 0, "a slot was granted to a waiter that had given up")
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set(_ v: Bool) { lock.withLock { on = v } }
        var value: Bool { lock.withLock { on } }
    }

    // MARK: The binary

    /// A helper binary that fails `HelperBinary.verify` (spec §6.4.2) makes every call `.unavailable`, and the doctor's
    /// `helper` item fails; a verified one passes.
    @Test func unverifiedBinaryIsUnavailable() async throws {
        let home = try Self.home()
        let good = try FakeTools.script("brahma-helper", Self.protocolAnswer + "\nexit 9")
        guard case .allow(let resolved, _) = HelperBinary.verify(good, forbiddenRoots: []) else { Issue.record("the good fake failed"); return }
        #expect(resolved.path == SandboxPath.resolve(good.path))
        #expect(Doctor.helperItem(HelperBinary.verify(good, forbiddenRoots: [])).status == .pass)

        let dir = try tempDir()
        let writable = dir.appending(path: "brahma-helper")
        try FileManager.default.copyItem(at: good, to: writable)
        try FakeTools.fixtureMode(0o775, at: writable)
        let link = dir.appending(path: "linked-helper")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
        let silent = try FakeTools.script("silent-helper", "exit 0")
        let wrongVersion = try FakeTools.script("v2-helper", "echo 2")
        let cases: [(URL, [URL], String)] = [
            (writable, [], "group-writable"), (link, [], "a link"), (silent, [], "no protocol answer"), (wrongVersion, [], "protocol 2"),
            (good, [good.deletingLastPathComponent().deletingLastPathComponent()], "inside a forbidden root"),
            (URL(fileURLWithPath: "/nonexistent/brahma-helper"), [], "missing"),
        ]
        for (url, roots, what) in cases {
            let verdict = HelperBinary.verify(url, forbiddenRoots: roots)
            guard case .deny(let why) = verdict else { Issue.record("\(what) verified"); continue }
            let item = Doctor.helperItem(verdict)
            #expect(item.name == "helper" && item.status == .fail && item.detail.contains(why), "\(what): \(item)")
            let client = HelperClient.live(binary: verdict, tools: nil, home: home, baseline: { Self.baseline(home) }, groups: nil,
                                           gate: { _ in .allow((), because: "test") })
            do {
                let value = try await Self.selftest(client)
                Issue.record("\(what): a call returned \(value.result)")
            } catch {
                guard case .unavailable(let reason) = error else { Issue.record("\(what): expected unavailable, got \(error)"); continue }
                #expect(reason.contains(why))
            }
        }
        #expect(try Self.callDirs(home).isEmpty)
        // A relative executable has no sibling to verify.
        guard case .deny = HelperBinary.verifySibling(of: "brahma", forbiddenRoots: []) else { Issue.record("a relative sibling verified"); return }
        // S10 fix round 1: a helper inside a protected path is refused up front, by name (before any call is tried).
        let sibling = try FakeTools.script("brahma-helper", Self.protocolAnswer + "\nexit 9")
        let engine = sibling.deletingLastPathComponent().appending(path: "brahma").path
        guard case .allow = HelperBinary.verifySibling(of: engine, forbiddenRoots: []) else { Issue.record("the sibling did not verify"); return }
        guard case .deny(let why) = HelperBinary.verifySibling(of: engine, forbiddenRoots: [], protected: [sibling.deletingLastPathComponent()]) else {
            Issue.record("a helper in a protected path verified"); return
        }
        #expect(why.contains("overlaps the protected path"), "\(why)")
    }

    /// Ruling S5-3 (S8's remainder), S8 fix round 1 M5: the git a worktree op runs is the engine's, put into the request by
    /// the client from the transport's `ToolPaths` (no args type can name or skip it). A git that is not a candidate, or no
    /// git at all, refuses the op before anything starts; an op that runs no git carries none.
    @Test func requestsNameOnlyTheEnginesGit() async throws {
        let home = try Self.home()
        let reached = Lines(), gits = Lines()
        for (engineGit, accepted) in [("/tmp/planted/git", false), (nil, false), (Self.engineGit, true)] as [(String?, Bool)] {
            var transport = InProcessHelperTransport(helperDirectory: home)
            transport.onCall = { reached.add($0.rawValue) }
            transport.onGit = { gits.add($0 ?? "nil") }
            transport.engineGit = engineGit
            let client = Self.client(transport, home: home)
            for op in HelperOp.worktreeOps.sorted(by: { $0.rawValue < $1.rawValue }) {
                let before = reached.all.count
                do {
                    let r: HelperReply<HelperOpaque> = try await client.run(op, args: HelperOpaque.object([:]), principals: Self.engineSet,
                                                                             places: HelperTargets(), network: .none)
                    r.finish()
                    #expect(accepted, "\(op) ran with \(String(describing: engineGit))")
                } catch {
                    if accepted {
                        // Reached with the git: S10/S10b ops refuse these empty args, the rest are not implemented yet.
                        let expected = [HelperOp.worktreeDiff, .worktreeStatus, .worktreeCommit].contains(op) ? HelperRefusal.badRequest : HelperRefusal.notImplemented
                        guard case .refused(let r) = error, r.code == expected else { Issue.record("\(op): \(error)"); continue }
                    } else {
                        guard case .refused(let r) = error else { Issue.record("\(op): expected refused, got \(error)"); continue }
                        #expect(r.code == HelperRefusal.badGit)
                    }
                }
                #expect(reached.all.count == before + (accepted ? 1 : 0), "\(op) with \(String(describing: engineGit))")
            }
        }
        #expect(gits.all == Array(repeating: Self.engineGit, count: HelperOp.worktreeOps.count), "\(gits.all)")
        // An op that runs no git carries none, whatever the engine resolved.
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.engineGit = Self.engineGit
        let seen = Lines()
        transport.onGit = { seen.add($0 ?? "nil") }
        let reply = try await Self.selftest(Self.client(transport, home: home))
        reply.finish()
        #expect(seen.all == ["nil"])
        // The helper refuses a git on an op that runs none, and a worktree op without one.
        let dir = try tempDir().resolvedForSandbox
        for (op, git) in [(HelperOp.selftest, Self.engineGit as String?), (.worktreeDiff, nil)] {
            let request = try HelperWire.request(op, args: SelftestArgs(probes: []), git: git, callDir: dir)
            let decoded = try HelperResponse<HelperOpaque>.decode(HelperServer.handle(request, op: op.rawValue, callDir: dir.path))
            guard case .refused(let r) = decoded.result else { Issue.record("\(op) with git \(String(describing: git)) was answered"); continue }
            #expect(r.code == (git == nil ? HelperRefusal.badGit : HelperRefusal.badRequest), "\(op): \(r)")
        }
    }

    /// M10 / Ruling S7-R4: the call dir and the helper dir are the engine's own (built from its records: the call dir under
    /// `<home>/run/helper`, the helper dir the verified helper's), never a caller's; the git common dir is an engine place
    /// from the repository record only (Ruling S7-R2, m2).
    @Test func enginePlacesComeFromRecords() throws {
        let root = try tempDir().resolvedForSandbox
        let ws = root.appending(path: "ws")
        try FileManager.default.createDirectory(at: ws.appending(path: ".git/objects"), withIntermediateDirectories: true)
        let git = GitWorkspace(root: ws)
        let common = try git.helperCommonDir()
        #expect(common.place.resolvedPath == ws.appending(path: ".git").path && common.place.kind == .directory)
        // A `.git` that is a link (or a file, a linked worktree's) is no common dir.
        let linked = root.appending(path: "ws2")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appending(path: ".git"), withDestinationURL: ws.appending(path: ".git"))
        #expect(throws: (any Error).self) { try GitWorkspace(root: linked).helperCommonDir() }
        let fileGit = root.appending(path: "ws3")
        try FileManager.default.createDirectory(at: fileGit, withIntermediateDirectories: true)
        try Data("gitdir: /elsewhere\n".utf8).write(to: fileGit.appending(path: ".git"))
        #expect(throws: (any Error).self) { try GitWorkspace(root: fileGit).helperCommonDir() }
        // The repository record is the only maker of an engine place: no other source line builds one.
        let makers = try EngineGitGuardTests.sources(under: "Sources").filter { $0.text.contains("HelperEnginePlace(place:") }.map(\.path)
        #expect(makers == ["Sources/BrahmaCore/Helper/HelperEnginePlaces.swift"], "\(makers)")
    }

    /// S8 fix round 1, M9: a helper policy's places are built in one place only, `HelperClient.run` (the call dir and the
    /// helper dir from the engine's records, M10 / Ruling S7-R4); no other source line names `.helper(op:`.
    @Test func helperPlacesAreBuiltOnlyByTheClient() throws {
        let builders = try EngineGitGuardTests.sources(under: "Sources")
            .filter { $0.text.range(of: #"\.helper\(op:"#, options: .regularExpression) != nil }.map(\.path)
        #expect(builders == ["Sources/BrahmaSafety/Helper/HelperClient.swift"], "\(builders)")
    }

    /// S8 fix round 1, M10: a helper whose directory equals or contains a forbidden root (or the owner's home) is refused:
    /// the helper's directory is readable under every helper policy, so it must hold nothing of the engine's or the owner's.
    @Test func helperDirectoryHoldsNoForbiddenRoot() throws {
        let helper = try HelperFake.install("ok")
        let dir = helper.deletingLastPathComponent()
        let inner = dir.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        guard case .allow = HelperBinary.verify(helper, forbiddenRoots: []) else { Issue.record("the fake did not verify"); return }
        for roots in [[dir], [inner]] {
            guard case .deny = HelperBinary.verify(helper, forbiddenRoots: roots) else {
                Issue.record("a helper whose directory holds \(roots[0].path) verified"); continue
            }
        }
        // The owner's home: a helper directory that is it, or holds it (`/`, `/Users`), is refused; one inside it (a dev
        // build under the owner's checkout) is not.
        for home in [dir, inner] {
            guard case .deny = HelperBinary.verify(helper, forbiddenRoots: [], userHome: home) else {
                Issue.record("a helper whose directory holds the home \(home.path) verified"); continue
            }
        }
        guard case .allow = HelperBinary.verify(helper, forbiddenRoots: [], userHome: dir.deletingLastPathComponent()) else {
            Issue.record("a helper inside the home was refused"); return
        }
        // A home that cannot be read from the account database refuses (fail closed).
        guard case .deny = HelperBinary.verify(helper, forbiddenRoots: [], userHome: nil) else {
            Issue.record("a helper verified with no owner home to check against"); return
        }
    }
}

/// A transport that runs `body` in the call dir instead of a helper (out/ fixtures, refusals), with the real reply shape.
struct ScriptedTransport<Fixed: Codable & Sendable>: HelperTransport {
    let helperDirectory: URL
    let body: @Sendable (URL) throws -> HelperTransportReply<Fixed>

    init(helperDirectory: URL, _ body: @escaping @Sendable (URL) throws -> HelperTransportReply<Fixed>) {
        self.helperDirectory = URL(fileURLWithPath: SandboxPath.resolve(helperDirectory.path), isDirectory: false)
        self.body = body
    }

    func policyBaseline() -> SandboxBaseline {
        SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [], darwinUserTemp: nil, darwinUserCache: nil)
    }

    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        let reply: HelperTransportReply<Fixed>
        do { reply = try body(callDir) } catch let e as HelperError { throw e } catch { throw .failed("\(error)") }
        guard let result = reply.result as? R else { throw .failed("wrong result type") }
        return HelperTransportReply(result: result, files: reply.files)
    }
}
