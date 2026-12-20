import Testing
import Foundation
@testable import BrahmaService
import BrahmaCore
import BrahmaEngineClient
import BrahmaFoundation
import BrahmaSafety

/// The service's log (Plan R Task 15): rotated at start past 20 MiB, three kept, the oldest removed; and what a line may
/// hold (coordinator ruling, SVC-5): engine-written text and ids only, every line through the secret gate, fail closed.
@Suite(.scratch, .timeLimit(.minutes(1)))
struct ServiceLogTests {
    static func paths() throws -> BrahmaPaths {
        // The data home and the workspaces apart, as the data-home guard requires.
        BrahmaPaths(home: try tempDir(), workspaces: try tempDir().appending(path: "workspaces", directoryHint: .isDirectory))
    }

    static func write(_ marker: String, bytes: Int = 0, to url: URL) throws {
        var data = Data(marker.utf8)
        if bytes > data.count { data.append(Data(repeating: 0x2e, count: bytes - data.count)) }
        try data.write(to: url)
    }

    static func head(_ url: URL, _ count: Int) throws -> String {
        String(decoding: try Data(contentsOf: url).prefix(count), as: UTF8.self)
    }

    static func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func rotatesOver20MBKeeps3() throws {
        let paths = try Self.paths()
        let logs = paths.logsDir
        let log = logs.appending(path: ServiceLog.fileName)
        func rotated(_ n: Int) -> URL { logs.appending(path: "\(ServiceLog.fileName).\(n)") }

        // The first open makes logs/ (0700) and an empty engine.log (0600).
        try ServiceLog.fileForRun(paths: paths).close()
        #expect(try Self.mode(logs) == 0o700)
        #expect(try Self.mode(log) == 0o600)
        #expect(try Data(contentsOf: log).isEmpty)

        // At the threshold: no rotation.
        try Self.write("current", bytes: Int(ServiceLog.rotateBytes), to: log)
        try ServiceLog.fileForRun(paths: paths).close()
        #expect(try Self.head(log, 7) == "current")
        #expect(!FileManager.default.fileExists(atPath: rotated(1).path))

        // Over it, with three rotated files already: each moves up one, the oldest is removed, a fresh log begins.
        try Self.write("current", bytes: Int(ServiceLog.rotateBytes) + 1, to: log)
        try Self.write("one", to: rotated(1))
        try Self.write("two", to: rotated(2))
        try Self.write("three", to: rotated(3))
        let handle = try ServiceLog.fileForRun(paths: paths)
        try handle.write(contentsOf: Data("fresh\n".utf8))
        try handle.close()
        #expect(try String(decoding: Data(contentsOf: log), as: UTF8.self) == "fresh\n")
        #expect(try Self.head(rotated(1), 7) == "current")
        #expect(try Self.head(rotated(2), 3) == "one")
        #expect(try Self.head(rotated(3), 3) == "two")
        #expect(!FileManager.default.fileExists(atPath: rotated(4).path), "three kept")
        let names = try FileManager.default.contentsOfDirectory(atPath: logs.path).sorted()
        #expect(names == ["engine.log", "engine.log.1", "engine.log.2", "engine.log.3"])
    }

    /// SVC-7 review m4: the process-output file (launchd appends to it all run long) is emptied in place during a run too,
    /// once it is over `rotateBytes`, never renamed.
    @Test func captureFileTrimmedDuringTheRun() throws {
        let paths = try Self.paths()
        let log = try ServiceLog(paths: paths, captureCheckEvery: 2, captureCheckInterval: nil)
        let capture = paths.logsDir.appending(path: ServiceLog.captureFileName)
        try Self.write("output", bytes: Int(ServiceLog.rotateBytes) + 1, to: capture)
        let inode = try #require(try FileManager.default.attributesOfItem(atPath: capture.path)[.systemFileNumber] as? NSNumber)
        log.write("one")
        #expect(try Data(contentsOf: capture).count > Int(ServiceLog.rotateBytes), "checked every 2 lines")
        log.write("two")
        #expect(try Data(contentsOf: capture).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: capture.path)[.systemFileNumber] as? NSNumber == inode, "never renamed")
        // At the threshold it is kept.
        try Self.write("output", bytes: Int(ServiceLog.rotateBytes), to: capture)
        log.write("three")
        log.write("four")
        #expect(try Self.head(capture, 6) == "output")
    }

    /// A linked `logs` directory is refused, never followed.
    @Test func linkedLogsDirectoryRefused() throws {
        let paths = try Self.paths()
        let elsewhere = try tempDir()
        try FileManager.default.createSymbolicLink(at: paths.logsDir, withDestinationURL: elsewhere)
        #expect(throws: (any Error).self) { try ServiceLog.fileForRun(paths: paths) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    /// Coordinator ruling (SVC-5): a line built from a company's name or a stored secret's value never reaches the log.
    /// A name is not an id (`[not an id]`); an id-shaped secret is redacted by the Store's gate; and with no gate, or a gate
    /// that cannot vouch for the line (its redactor behind the database), the line's free text is withheld.
    @Test func companyNameAndStoredSecretNeverLogged() throws {
        let paths = try Self.paths()
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try store.createCompany(name: "Acme Rockets", goal: "g", workspacesRoot: paths.workspaces)
        let secret = UUID().uuidString.lowercased()   // a secret shaped like an id, so `.id` lets it through to the gate
        let vault = MemoryVault()
        try store.setSecret(companyId: company.id, name: "API_KEY", value: secret, isTest: false, vault: vault)
        let time = Date(timeIntervalSince1970: 0)

        // A name is never written, gate or not.
        let named = ServiceLog.line(time: time, event: "company paused", fields: ["company": .id(company.name)],
                                    gate: { $0 })
        #expect(!named.contains("Acme") && named.contains("company=[not an id]"), "\(named)")

        // No gate: the free text is withheld.
        let ungated = ServiceLog.line(time: time, event: "turn ended", fields: ["agent": .id(secret), "pid": .int(42)], gate: nil)
        #expect(!ungated.contains(secret) && ungated.contains("agent=[withheld]") && ungated.contains("pid=42"), "\(ungated)")

        // A gate that cannot vouch for the line (the Store's, its redactor behind the secret just stored): withheld too.
        let gate = ServiceLog.storeGate(store)
        let unloaded = ServiceLog.line(time: time, event: "turn ended", fields: ["agent": .id(secret)], gate: gate)
        #expect(!unloaded.contains(secret) && unloaded.contains("agent=[withheld]"), "\(unloaded)")

        // The secrets loaded: the Store's gate redacts the stored value.
        _ = try store.ownerLoadSecrets(vault: vault)
        let gated = ServiceLog.line(time: time, event: "turn ended", fields: ["agent": .id(secret), "company": .id(company.id)],
                                    gate: gate)
        #expect(!gated.contains(secret), "\(gated)")
        #expect(gated.contains(company.id.lowercased()), "an id that is no secret is kept: \(gated)")

        // Through the file: the same rules.
        let log = try ServiceLog(paths: paths)
        log.write("company paused", ["company": .id(company.name), "agent": .id(secret)])
        log.setGate(gate)
        log.write("turn ended", ["agent": .id(secret)])
        let text = try String(decoding: Data(contentsOf: paths.logsDir.appending(path: ServiceLog.fileName)), as: UTF8.self)
        #expect(!text.contains("Acme") && !text.contains(secret), "\(text)")
        #expect(text.split(separator: "\n").count == 2)
    }

    /// An error is written as its type and code, never its text (which may quote a path or a name).
    @Test func errorsWriteTypeNotText() {
        struct Named: Error, CustomStringConvertible { var description: String { "Acme Rockets at /Users/x/workspaces/acme" } }
        let line = ServiceLog.line(time: Date(timeIntervalSince1970: 0), event: "start failed", fields: ["error": .error(Named())],
                                   gate: nil)
        #expect(!line.contains("Acme") && !line.contains("/Users") && line.contains("error=Named"), "\(line)")
        let state = ServiceLog.line(time: Date(timeIntervalSince1970: 0), event: "state", fields: ["to": .state(.failed("Acme's db"))],
                                    gate: nil)
        #expect(state.hasSuffix("to=failed"), "\(state)")
    }
}
