import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan R Task 16 (ruling 18), at the CLI: `brahma stop` with a wedged service socket (it accepts and never answers) returns
/// promptly with its output unchanged; the nudge it adds is bounded and send-only. The library-level stop checks with a
/// running service are `ServiceKillSwitchTests` (BrahmaServiceTests).
@Suite(.scratch, .processTier, .serialized) struct ServiceKillSwitchCLITests {
    struct Run { let status: Int32; let stdout: String; let stderr: String; let took: Duration }

    static func brahma(_ args: [String], home: URL) throws -> Run {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: home)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        let began = AwakeTime.now
        try p.run()
        nonisolated(unsafe) var errData = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); drained.signal() }  // scope-escape: reads a pipe, makes no scratch dirs
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        TestReap.wait(p, limit: TestReap.runLimit)
        return Run(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
                   stderr: String(decoding: errData, as: UTF8.self), took: AwakeTime.now - began)
    }

    /// The stop line carries the wall-clock time; everything else is compared as printed.
    static func scrubbed(_ text: String) -> String {
        text.replacing(/since \d{1,2}:\d{2}(?: ?[AP]M)?/, with: "since <TIME>")   // as CLIOutputFreezeTests scrubs it
    }

    /// A wedged socket at the service's name, listening and never accepting (a client's connect waits in the backlog).
    static func wedge(_ paths: BrahmaPaths) throws -> Int32 {
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's private mode, as the service makes it
        return try LocalSocket.listen(runDir: paths.runDir.path, name: paths.serviceSocket.lastPathComponent)
    }

    @Test(.ownThread) func stopReturnsPromptlyWithWedgedSocket() throws {
        let home = try Scratch.homeDir()
        try #require(try initOwnerKey(home: home) == 0, "brahma owner init failed under script")
        let paths = ownerPaths(home)
        try Store(path: paths.database.path, migrations: .apply).close()
        let plain = try Self.brahma(["stop", "--note", "drill"], home: home)
        #expect(plain.status == 0, "\(plain.stderr)")
        #expect(try Self.brahma(["resume"], home: home).status == 0)
        let listener = try Self.wedge(paths)
        defer {
            _ = Darwin.close(listener)
            _ = Darwin.unlink(paths.serviceSocket.path)
        }
        let wedged = try Self.brahma(["stop", "--note", "drill"], home: home)
        #expect(wedged.status == 0, "\(wedged.stderr)")
        #expect(wedged.took - plain.took < .seconds(1), "the nudge is bounded: \(wedged.took) vs \(plain.took)")
        #expect(Self.scrubbed(wedged.stdout) == Self.scrubbed(plain.stdout), "the output is unchanged")
        #expect(wedged.stderr == plain.stderr)
    }

    /// The stop's stdout with a service socket present is byte for byte the frozen one (`cli-golden/state.txt`'s stop lines).
    @Test func stopOutputUnchanged() throws {
        let home = try Scratch.homeDir()
        try #require(try initOwnerKey(home: home) == 0, "brahma owner init failed under script")
        let paths = ownerPaths(home)
        try Store(path: paths.database.path, migrations: .apply).close()
        let listener = try Self.wedge(paths)
        defer {
            _ = Darwin.close(listener)
            _ = Darwin.unlink(paths.serviceSocket.path)
        }
        let run = try Self.brahma(["stop", "--note", "drill"], home: home)
        #expect(run.status == 0, "\(run.stderr)")
        let golden = try String(contentsOf: PackageManifest.packageRoot.appending(path: "Tests/BrahmaCLITests/Fixtures/cli-golden/state.txt"), encoding: .utf8)
        let frozen = try #require(golden.components(separatedBy: "$ brahma stop --note drill\n[status 0]\n[stdout]\n").dropFirst().first?
            .components(separatedBy: "[stderr]\n").first)
        #expect(Self.scrubbed(run.stdout) == frozen, "the stop's stdout is the frozen one")
    }
}
