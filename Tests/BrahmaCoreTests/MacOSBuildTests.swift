import Foundation
import Testing
import BrahmaSafety
@testable import BrahmaCore

/// Plan S Task S7c (addendum §5): the macOS build joins the canary key. `MacOSBuild.current()` reads `kern.osversion` once per
/// process, with no spawn; it must equal what `sw_vers -buildVersion` prints.
@Suite(.scratch) struct MacOSBuildTests {
    #if canImport(Darwin)
    @Test func matchesSwVers() throws {
        let out = try Spawn.run("/usr/bin/sw_vers", ["-buildVersion"], cwd: URL(fileURLWithPath: "/", isDirectory: true),
                                env: ["PATH": "/usr/bin:/bin"], timeout: .seconds(10), outputCap: 4096)
        #expect(out.status == 0)
        let expected = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!expected.isEmpty)
        #expect(MacOSBuild.current() == expected)
        #expect(MacOSBuild.current() != MacOSBuild.unknown)
        // Read once per process: the same value every call.
        #expect(MacOSBuild.current() == MacOSBuild.current())
    }
    #endif
}
