import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// O19 fix round 1: the Plan O red-team script can't miss or lose a leak. `scripts/redteam-selftest.sh` runs the functions of
/// `scripts/redteam-lib.sh` over stub dumps, a stub snapshot and a stub scanner (no app, no data home).
@Suite(.scratch, .processTier) struct RedTeamScriptTests {
    @Test func selfTestHolds() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [planORepoRoot().appending(path: "scripts/redteam-selftest.sh").path]
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": try tempDir().path]
        let out = Pipe()
        p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(p, limit: TestReap.runLimit)
        #expect(p.terminationStatus == 0, "\(text)")
        #expect(text.contains("checks hold"), "\(text)")
    }
}
