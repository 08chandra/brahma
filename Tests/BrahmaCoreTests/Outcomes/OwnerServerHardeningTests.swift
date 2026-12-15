import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O5 (spec M1, M3): the owner's server is never in an agent turn's config, and the weak-profile doctor item warns
/// only when a client is paired.
@Suite(.scratch) struct OwnerServerHardeningTests {
    /// TurnConfigNeverNamesOwnerServer: every turn kind's compiled MCP config (work, review, audit).
    @Test func TurnConfigNeverNamesOwnerServer() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        let home = try tempDir()
        let paths = BrahmaPaths(home: home, workspaces: home)
        var configs: [String] = []
        for (review, audit) in [(nil as String?, false), ("ACME-1", false), (nil, true)] {
            let path = try MCPConfig.write(paths: paths, executable: "/usr/local/bin/brahma", agent: agent, turnToken: "tok", git: nil,
                                           reviewItem: review, audit: audit, environment: [:])
            configs.append(try String(contentsOfFile: path, encoding: .utf8))
        }
        for text in configs {
            #expect(!text.contains("owner-mcp")); #expect(!text.contains("--client")); #expect(!text.contains("brahma-owner"))
        }
    }

    @Test func weakProfileWarnsOnlyWithClient() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        _ = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try store.updateSandbox(companyId: company.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
        #expect(Doctor.ownerClientWeakProfileItem(store: store) == nil, "no client paired: nothing to warn about")
        try store.writer.write { db in
            try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES (?, 'laptop', ?, CURRENT_TIMESTAMP)",
                           arguments: [UUID().uuidString.lowercased(), String(repeating: "0", count: 64)])
        }
        let item = try #require(Doctor.ownerClientWeakProfileItem(store: store))
        #expect(item.status == .warn); #expect(item.name == "owner-client-weak-profile")
        // newItemsNeverFail: a report holding both new items is still ok.
        let report = DoctorReport(cliVersion: nil, items: [item, DoctorItem(name: "workspace-client-config", status: .warn, detail: "x")],
                                  checkedAt: Date())
        #expect(report.ok)
        try store.updateSandbox(companyId: company.id, SandboxPatch(profile: .sandboxed), userHome: try tempDir())
        #expect(Doctor.ownerClientWeakProfileItem(store: store) == nil)
    }
}
