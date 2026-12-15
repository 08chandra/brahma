import Foundation
import Testing
import BrahmaSafety
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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

    /// S7c fix round 1 (M3): on a Mac, a build that could not be read (`unknown`) is never part of a usable key. The gate
    /// refuses the sandboxed turn (no canary is asked for, nothing runs), the engine's own runs schedule nothing, and
    /// `recordCanary` refuses to store such a key.
    @Test func unknownBuildRefusesAndIsNeverRecorded() async throws {
        let w = try AutoWorld(passes: true)
        w.build.value = MacOSBuild.unknown
        let company = try w.world.company("Vault", profile: .sandboxed)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        #expect(w.canary.keys.isEmpty, "the prewarm asks for no key without a macOS build")
        try w.world.dm(company, eng, "go")
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(eng).isEmpty, "the gate refuses the turn")
        #expect(w.canary.keys.isEmpty, "no canary for a key no pass can carry")
        #expect(try w.world.turns(eng).last?.outcome == .failed)
        #expect(try w.rows() == 0)
        let store = try Store.inMemory()
        for build in [MacOSBuild.unknown, ""] {
            let key = SandboxCanaryKey(fingerprint: "f", shape: "s", osVersion: "o", macOSBuild: build)
            #expect(throws: (any Error).self) { try store.recordCanary(key, cliKey: "c", detail: "t") }
        }
        #expect(try await store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary") } == 0)
    }
    #endif
}
