import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan S Task S8 (spec §10.2, live sandbox): the built `brahma-helper` runs under the real `.helper(.selftest)` policy from
/// `SandboxPolicyFactory`, through the real `SeatbeltHelperTransport`. It is denied the data home's database, a file under the
/// owner's (denied) home, writes outside its call dir, a second loopback port and a denied tool; it is allowed its own
/// `out/` and its one loopback port. Seatbelt-local (no model, no network beyond loopback), so not `BRAHMA_LIVE`-gated.
@Suite(.scratch, .serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct HelperLiveTests {
    /// The built helper, among the built products beside this test bundle (where `swift build` puts `brahma` too). It never
    /// launches `brahma` itself, so it needs no CLI environment (`NoKeychainTests.everyCLISubprocessHelperUsesTheFileStore`).
    static func helperURL() -> URL { Bundle.module.bundleURL.deletingLastPathComponent().appending(path: HelperBinary.name) }

    static let engineSet = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)

    /// A data home under the owner's real home (its denial is the real one), and the client over the built helper.
    static func live(_ dataHome: URL) throws -> HelperClient {
        let verdict = HelperBinary.verify(helperURL(), forbiddenRoots: [dataHome])
        guard case .allow = verdict else {
            throw HelperClientTests.HelperTestError("the built brahma-helper did not verify (swift build first): \(verdict)")
        }
        return HelperClient.live(binary: verdict, tools: nil, home: dataHome,
                                 baseline: { SeatbeltRunnerTests.baseline(engineHomes: [dataHome]) }, groups: nil,
                                 gate: { _ in .allow((), because: "test") })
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
