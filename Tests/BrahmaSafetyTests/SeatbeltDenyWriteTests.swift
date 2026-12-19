import Testing
import Foundation
@testable import BrahmaSafety

/// A policy's write denies (`SandboxPolicy.denyWrite`, the canary's model-free layer mirroring a turn's `denyWrite` inside its
/// writable places): validated like the read denies (resolved, strictly inside a writable entry, never in a confined
/// policy) and rendered as one write-and-link deny right after the write rule, before every later rule and with R-R1 last.
/// The live proof is `SeatbeltDenyWriteProcessTests`.
@Suite(.scratch) struct SeatbeltDenyWriteTests {
    static let ws = "/private/tmp/brahma-dw/ws"

    static func policy(writable: [String] = [ws], denyWrite: [String]) throws -> ValidatedPolicy {
        let p = SandboxPolicy(writable: writable.map { URL(fileURLWithPath: $0) }, readable: [], network: .none, toolchain: false,
                              denyWrite: denyWrite.map { URL(fileURLWithPath: $0) })
        return try SandboxPolicyCheck.validate(p, baseline: SeatbeltProfileTests.baseline())
    }

    @Test func rendersRightAfterTheWriteRule() throws {
        let denies = [Self.ws + "/.git/objects/info", Self.ws + "/.claude", Self.ws + "/.mcp.json", Self.ws + "/.claude"]
        let policy = try Self.policy(denyWrite: denies)
        #expect(policy.denyWrite == denies)
        let lines = SeatbeltProfileTests.lines(SeatbeltProfile.render(policy, baseline: SeatbeltProfileTests.baseline(), proxyPort: nil))
        let write = try #require(lines.firstIndex { $0.hasPrefix("(deny file-write* (require-not ") })
        #expect(lines[write + 1] == #"(deny file-write* file-link (subpath "/private/tmp/brahma-dw/ws/.git/objects/info") "#
                + #"(subpath "/private/tmp/brahma-dw/ws/.claude") (subpath "/private/tmp/brahma-dw/ws/.mcp.json"))"#)
        #expect(Array(lines.suffix(2)) == SeatbeltProfileTests.expected(policy))
        // None: no line.
        let none = SeatbeltProfileTests.lines(SeatbeltProfile.render(try Self.policy(denyWrite: []), baseline: SeatbeltProfileTests.baseline(),
                                                                     proxyPort: nil))
        #expect(!none.contains { $0.hasPrefix("(deny file-write* file-link") })
    }

    @Test func refusedOutsideAWritableEntryOrConfined() throws {
        // Outside every writable entry, or the entry itself: refused.
        #expect(throws: SandboxError.self) { try Self.policy(denyWrite: ["/private/tmp/brahma-dw/other/x"]) }
        #expect(throws: SandboxError.self) { try Self.policy(denyWrite: [Self.ws]) }
        #expect(throws: SandboxError.self) { try Self.policy(denyWrite: [Self.ws + "/a/../b"]) }
        // Never in a confined policy.
        var p = SandboxPolicy(writable: [URL(fileURLWithPath: Self.ws)], readable: [], network: .none, toolchain: false,
                              denyWrite: [URL(fileURLWithPath: Self.ws + "/x")])
        p.confined = SandboxConfinement(executables: [URL(fileURLWithPath: "/private/tmp/brahma-dw/bin/h")], readableFiles: [],
                                        listableDirectories: [], writableFiles: [], writableTrees: [URL(fileURLWithPath: Self.ws)])
        #expect(throws: SandboxError.self) { try SandboxPolicyCheck.validate(p, baseline: SeatbeltProfileTests.baseline()) }
    }

    /// The toolchain brings write allowances of its own (temp creation); a write deny is refused with it, so no write
    /// allowance can ever follow the deny line. Without the deny the toolchain policy validates.
    @Test func refusedWithTheToolchain() throws {
        func policy(_ denyWrite: [String]) -> SandboxPolicy {
            SandboxPolicy(writable: [URL(fileURLWithPath: Self.ws)], readable: [], network: .none, toolchain: true,
                          denyWrite: denyWrite.map { URL(fileURLWithPath: $0) })
        }
        #expect(throws: SandboxError.self) { try SandboxPolicyCheck.validate(policy([Self.ws + "/.claude"]), baseline: SeatbeltProfileTests.baseline()) }
        #expect(throws: Never.self) { try SandboxPolicyCheck.validate(policy([]), baseline: SeatbeltProfileTests.baseline()) }
    }

    /// No write allowance follows the deny line (it is the last write-related allow/deny before the link, clone and R-R1
    /// rules).
    @Test func noWriteAllowFollowsIt() throws {
        let lines = SeatbeltProfileTests.lines(SeatbeltProfile.render(try Self.policy(denyWrite: [Self.ws + "/.claude"]),
                                                                      baseline: SeatbeltProfileTests.baseline(), proxyPort: nil))
        let deny = try #require(lines.firstIndex { $0.hasPrefix("(deny file-write* file-link (subpath") })
        #expect(!lines[(deny + 1)...].contains { $0.hasPrefix("(allow file-write") || $0.hasPrefix("(allow default") })
    }
}
