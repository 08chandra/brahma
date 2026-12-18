import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `brahma` as the owner runs it, with the test home's file stores (never the Keychain).
private func itemCLI(_ args: [String], home: URL) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    p.environment = cliEnvironment(home: home)
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// X8 final wave: the owner's item listings mark an item that carries outside content `[EXTERNAL]` after its title; a clean
/// item's line is unchanged (additive).
@Suite(.scratch) struct TaintedTitleCLITests {
    @Test(.tags(.process)) func itemListShowAndSprintMarkTaintedTitles() throws {
        let (owner, store, company) = try IssuesTrustCommandTests.home()
        let clean = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Clean one"))
        let dirty = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Outside one"))
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", arguments: [dirty.id])
        }
        let listed = try itemCLI(["items", "list", "Acme"], home: owner.url)
        #expect(listed.status == 0, "\(listed.stderr)")
        let lines = listed.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.hasPrefix(clean.key) && $0.hasSuffix("  Clean one") }, "\(listed.stdout)")
        #expect(lines.contains { $0.hasPrefix(dirty.key) && $0.hasSuffix("  Outside one  [EXTERNAL]") }, "\(listed.stdout)")
        let shown = try itemCLI(["items", "show", "Acme", dirty.key], home: owner.url)
        #expect(shown.stdout.hasPrefix("\(dirty.key)  Outside one  [EXTERNAL]\n"), "\(shown.stdout)")
        let shownClean = try itemCLI(["items", "show", "Acme", clean.key], home: owner.url)
        #expect(shownClean.stdout.hasPrefix("\(clean.key)  Clean one\n"), "\(shownClean.stdout)")
    }
}
