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
@testable import BrahmaSafety

/// Plan P extra flakes: the helper's wall-clock bounds against a real Seatbelt helper, under a starved pool (process tier,
/// serialized). Security tests: they run in `scripts/test.sh process` and `all`. The unit siblings are the rest of
/// `HelperClientTests` (in-process transports).
@Suite(.scratch, .serialized, .processTier) struct HelperClientProcessTests {
    /// The bound holds on the transport when the cooperative pool is starved: the run is on its own thread, so a pool whose
    /// every thread is blocked delays only the task's resumption, never the kill or the transport's return.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func helperBoundHoldsWhilePoolStarved() async throws {
        let home = try HelperClientTests.home()
        let returned = HelperClientTests.Lines()
        // Where the time went, should it take too long: the kill (until the sweep starts), the sweep, the rest.
        let steps = HelperClientTests.Lines()
        let client = HelperClientTests.seatbeltClient(try HelperFake.install("sleeps"), home: home, wall: .seconds(1),
                                         sweep: { marker, since in
                                             steps.add("helper gone at \(AwakeTime.uptime())")
                                             defer { steps.add("swept at \(AwakeTime.uptime())") }
                                             return SandboxSweep.run(probe: SandboxProbe(machMarker: marker), since: since)
                                         },
                                         onReturn: { returned.add("\(AwakeTime.uptime())") })
        let call = Task { () -> HelperError? in
            do throws(HelperError) { _ = try await HelperClientTests.selftest(client); return nil } catch { return error }
        }
        // Measured from the run's call dir (made just before the transport starts, no suspension between), by a thread of its
        // own: the call is a task, and in a whole run it can wait minutes behind thousands of tests before it begins. That is
        // the pool's delay, not the transport's, so the clock starts with the call, however late that is.
        let began = HelperClientTests.Lines()
        Thread.detachNewThread { // scope-escape: only looks at the test's own home and sleeps; makes no scratch dir
            let giveUp = AwakeTime.uptime() + HelperClientTests.deliveryHangGuard
            while (try? HelperClientTests.callDirs(home).isEmpty) ?? true {
                guard AwakeTime.uptime() < giveUp else { return }
                usleep(10_000)
            }
            began.add("\(AwakeTime.uptime())")
            // ~300 ms into the run, block every pool thread (and two more) for ~6 s, past the whole bound.
            usleep(300_000)
            for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount + 2) {
                Task.detached { usleep(6_000_000) } // scope-escape: only sleeps; makes no scratch dir
            }
        }
        let error = await call.value
        #expect(error == .timedOut, "\(String(describing: error))")
        let bound = 1 + Double(HelperLimits.killGrace.components.seconds) + 2
        let start = try #require(began.all.first.flatMap(Double.init), "the call never made its folder")
        let returnedAfter = try #require(returned.all.first.flatMap(Double.init), "the transport never returned") - start
        #expect(returnedAfter < bound + HelperClientTests.returnSlack, "the transport returned only after \(returnedAfter) s (bound \(bound) s); from \(start): \(steps.all)")
        #expect(try HelperClientTests.callDirs(home).isEmpty)
    }


    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func misbehavingHelperNeverYieldsSuccess() async throws {
        // Never answers (and, M8, ignores SIGTERM): timed out, killed within its wall, the kill escalation and 2 s.
        for mode in ["sleeps", "termignore"] {
            let home = try HelperClientTests.home()
            // When the helper was gone: the transport sweeps right after the run's leader exited (or was killed).
            let gone = HelperClientTests.Lines()
            let returned = HelperClientTests.Lines()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install(mode), home: home, wall: .seconds(1),
                                             sweep: { marker, since in
                                                 gone.add("\(AwakeTime.uptime())")
                                                 return SandboxSweep.run(probe: SandboxProbe(machMarker: marker), since: since)
                                             },
                                             onReturn: { returned.add("\(AwakeTime.uptime())") })
            let start = AwakeTime.uptime()
            do {
                let value = try await HelperClientTests.selftest(client)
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
            #expect(returnedAfterSweep < HelperClientTests.returnSlack, "\(mode): the transport returned \(returnedAfterSweep) s after the sweep")
            #expect(AwakeTime.uptime() - start < HelperClientTests.deliveryHangGuard, "\(mode): the call hung (\(AwakeTime.uptime() - start) s)")
            #expect(try HelperClientTests.callDirs(home).isEmpty)
        }
        // Prints 300 MB: killed at its response cap, failed.
        do {
            let home = try HelperClientTests.home()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install("floods"), home: home)
            do {
                let value = try await HelperClientTests.selftest(client)
                Issue.record("a flooding helper returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
        }
        // Exits 0 with `{}`, garbage, a v2 response, or an ok response with status 3: no value.
        for mode in ["empty", "garbage", "v2", "exit3"] {
            let home = try HelperClientTests.home()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install(mode), home: home)
            do {
                let value = try await HelperClientTests.selftest(client)
                Issue.record("\(mode) returned \(value.result)")
            } catch {
                switch error {
                case .failed: break
                case .refused(let r) where mode == "v2": #expect(r.code == HelperRefusal.badVersion)
                default: Issue.record("\(mode): expected failed, got \(error)")
                }
            }
            #expect(try HelperClientTests.callDirs(home).isEmpty, "\(mode) left its call dir")
        }
        // Tries to fork a `sleep 1000` out of its process group: the deny-default helper profile refuses the fork (I3: no
        // process-fork for an op without a confined tool), so nothing outlives the call, and the response is honoured.
        do {
            let home = try HelperClientTests.home()
            let log = HelperClientTests.Lines()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install("forks"), home: home, log: log)
            let reply = try await HelperClientTests.selftest(client)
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
            let home = try HelperClientTests.home()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install("ok"), home: home,
                                             sweep: { _, _ in SweepResult(killed: [], survivors: [99_999], tableUnreadable: false) })
            do {
                let value = try await HelperClientTests.selftest(client)
                Issue.record("a call that left a survivor returned \(value.result)")
            } catch {
                guard case .failed(let why) = error else { Issue.record("expected failed, got \(error)"); return }
                #expect(why.contains("could not be killed"), "\(why)")
            }
            let left = try HelperClientTests.callDirs(home)
            #expect(left.count == 1 && left[0].hasPrefix(HelperClient.quarantinePrefix), "\(left)")
        }
        // Writes a link into `out/` and lists it: failed, never read.
        do {
            let home = try HelperClientTests.home()
            let client = HelperClientTests.seatbeltClient(try HelperFake.install("links"), home: home)
            do {
                let value = try await HelperClientTests.selftest(client)
                Issue.record("a helper listing a link returned \(value.result)")
            } catch {
                guard case .failed = error else { Issue.record("expected failed, got \(error)"); return }
            }
            #expect(try HelperClientTests.callDirs(home).isEmpty)
        }
    }

}
