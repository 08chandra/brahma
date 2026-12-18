import Darwin
import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// F1 follow-up: an agent's shell never opens the vault to print company text, and an error line never prints a database row or,
/// while a stored secret can't be read, company text.
@Suite(.scratch, .processTier) struct CLIErrorTextTests {
    static let heldLine = "company text is held"

    /// Runs the CLI with the file vault replaced by a named pipe. Whoever opens the pipe to read waits until this side opens it
    /// to write, so an open can't be missed. Returns whether the vault was opened.
    private func runWatchingVault(_ args: [String], _ h: CLIGateHome, env: [String: String]) throws
        -> (opened: Bool, status: Int32, stdout: String, stderr: String) {
        let vault = ownerPaths(h.owner.url).home.appending(path: "secrets/vault.json")
        try FileManager.default.removeItem(at: vault)
        try #require(mkfifo(vault.path, 0o600) == 0)
        let files = h.owner.url.appending(path: "watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let outFile = files.appending(path: "out"), errFile = files.appending(path: "err")
        for f in [outFile, errFile] { try Data().write(to: f) }
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: h.owner.url).merging(env) { _, new in new }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = try FileHandle(forWritingTo: outFile)
        p.standardError = try FileHandle(forWritingTo: errFile)
        try p.run()
        var opened = false
        while p.isRunning {
            let fd = open(vault.path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { opened = true; close(fd) }
            usleep(2_000)
        }
        TestReap.wait(p, limit: TestReap.runLimit)
        return (opened, p.terminationStatus, try String(contentsOf: outFile, encoding: .utf8), try String(contentsOf: errFile, encoding: .utf8))
    }

    @Test func agentShellNeverOpensTheVault() throws {
        #expect(OwnerShellGuard.turnVariables.count == 3)
        for name in OwnerShellGuard.turnVariables {
            for args in [["items", "list", "acme"], ["inbox", "list", "acme"], ["notices"], ["items", "show", "acme", "NOPE-1"]] {
                let h = try CLIGateHome()
                try h.seedWork(CLIGateHome.value)
                try h.seedRest(CLIGateHome.value)
                try h.storeSecret()
                let r = try runWatchingVault(args, h, env: [name: "x"])
                #expect(!r.opened, "\(name) \(args)")
                #expect(!(r.stdout + r.stderr).contains(CLIGateHome.value), "\(name) \(args): \(r)")
                #expect((r.stdout + r.stderr).contains("(held)"), "\(name) \(args): \(r)")
                #expect(r.stderr.components(separatedBy: Self.heldLine).count == 2, "\(name) \(args): \(r.stderr)")
                #expect(r.stderr.contains("company tools") && !r.stderr.contains("brahma secret load"), "\(name) \(args): \(r.stderr)")
            }
        }
    }

    /// The detector works: the owner's own shell does open the vault.
    @Test func ownerShellOpensTheVault() throws {
        let h = try CLIGateHome()
        try h.seedWork("plain")
        try h.storeSecret()
        let r = try runWatchingVault(["items", "list", "acme"], h, env: [:])
        #expect(r.opened && r.stderr.contains("brahma secret load"), "\(r)")
    }

    @Test func agentShellWithoutASecretPrintsAsBefore() throws {
        let h = try CLIGateHome()
        try h.seedWork("plain"); try h.seedRest("plain")
        var shown = 0
        // The vacancies' notes are the owner's alone; a command only the owner may run refuses, as it did.
        for args in CLIGateHome.work + CLIGateHome.rest where args[0] != "org" {
            let owner = try h.run(args)
            for name in OwnerShellGuard.turnVariables {
                let agent = try planOBrahma(args, home: h.owner.url, env: [name: "x"])
                if agent.stderr.contains("owner commands can't run inside an agent turn") { continue }
                shown += 1
                #expect(agent.status == owner.status && agent.stdout == owner.stdout && !agent.stderr.contains(Self.heldLine), "\(name) \(args): \(agent)")
            }
        }
        #expect(shown >= 3 * 10, "\(shown)")
    }

    // MARK: Rows in errors

    private static let rowText = "row-text-in-the-database"

    @Test func errorTextNeverHoldsARow() throws {
        let db = try DatabaseQueue()
        var caught: [any Error] = []
        for sql in ["SELECT NULL AS n, '\(Self.rowText)' AS t", "SELECT '\(Self.rowText)' AS n"] {
            do { _ = try db.read { try Row.fetchOne($0, sql: sql)!.decode(Date.self, forColumn: "n") } } catch { caught.append(error) }
        }
        do { _ = try db.read { try Row.fetchOne($0, sql: "SELECT '\(Self.rowText)' AS t")!.decode(Int.self, forColumn: "missing") } } catch { caught.append(error) }
        #expect(caught.count == 3)
        for error in caught {
            #expect("\(error)".contains(Self.rowText), "the raw text does hold it")
            #expect(ErrorText.shown(error) == "a database row could not be decoded (RowDecodingError)")
            // Engine code that put the error in a text of its own.
            #expect(ErrorText.withoutRow("backup failed: \(error)") == "backup failed: a database row could not be decoded (RowDecodingError)")
        }
        enum Kind: String, Decodable { case one }
        let decoding = #expect(throws: DecodingError.self) { try JSONDecoder().decode([Kind].self, from: Data("[\"\(Self.rowText)\"]".utf8)) }
        #expect(ErrorText.shown(try #require(decoding)) == "data could not be decoded (DecodingError)")
        #expect(ErrorText.shown(StoreError.notFound) == "\(StoreError.notFound)")
        #expect(ErrorText.withoutRow("could not decode it; see the row: none") == "could not decode it; see the row: none")
    }

    /// An error no command catches (ArgumentParser prints it) and ones a command prints itself.
    @Test func cliErrorsNeverPrintARow() throws {
        for secret in [nil, "unrelated-value-9921"] {
            let h = try CLIGateHome()
            try h.seedWork(Self.rowText)
            if let secret { try h.storeSecret(secret) }
            try h.sql("UPDATE workItem SET createdAt = 'not a date'")
            try h.sql("UPDATE agent SET createdAt = 'not a date'")
            for args in [["items", "list", "acme"], ["items", "show", "acme", "ACME-2"], ["org", "acme"], ["kb", "acme", "list"],
                         ["resource", "acme", "list"], ["measure", "acme"]] {
                let r = try h.run(args)
                #expect(!r.stderr.contains(Self.rowText) && !r.stderr.contains("row: ["), "\(args): \(r.stderr)")
                if args[0] == "items" { #expect(r.status == 1 && r.stderr.contains("could not be decoded (RowDecodingError)"), "\(args): \(r)") }
            }
        }
    }

    // MARK: Company text in errors

    @Test func errorLinesHoldCompanyTextWhileASecretCannotBeRead() throws {
        let h = try CLIGateHome()
        let name = "Plum \(CLIGateHome.value)"
        try h.sql("UPDATE company SET name = ? WHERE id = ?", [name, h.company.id])
        let commands = [["items", "show", "acme", "NOPE-1"], ["inbox", "show", "acme", "A-99"], ["log", "acme", "#nowhere"], ["transcript", "acme", "@nobody"]]
        for args in commands { #expect(try h.run(args).stderr.contains(name), "\(args) names the company") }
        try h.storeSecret()
        for args in commands {
            let r = try h.run(args)
            #expect(r.status == 1 && r.stderr.contains("Plum \(CLIGateHome.marker)") && !r.stderr.contains(CLIGateHome.value), "\(args): \(r.stderr)")
        }
        try h.storeUnreadableSecret()
        for args in commands {
            let r = try h.run(args)
            #expect(r.status == 1 && !r.stderr.contains("Plum") && r.stderr.contains("(held)"), "\(args): \(r.stderr)")
            #expect(r.stderr.components(separatedBy: Self.heldLine).count == 2, "\(args): \(r.stderr)")
        }
        // The engine's own words stay: the owner still learns what went wrong.
        #expect(try h.run(["items", "show", "acme", "NOPE-1"]).stderr.contains("no work item (held) in (held)"))
        #expect(try planOBrahma(["inbox", "show", "acme", "A-1"], home: h.owner.url, env: ["BRAHMA_AGENT_ID": "x"]).stderr
            .contains("owner commands can't run inside an agent turn (BRAHMA_AGENT_ID is set)"))
    }

    /// `access approve` refuses a read path that no longer is the directory asked for, and quotes it.
    @Test func aRefusalQuotingAStoredValueIsGated() throws {
        let h = try CLIGateHome()
        let ask = try h.store.propose(companyId: h.company.id, by: .agent(h.agent.id), kind: .other, risk: .high, category: "general", title: "t", summary: "s")
        // The directory is gone since it was asked for.
        let path = "/usr/share/man/\(CLIGateHome.value)"
        let details = Grants.details(RequestedGrant(kind: .readPath, value: path, duration: .always))
        let payload = String(decoding: try JSONEncoder().encode(["details": details]), as: UTF8.self)
        try h.sql("UPDATE ask SET status = 'pendingOwner', kind = 'grant', payload = ? WHERE id = ?", [payload, ask.id])
        let before = try h.run(["access", "approve", "acme", ask.ref, "--scope", "agent", "--duration", "always"])
        #expect(before.status == 1 && before.stderr.contains(CLIGateHome.value), "\(before)")
        try h.storeSecret()
        let r = try h.run(["access", "approve", "acme", ask.ref, "--scope", "agent", "--duration", "always"])
        #expect(r.status == 1 && !r.stderr.contains(CLIGateHome.value) && r.stderr.contains("[redacted"), "\(r)")
        try h.storeUnreadableSecret()
        let held = try h.run(["access", "approve", "acme", ask.ref, "--scope", "agent", "--duration", "always"])
        #expect(held.status == 1 && !held.stderr.contains("/usr/share") && held.stderr.contains("(held"), "\(held)")
    }

    /// The vault can't even be opened: one line each, no loop through `fail`.
    @Test func aVaultThatCannotBeOpenedHoldsOnce() throws {
        let h = try CLIGateHome()
        try h.storeSecret()
        try Data("not json".utf8).write(to: ownerPaths(h.owner.url).home.appending(path: "secrets/vault.json"))
        let r = try h.run(["items", "show", "acme", "NOPE-1"])
        #expect(r.status == 1 && r.stderr.components(separatedBy: Self.heldLine).count == 2, "\(r)")
        #expect(r.stderr.components(separatedBy: "no work item (held) in (held)").count == 2, "\(r)")
    }
}
