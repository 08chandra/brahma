import Testing
import Foundation
@testable import BrahmaSafety

/// Plan P Task 3: the unit sibling of `SeatbeltRunnerProcessTests.loopbackListenOnlyOwnPorts` (the kernel check, process
/// tier). A `.loopbackListen` run's profile lets it bind and accept on its own ports only: one exact line per port, none for
/// any other port.
@Suite(.scratch) struct SeatbeltProfileLoopbackTests {
    static let baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                          darwinUserTemp: nil, darwinUserCache: nil)

    @Test func rendersOwnPortsOnly() throws {
        let w = try tempDir().resolvedForSandbox
        let port: UInt16 = 47_123
        let policy = SandboxPolicy(writable: [w], readable: [], network: .loopbackListen(allow: [], ports: [port]), toolchain: false)
        let v = try SandboxPolicyCheck.validate(policy, baseline: Self.baseline)
        let profile = SeatbeltProfile.render(v, baseline: Self.baseline, proxyPort: 47_001)
        let lines = profile.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.contains(#"(allow network-bind network-inbound (local ip "localhost:47123"))"#), "\(profile)")
        let binds = lines.filter { $0.contains("network-bind") || $0.contains("network-inbound") }
        #expect(binds == [#"(allow network-bind network-inbound (local ip "localhost:47123"))"#], "\(binds)")
        #expect(!profile.contains("localhost:47124"))
        #expect(!profile.contains(#"(local ip "localhost:*")"#) && !profile.contains(#"(local ip "*:*")"#))
    }

    @Test func noListenNoBindLine() throws {
        let w = try tempDir().resolvedForSandbox
        let policy = SandboxPolicy(writable: [w], readable: [], network: .none, toolchain: false)
        let profile = SeatbeltProfile.render(try SandboxPolicyCheck.validate(policy, baseline: Self.baseline), baseline: Self.baseline, proxyPort: nil)
        #expect(!profile.contains("network-bind") && !profile.contains("network-inbound"))
    }
}
