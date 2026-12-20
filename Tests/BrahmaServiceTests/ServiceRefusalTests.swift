import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
import BrahmaSafety

/// Final review F4: a service that refuses to start leaves its reason where the app that started it reads it, and names the
/// refusal in its log.
@Suite(.scratch, .timeLimit(.minutes(2)))
struct ServiceRefusalTests {
    @Test func aRefusalIsRecordedNamedInTheLogAndClearedByTheNextStart() async throws {
        let h = try ServiceHarness()
        try FileManager.default.createDirectory(at: h.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's private mode
        try Data("not a socket".utf8).write(to: h.paths.serviceSocket)
        let service = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == 0)
        let recorded = try #require(ServiceRefusal.read(h.paths))
        #expect(recorded == (await service.refusal))
        #expect(recorded.hasPrefix("the engine socket could not be opened: "))
        let file = h.paths.runDir.appending(path: ServiceRefusal.name)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.uint16Value == 0o600)
        let log = try String(contentsOf: h.paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
        let line = try #require(log.split(separator: "\n").last { $0.contains("refused before start") })
        #expect(line.contains("the socket could not be opened"), "\(line)")

        // A service that starts removes it: an old reason never outlives the refusal.
        try FileManager.default.removeItem(at: h.paths.serviceSocket)
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(ServiceRefusal.read(h.paths) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try await h.stop() == 0)
    }

    /// Nothing is created for a record: a data home that is not there (here one whose socket path is too long) stays absent.
    @Test func aRefusalNeverCreatesTheDataHome() async throws {
        let base = try tempDir()
        let home = base.appending(path: String(repeating: "h", count: 120), directoryHint: .isDirectory)
        let paths = BrahmaPaths(home: home, workspaces: base.appending(path: "ws", directoryHint: .isDirectory))
        let h = try ServiceHarness()
        let service = EngineService(paths: paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == 0)
        #expect(await service.refusal == EngineSocket.tooLong(path: paths.serviceSocket.path))
        #expect(!FileManager.default.fileExists(atPath: home.path))
        #expect(ServiceRefusal.read(paths) == nil)
        #expect(!ServiceRefusal.record("x", paths: paths))
    }

    /// The record is one printable line, and is honoured only as the service wrote it.
    @Test func theRecordIsOneLineFromAPrivatePlainFile() throws {
        let paths = try LoginPathTests.paths()
        let file = paths.runDir.appending(path: ServiceRefusal.name)
        #expect(ServiceRefusal.read(paths) == nil)
        #expect(ServiceRefusal.record("  the data home is refused:\n\u{1B}[31m mode 0755\u{7}  ", paths: paths))
        #expect(ServiceRefusal.read(paths) == "the data home is refused:  [31m mode 0755")
        #expect(ServiceRefusal.record(String(repeating: "é", count: 5000), paths: paths))
        #expect((ServiceRefusal.read(paths)?.utf8.count ?? 0) == ServiceRefusal.maxBytes)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)   // exec-bit fixture: a mode others can read
        #expect(ServiceRefusal.read(paths) == nil)
        try FileManager.default.removeItem(at: file)
        let elsewhere = try tempDir().appending(path: "planted")
        try Data("planted".utf8).write(to: elsewhere)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: elsewhere.path)   // exec-bit fixture: 0600 like the real one
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        #expect(ServiceRefusal.read(paths) == nil, "a link is never followed")
        try ServiceRefusal.clear(paths)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: elsewhere, encoding: .utf8) == "planted", "only the link went")
        try ServiceRefusal.clear(paths)
    }
}
