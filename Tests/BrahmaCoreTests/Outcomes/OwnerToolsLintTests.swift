import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O3 (spec §6.1.3): the owner client's code names no owner-only API, and `CompanyTools` serves exactly what it
/// served before `MCPServer` was made generic.
@Suite(.scratch) struct OwnerToolsLintTests {
    static let forbidden = ["OwnerPrincipal", "ownerDecide", "ownerAnswer", "acknowledge(", "approveAccess", "revokeGrant",
                            "setAutonomy", "vouch", "purge", "provideSecret", "knownSecretValues(",
                            // Plan O Task O13 fix round: What next's owner paths.
                            "ownerChoose", "requestNextTasks",
                            // Plan O Task O15: the setup card's dismissal.
                            "dismissSetup", "restoreSetup"]
    static let files = ["Sources/BrahmaCore/MCP/OwnerTools.swift", "Sources/BrahmaCore/Outcomes/ClientProposals.swift"]

    @Test func ownerToolsNameNoOwnerOnlyApi() throws {
        var scanned = 0
        for file in Self.files {
            let url = planORepoRoot().appending(path: file)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            scanned += 1
            let code = planOCommentBlanked(text)
            for name in Self.forbidden {
                #expect(!code.contains(name), "\(file) mentions \(name)")
            }
        }
        #expect(scanned >= 1, "OwnerTools.swift must exist")
    }

    /// The lint itself catches a mention in code, and ignores one in a comment.
    @Test func lintSeesCodeNotComments() {
        #expect(planOCommentBlanked("let x = 1 // ownerDecide").contains("ownerDecide") == false)
        #expect(planOCommentBlanked("store.ownerDecide(x)").contains("ownerDecide"))
    }

    /// CompanyToolsUnchanged: `initialize` and `tools/list` of an agent's work-turn server, byte for byte as the frozen file.
    /// Changes need a ruling; additive optional fields only (X6a-R11: `create_work_item`'s `regression_of`, `revert_of`).
    @Test func CompanyToolsUnchanged() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Initech", goal: "g", workspacesRoot: try tempDir())
        let eng = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        let server = MCPServer(tools: CompanyTools(store: store, companyId: company.id, agentId: eng.id))
        let initialize = try #require(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        let list = try #require(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        // A notification is never answered.
        #expect(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let actual = initialize + "\n" + list + "\n"
        let fixture = planORepoRoot().appending(path: "Tests/BrahmaCoreTests/Fixtures/frozen/company-tools-list.txt")
        if ProcessInfo.processInfo.environment["BRAHMA_UPDATE_FROZEN"] == "1" {
            try actual.write(to: fixture, atomically: true, encoding: .utf8)
        }
        let expected = try String(contentsOf: fixture, encoding: .utf8)
        #expect(actual == expected)
    }
}
