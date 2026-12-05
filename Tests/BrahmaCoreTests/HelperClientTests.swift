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

    /// A fake `brahma-helper` (it answers `--protocol`, then does `body`), verified as the engine verifies its helper.
    static func fake(_ name: String, _ body: String) throws -> URL {
        let url = try FakeTools.script(name, protocolAnswer + "\n" + body)
        guard case .allow(let verified, _) = HelperBinary.verify(url, forbiddenRoots: []) else {
            throw HelperTestError("the fake helper \(name) did not verify")
        }
        return verified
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
                               sweep: (@Sendable (String, Double) -> SweepResult)? = nil) -> HelperClient {
        var transport = SeatbeltHelperTransport(executable: executable, tools: nil, baseline: { baseline(home) }, groups: nil,
                                                log: { log.add($0) })
        if let sweep { transport.sweep = sweep }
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

    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func misbehavingHelperNeverYieldsSuccess() async throws {
        // Sleeps forever: timed out within its limit plus 2 s.
        do {
            let home = try Self.home()
            // When the helper was gone: the transport sweeps right after the run's leader exited (or was killed).
            let gone = Lines()
            let client = Self.seatbeltClient(try Self.fake("helper-sleeps", "exec /bin/sleep 1000"), home: home, wall: .seconds(1),
                                             sweep: { marker, since in
                                                 gone.add("\(AwakeTime.uptime())")
                                                 return SandboxSweep.run(probe: SandboxProbe(machMarker: marker), since: since)
                                             })
            let start = AwakeTime.uptime()
            do {
                let value = try await Self.selftest(client)
                Issue.record("a helper that never answered returned \(value.result)")
            } catch {
                #expect(error == .timedOut, "\(error)")
            }
            // The bound is on the helper: it was gone (killed, swept) within its limit plus 2 s. The reply's arrival in this
            // task also waits for the test process's own scheduling, which a loaded run delays by seconds (seen: killed at
            // 1.01 s, the error delivered at 5.7 s), so it gets only the outer bound: the wall, the kill escalation's
            // patience and 2 s.
            let killedAfter = try #require(gone.all.first.flatMap(Double.init), "the run was never swept") - start
            #expect(killedAfter < 3, "the helper was gone only after \(killedAfter) s")
            let outer = 1 + Double(HelperLimits.abandonAfter.components.seconds) + 2
            #expect(AwakeTime.uptime() - start < outer, "the timeout arrived after \(AwakeTime.uptime() - start) s")
            #expect(try Self.callDirs(home).isEmpty)
        }
        // Prints 300 MB: killed at its response cap, failed.
        do {
            let home = try Self.home()
            let client = Self.seatbeltClient(try Self.fake("helper-floods", "cat >/dev/null; /usr/bin/head -c 314572800 /dev/zero"), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("a flooding helper returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
        }
        // Exits 0 with `{}`: no response, failed.
        for (name, body) in [("helper-empty", "cat >/dev/null; printf '{}'"),
                             ("helper-garbage", "cat >/dev/null; printf 'not json'"),
                             ("helper-v2", "cat >/dev/null; printf '{\"v\":2,\"result\":{\"ok\":{\"verdicts\":{}}},\"files\":[]}'"),
                             ("helper-exit3", "cat >/dev/null; printf '\(Self.okResponse)'; exit 3")] {
            let home = try Self.home()
            let client = Self.seatbeltClient(try Self.fake(name, body), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("\(name) returned \(value.result)")
            } catch {
                switch error {
                case .failed: break
                case .refused(let r) where name == "helper-v2": #expect(r.code == HelperRefusal.badVersion)
                default: Issue.record("\(name): expected failed, got \(error)")
                }
            }
            #expect(try Self.callDirs(home).isEmpty, "\(name) left its call dir")
        }
        // Forks a `sleep 1000` out of its process group and exits: the straggler is killed (the run's sandbox marker), and
        // the response is honoured.
        do {
            let home = try Self.home()
            let log = Lines()
            let body = """
                cat >/dev/null
                /usr/bin/perl -e 'use POSIX; my $p = fork(); if ($p == 0) { POSIX::setsid(); exec "/bin/sleep", "1000"; } print STDERR "straggler=$p\\n";'
                printf '\(Self.okResponse)'
                """
            let client = Self.seatbeltClient(try Self.fake("helper-forks", body), home: home, log: log)
            let reply = try await Self.selftest(client)
            #expect(reply.result.verdicts.isEmpty)
            reply.finish()
            let line = try #require(log.all.first { $0.contains("straggler=") }, "no stderr line: \(log.all)")
            let pid = try #require(Int32(line.components(separatedBy: "straggler=").last?.prefix { $0.isNumber } ?? ""))
            var gone = false
            for _ in 0..<100 where !gone {
                gone = ProcessTable.entry(pid).map { $0.isZombie } ?? true
                if !gone { usleep(20_000) }
            }
            #expect(gone, "the straggler \(pid) survived the call")
            if !gone { kill(pid, SIGKILL) }
        }
        // The same, but the straggler could not be killed (the sweep's survivors): failed, and the call dir quarantined.
        do {
            let home = try Self.home()
            let client = Self.seatbeltClient(try Self.fake("helper-ok", "cat >/dev/null; printf '\(Self.okResponse)'"),
                                             home: home, sweep: { _, _ in SweepResult(killed: [], survivors: [99_999], tableUnreadable: false) })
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
            let digest = String(repeating: "0", count: 64)
            let response = #"{"v":1,"result":{"ok":{"verdicts":{}}},"files":[{"name":"x","size":3,"sha256":"\#(digest)"}]}"#
            let body = "cat >/dev/null; /bin/ln -s /etc/hosts out/x; printf '\(response)'"
            let client = Self.seatbeltClient(try Self.fake("helper-links", body), home: home)
            do {
                let value = try await Self.selftest(client)
                Issue.record("a helper listing a link returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
            #expect(try Self.callDirs(home).isEmpty)
        }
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
        func client(_ stopped: Result<Bool, any Error>) -> HelperClient {
            HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { HelperGate.decide($0, stopped: stopped) })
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
    }

    /// Ruling S5-3 (S8's remainder): a request naming a git the engine did not resolve is refused before anything starts.
    @Test func requestsNameOnlyTheEnginesGit() async throws {
        let home = try Self.home()
        let reached = Lines()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.onCall = { reached.add($0.rawValue) }
        let client = HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        struct GitArgs: Codable, Sendable, HelperGitNaming { let git: String }
        do {
            let r: HelperReply<HelperOpaque> = try await client.run(.worktreeStatus, args: GitArgs(git: "/tmp/planted/git"),
                                                                     principals: Self.engineSet, places: HelperTargets(), network: .none)
            Issue.record("a planted git was sent: \(r.result)")
        } catch {
            guard case .refused(let r) = error else { Issue.record("expected refused, got \(error)"); return }
            #expect(r.code == HelperRefusal.badGit)
        }
        #expect(reached.all.isEmpty)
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
        #expect(makers == ["Sources/BrahmaCore/Helper/HelperReach.swift"], "\(makers)")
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

    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        let reply: HelperTransportReply<Fixed>
        do { reply = try body(callDir) } catch let e as HelperError { throw e } catch { throw .failed("\(error)") }
        guard let result = reply.result as? R else { throw .failed("wrong result type") }
        return HelperTransportReply(result: result, files: reply.files)
    }
}
