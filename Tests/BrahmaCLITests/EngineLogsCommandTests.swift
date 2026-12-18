import Testing
import Foundation
import BrahmaCore
import BrahmaService

/// SVC-7 review fix 4: `brahma engine logs --stderr` shows the service process's own output (launchd's `StandardErrorPath`,
/// an unmanaged run's output: `ServiceLog.captureFileName`, never the file `ServiceLog` rotates) through the secret gate.
@Suite(.scratch, .processTier) struct EngineLogsCommandTests {
    /// Runs the built `brahma` with `stdin` (the `cliEnvironment` stores and the unmanaged switch).
    static func brahma(_ args: [String], home: URL, stdin: String = "") throws -> CLIRun {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: home)
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        try p.run()
        inp.fileHandleForWriting.write(Data(stdin.utf8))
        try inp.fileHandleForWriting.close()
        nonisolated(unsafe) var errData = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); drained.signal() }  // scope-escape: reads a pipe, makes no scratch dirs
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        TestReap.wait(p, limit: TestReap.runLimit)
        return CLIRun(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
    }

    static func writeCapture(_ home: URL, _ lines: [String]) throws {
        let logs = ownerPaths(home).logsDir
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: logs.appending(path: ServiceLog.captureFileName))
    }

    @Test func capturedOutputWithholdsStoredValues() throws {
        let owner = try OwnerTestHome()
        let created = try Self.brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
        try #require(created.status == 0, "\(created.stderr)")
        let value = "tok-" + String(repeating: "q7", count: 12)
        let set = try Self.brahma(["secret", "set", "acme", "SOME_API_TOKEN"], home: owner.url, stdin: value + "\n")
        try #require(set.status == 0, "\(set.stderr)")
        try Self.writeCapture(owner.url, ["brahma: the gateway started", "a tool printed \(value) here"])
        let shown = try Self.brahma(["engine", "logs", "--stderr"], home: owner.url)
        #expect(shown.status == 0, "\(shown.stderr)")
        #expect(shown.stdout.contains("brahma: the gateway started"), "\(shown.stdout)")
        #expect(!shown.stdout.contains(value), "a stored value never leaves through the captured output: \(shown.stdout)")
        // The service's own log is a different file: the captured lines are not in it.
        let log = try Self.brahma(["engine", "logs"], home: owner.url)
        #expect(!log.stdout.contains("gateway started"))
    }

    @Test func capturedOutputWithoutADatabaseIsShown() throws {
        let owner = try OwnerTestHome()
        try Self.writeCapture(owner.url, ["first", "second"])
        let shown = try Self.brahma(["engine", "logs", "--stderr", "--lines", "1"], home: owner.url)
        #expect(shown.status == 0, "\(shown.stderr)")
        #expect(shown.stdout == "second\n", "\(shown.stdout)")
    }
}
