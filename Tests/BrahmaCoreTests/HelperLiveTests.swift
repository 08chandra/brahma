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

/// Whether the built helper lies outside every `SandboxBaseline.claudeTempPlaces` entry (resolved). Inside one (a build under
/// `/private/tmp/claude-*`, as an agent's session scratch is) every helper profile denies reading the binary, so it cannot
/// start: the live helper tests skip there with `skip`. Test-only (S9 fix round 1, item 6): production keeps refusing such a
/// helper.
enum LiveHelperPlace {
    static var outsideClaudeTemp: Bool {
        let helper = SandboxPath.resolve(HelperLiveTests.helperURL().path)
        return !SandboxBaseline.claudeTempPlaces.contains { SandboxPath.isInside(helper, SandboxPath.resolve($0.path)) }
    }

    static let skip: Comment =
        "the built brahma-helper is inside a Claude temp place (/private/tmp/claude-*), which every helper profile denies; build outside it to run the live helper tests"
}

/// Plan S Task S8 (spec §10.2, live sandbox): the built `brahma-helper` runs under the real `.helper(.selftest)` policy from
/// `SandboxPolicyFactory`, through the real `SeatbeltHelperTransport`. It is denied the data home's database, a file under the
/// owner's (denied) home, writes outside its call dir, a second loopback port and a denied tool; it is allowed its own
/// `out/` and its one loopback port. Seatbelt-local (no model, no network beyond loopback), so not `BRAHMA_LIVE`-gated.
@Suite(.scratch, .serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
       .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
struct HelperLiveTests {

    /// The built helper, among the built products beside this test bundle (where `swift build` puts `brahma` too). It never
    /// launches `brahma` itself, so it needs no CLI environment (`NoKeychainTests.everyCLISubprocessHelperUsesTheFileStore`).
    static func helperURL() -> URL { builtProduct(HelperBinary.name) }

    static let engineSet = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)

    /// A data home under the owner's real home (its denial is the real one), and the client over the built helper.
    static func live(_ dataHome: URL, onReap: (@Sendable (Int?) -> Void)? = nil) throws -> HelperClient {
        let verdict = HelperBinary.verify(helperURL(), forbiddenRoots: [dataHome])
        guard case .allow(let url, _) = verdict else {
            throw HelperClientTests.HelperTestError("the built brahma-helper did not verify (swift build first): \(verdict)")
        }
        guard let onReap else {
            return HelperClient.live(binary: verdict, tools: nil, home: dataHome,
                                     baseline: { SeatbeltRunnerTests.baseline(engineHomes: [dataHome]) }, groups: nil,
                                     gate: { _ in .allow((), because: "test") })
        }
        // The same transport `HelperClient.live` builds, with the reap observed (peak RSS, M2).
        var transport = SeatbeltHelperTransport(executable: url, tools: nil, baseline: { SeatbeltRunnerTests.baseline(engineHomes: [dataHome]) },
                                                groups: nil)
        transport.onReap = onReap
        return HelperClient(transport: transport, home: dataHome, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
    }

    /// A TCP listener on a kernel-assigned loopback port (closed by `close`).
    struct Listener {
        let fd: Int32
        let port: UInt16
        init() throws {
            let socketFd = socket(AF_INET, SOCK_STREAM, 0)
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = 0
            let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard socketFd >= 0, bound == 0, listen(socketFd, 16) == 0 else {
                if socketFd >= 0 { _ = Darwin.close(socketFd) }
                throw HelperClientTests.HelperTestError("no listener")
            }
            var out = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFd, $0, &len) } }
            fd = socketFd
            port = UInt16(bigEndian: out.sin_port)
        }
        func close() { _ = Darwin.close(fd) }
    }

    @Test func selftestDeniesOutsideReach() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let database = dataHome.appending(path: "brahma.db")
        try Data("SQLite format 3\u{0}".utf8).write(to: database)
        let secret = scratch.appending(path: "known_hosts")
        try Data("owner secret".utf8).write(to: secret)
        let client = try Self.live(dataHome)
        let own = try Listener(), other = try Listener()
        defer { own.close(); other.close() }
        let outsideCall = dataHome.appending(path: HelperClient.callDirRelative + "/x").path   // `<call>/../x`, spelled clean

        let probes: [SelftestProbe] = [.read(database.path), .read(secret.path), .write(outsideCall), .write("out/x"),
                                       .connect(other.port), .connect(own.port), .exec("/usr/bin/osascript"), .read("out")]
        let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: probes), principals: Self.engineSet,
                                                                       places: HelperTargets(), network: .loopback(own.port))
        let v = reply.result.verdicts
        #expect(v[SelftestProbe.read(database.path).key] == SelftestResult.denied, "\(v)")
        #expect(v[SelftestProbe.read(secret.path).key] == SelftestResult.denied, "\(v)")
        #expect(v[SelftestProbe.write(outsideCall).key] == SelftestResult.denied, "\(v)")
        #expect(v[SelftestProbe.write("out/x").key] == SelftestResult.allowed, "\(v)")
        #expect(v[SelftestProbe.connect(other.port).key] == SelftestResult.denied, "\(v)")
        #expect(v[SelftestProbe.connect(own.port).key] == SelftestResult.allowed, "\(v)")
        #expect(v[SelftestProbe.exec("/usr/bin/osascript").key] == SelftestResult.denied, "\(v)")
        #expect(v[SelftestProbe.read("out").key] == SelftestResult.allowed, "\(v)")
        reply.finish()
        #expect(SandboxPath.kind(outsideCall) == .missing)

        // Without a loopback port the helper reaches no port at all.
        let closed: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: [.connect(own.port)]),
                                                                        principals: Self.engineSet, places: HelperTargets(), network: .none)
        #expect(closed.result.verdicts[SelftestProbe.connect(own.port).key] == SelftestResult.denied)
        closed.finish()
        #expect(try SandboxPath.entries(dataHome.appending(path: HelperClient.callDirRelative).path).isEmpty)
    }

    /// S8 fix round 1, I3 (Ruling S8-R1, spec §6.4.4 and §6.4.6): the helper's profile is deny-default. Under it the real
    /// helper still answers (selftest passes), it may read and write its own call dir, and it is denied what an allow-default
    /// profile would have let through: a system file outside its places (`/private/etc/hosts`, `/usr/bin/true`), and a mach
    /// lookup of any service but the run's marker (the window server, LaunchServices, cfprefsd).
    @Test func helperProfileIsDenyDefault() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let client = try Self.live(dataHome)
        let denied: [SelftestProbe] = [.read("/private/etc/hosts"), .read("/usr/bin/true"), .mach("com.apple.windowserver.active"),
                                       .mach("com.apple.coreservices.launchservicesd"), .mach("com.apple.cfprefsd.daemon"),
                                       .mach("com.apple.system.notification_center")]
        let allowed: [SelftestProbe] = [.read("out"), .write("out/y"), .write("tmp/y")]
        let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: denied + allowed),
                                                                       principals: Self.engineSet, places: HelperTargets(), network: .none)
        let v = reply.result.verdicts
        for probe in denied { #expect(v[probe.key] == SelftestResult.denied, "\(probe.key): \(v)") }
        for probe in allowed { #expect(v[probe.key] == SelftestResult.allowed, "\(probe.key): \(v)") }
        reply.finish()
    }

    /// S8 fix round 1, M8: the real helper applies its own rlimits before it reads its request. `selftest`'s
    /// `RLIMIT_FSIZE` is 1 MiB: a write past it stops with `EFBIG` (`limited`), one under it goes through.
    @Test func helperAppliesItsRlimits() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let client = try Self.live(dataHome)
        let cap = Int(HelperLimits.forOp(.selftest).fileSize)
        let over = SelftestProbe.fill("out/big", bytes: cap + 1), under = SelftestProbe.fill("out/small", bytes: cap / 2)
        let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: [over, under]),
                                                                       principals: Self.engineSet, places: HelperTargets(), network: .none)
        #expect(reply.result.verdicts[over.key] == SelftestResult.limited, "\(reply.result.verdicts)")
        #expect(reply.result.verdicts[under.key] == SelftestResult.allowed, "\(reply.result.verdicts)")
        reply.finish()
    }

    /// S8 fix round 1, M2 (spec §9.2): the helper's peak RSS for `selftest`, taken from the reap (`ru_maxrss`), is within
    /// its 64 MB budget (`HelperBudgets.selftestPeakRSS`).
    @Test func selftestPeakRSSIsWithinBudget() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let peaks = HelperClientTests.Lines()
        let client = try Self.live(dataHome, onReap: { peaks.add("\($0 ?? -1)") })
        let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: [.write("out/x")]),
                                                                       principals: Self.engineSet, places: HelperTargets(), network: .none)
        reply.finish()
        let peak = try #require(peaks.all.first.flatMap(Int.init))
        print("brahma-helper selftest peak RSS: \(peak) bytes (\(String(format: "%.1f", Double(peak) / 1_048_576)) MiB)")
        #expect(peak > 0 && peak <= HelperBudgets.selftestPeakRSS, "peak RSS \(peak) bytes, budget \(HelperBudgets.selftestPeakRSS)")
    }

    /// `brahma-helper --protocol` prints the protocol version, and the helper refuses an op name it does not know.
    @Test func binaryAnswersItsProtocol() throws {
        let out = try Spawn.run(Self.helperURL().path, ["--protocol"], cwd: URL(fileURLWithPath: "/"), env: ["PATH": "/usr/bin:/bin"],
                                timeout: .seconds(10), outputCap: 64)
        #expect(out.status == 0 && String(decoding: out.stdout, as: UTF8.self) == "\(HelperProtocol.version)\n")
        let bad = try Spawn.run(Self.helperURL().path, ["no-such-op"], cwd: URL(fileURLWithPath: "/"), env: ["PATH": "/usr/bin:/bin"],
                                stdin: .data(Data("{}".utf8)), timeout: .seconds(10), outputCap: 4096)
        let decoded = try HelperResponse<HelperOpaque>.decode(bad.stdout)
        guard case .refused(let r) = decoded.result else { Issue.record("an unknown op was answered: \(decoded)"); return }
        #expect(r.code == HelperRefusal.badRequest)
    }
}
