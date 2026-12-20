import Testing
import Foundation
@testable import BrahmaService
import BrahmaCore
import BrahmaEngineClient
import BrahmaFoundation
import BrahmaSafety

/// The service log's timer, on the real clock (process tier; the log's rules are unit-tested in `ServiceLogTests`).
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct ServiceLogProcessTests {
    /// Final review F7: a service that writes no log line still empties the process-output file once it is over
    /// `rotateBytes` (the engine's own lines land there at every tick): on a timer, in place, and only while the log lives.
    @Test func captureFileTrimmedOnATimerWithoutAnyLogLine() async throws {
        let paths = try ServiceLogTests.paths()
        var log: ServiceLog? = try ServiceLog(paths: paths, captureCheckInterval: .milliseconds(50))
        let capture = paths.logsDir.appending(path: ServiceLog.captureFileName)
        try ServiceLogTests.write("output", bytes: Int(ServiceLog.rotateBytes) + 1, to: capture)
        let inode = try #require(try FileManager.default.attributesOfItem(atPath: capture.path)[.systemFileNumber] as? NSNumber)
        var emptied = false
        for _ in 0..<600 where !emptied {
            try await Task.sleep(for: .milliseconds(50))
            emptied = try FileManager.default.attributesOfItem(atPath: capture.path)[.size] as? NSNumber == 0
        }
        #expect(emptied, "no log line was written; the timer emptied it")
        #expect(try FileManager.default.attributesOfItem(atPath: capture.path)[.systemFileNumber] as? NSNumber == inode, "never renamed")
        // At the threshold it is kept.
        try ServiceLogTests.write("output", bytes: Int(ServiceLog.rotateBytes), to: capture)
        try await Task.sleep(for: .milliseconds(400))
        #expect(try ServiceLogTests.head(capture, 6) == "output")
        // The timer ends with the log. A look already under way holds the log until it is done: waited for, or it would empty
        // the file written next.
        weak var closing = log
        log = nil
        for _ in 0..<600 where closing != nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(closing == nil, "the log never went")
        try ServiceLogTests.write("output", bytes: Int(ServiceLog.rotateBytes) + 1, to: capture)
        try await Task.sleep(for: .milliseconds(400))
        #expect(try ServiceLogTests.head(capture, 6) == "output", "no look after the log is gone")
    }
}
