import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// O19 fix round 1 item 10: the commands Plan O added that print company text (`brahma approvals`, `brahma owner-mcp list`) gate
/// stored values as `brahma results` does: `(withheld)` for a text that holds one, in any spelling the gate reads, `(held)` for
/// every company text when one can't be read. The JSON stays JSON.
@Suite(.scratch) struct PlanOCommandGateTests {
    static let stored = "gatestored" + "value9"

    struct Home {
        let owner: OwnerTestHome
        let store: Store
        let company: Company

        init() throws {
            owner = try OwnerTestHome()
            let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
            try #require(made.status == 0, "\(made.stderr)")
            store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
            company = try #require(try store.companies().first)
        }
        func store(_ value: String) throws {
            try store.setSecret(companyId: company.id, name: "GATE_KEY", value: value, isTest: true, vault: FileVault(home: ownerPaths(owner.url).home))
        }
        /// The row of a secret the vault has no value for.
        func addUnreadable(companyId: String? = nil) throws {
            try store.writer.write { db in
                _ = try store.upsertSecretMeta(db, companyId: companyId ?? company.id, name: "LOST_KEY", isTest: false, now: Date())
            }
        }
        func run(_ args: String...) throws -> (status: Int32, stdout: String, stderr: String) { try planOBrahma(args, home: owner.url) }
        func grant(_ number: Int, _ value: String, role: String = "engineer") throws {
            let grant = Grant(id: "g\(number)", companyId: company.id, number: number, askId: nil, kind: .webDomain, value: value, scope: .role,
                              scopeRef: role, requesterId: nil, duration: .always, sprintId: nil, expiresActive: nil, usesLeft: nil,
                              approvedBy: "owner", createdAt: Date())
            try store.writer.write { try grant.insert($0) }
        }
        func client(_ name: String, calls: [(tool: String, ref: String?)] = []) throws {
            try store.writer.write { db in
                try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES (?, ?, ?, CURRENT_TIMESTAMP)",
                               arguments: [name, name, String(repeating: "0", count: 64)])
                for call in calls {
                    var row = OwnerClientCall(id: nil, clientId: name, companyId: company.id, tool: call.tool, outcome: .ok, ref: call.ref,
                                              createdAt: Date())
                    try row.insert(db)
                }
            }
        }
    }

    @Test func approvalsWithholdAStoredValue() throws {
        let h = try Home()
        try h.grant(1, "docs.example.com")
        try h.grant(2, "\(Self.stored).example.com")
        try h.grant(3, "api.example.com", role: Self.stored)
        try h.grant(4, Self.stored.utf8.map { String(format: "%%%02X", $0) }.joined())
        try h.store(Self.stored)

        let text = try h.run("approvals", "Acme")
        #expect(text.status == 0, "\(text.stderr)")
        #expect(text.stdout.contains("  G-1 web_domain docs.example.com: For every engineer agent, until you revoke it\n"), "\(text.stdout)")
        #expect(text.stdout.contains("  G-2 web_domain (withheld): For every engineer agent, until you revoke it\n"), "\(text.stdout)")
        #expect(text.stdout.contains("  G-3 web_domain api.example.com: (withheld)\n"), "\(text.stdout)")
        #expect(text.stdout.contains("  G-4 web_domain (withheld): "), "\(text.stdout)")
        #expect(!text.stdout.contains(Self.stored))

        let json = try h.run("approvals", "Acme", "--json")
        #expect(json.status == 0 && !json.stdout.contains(Self.stored), "\(json.stdout)\(json.stderr)")
        let page = try JSONDecoder().decode(ApprovalPage.self, from: Data(json.stdout.utf8))
        #expect(page.standing.grants.map(\.value) == ["docs.example.com", "(withheld)", "api.example.com", "(withheld)"])
        #expect(page.standing.grants[2].phrase == "(withheld)")
    }

    @Test func approvalsHoldCompanyTextWhenASecretCantBeRead() throws {
        let h = try Home()
        try h.grant(1, "docs.example.com")
        try h.addUnreadable()
        let text = try h.run("approvals", "Acme")
        #expect(text.status == 0 && text.stdout.contains("  G-1 web_domain (held): (held)\n"), "\(text.stdout)")
        #expect(text.stderr.contains("a stored secret can't be read"), "\(text.stderr)")
        // The engine's own words stay.
        #expect(text.stdout.contains("Anything that spends money"))
        let json = try h.run("approvals", "Acme", "--json")
        let page = try JSONDecoder().decode(ApprovalPage.self, from: Data(json.stdout.utf8))
        #expect(page.standing.grants.map(\.value) == ["(held)"] && !json.stdout.contains("docs.example.com"), "\(json.stdout)")
    }

    /// Another company's stored value is withheld too.
    @Test func approvalsWithholdAnotherCompanysStoredValue() throws {
        let h = try Home()
        try h.grant(1, "\(Self.stored).example.com")
        let other = try h.store.createCompany(name: "Other", goal: "g", workspacesRoot: ownerPaths(h.owner.url).workspaces)
        try h.store.setSecret(companyId: other.id, name: "OTHER_KEY", value: Self.stored, isTest: false, vault: FileVault(home: ownerPaths(h.owner.url).home))
        let r = try h.run("approvals", "Acme")
        #expect(r.status == 0 && r.stdout.contains("  G-1 web_domain (withheld): ") && !r.stdout.contains(Self.stored), "\(r)")
    }

    /// The categories a pack adds are the pack author's words; the built-in ones are the engine's.
    @Test func approvalsGateThePacksCategories() throws {
        let h = try Home()
        var page = try ApprovalPolicyText.page(store: h.store, companyId: h.company.id)
        page.alwaysYours.categories.append(.init(category: "x-\(Self.stored)", plain: "About \(Self.stored)"))
        let gated = ApprovalPolicyText.gated(page, gate: GlobalSearch.TextGate(knownValues: [(name: "K", value: Self.stored)]))
        #expect(gated.alwaysYours.categories.last == .init(category: "(withheld)", plain: "(withheld)"))
        #expect(gated.alwaysYours.categories.dropLast() == page.alwaysYours.categories.dropLast())
        #expect(ApprovalPolicyText.gated(page, gate: nil).alwaysYours.categories.last == .init(category: "(held)", plain: "(held)"))
    }

    @Test func ownerClientListWithholdsAStoredValue() throws {
        let h = try Home()
        try h.client("laptop", calls: [("file_item", "ACME-1"), ("open", "x-\(Self.stored)")])
        try h.client(Self.stored, calls: [("status", nil)])
        try h.store(Self.stored)
        for args in [["owner-mcp", "list"], ["owner-mcp", "list", "--calls"]] {
            let r = try planOBrahma(args, home: h.owner.url)
            #expect(r.status == 0 && !r.stdout.contains(Self.stored), "\(r.stdout)\(r.stderr)")
            #expect(r.stdout.contains("laptop  active  ") && r.stdout.contains("(withheld)  active  "), "\(r.stdout)")
        }
        let calls = try h.run("owner-mcp", "list", "--calls").stdout
        #expect(calls.contains("  file_item  ok  ACME-1\n") && calls.contains("  open  ok  (withheld)\n"), "\(calls)")
    }

    /// A client serves every company: a secret of any of them that can't be read holds its names and refs.
    @Test func ownerClientListHoldsWhenAnyCompanysSecretCantBeRead() throws {
        let h = try Home()
        try h.client("laptop", calls: [("file_item", "ACME-1")])
        let made = try h.run("company", "create", "Other", "--goal", "g", "--agents", "0")
        try #require(made.status == 0, "\(made.stderr)")
        let other = try #require(try h.store.companies().first { $0.name == "Other" })
        try h.addUnreadable(companyId: other.id)
        let r = try h.run("owner-mcp", "list", "--calls")
        #expect(r.status == 0 && r.stdout.contains("(held)  active  "), "\(r.stdout)")
        #expect(!r.stdout.contains("laptop") && !r.stdout.contains("ACME-1"), "\(r.stdout)")
        #expect(r.stderr.contains("a stored secret can't be read"), "\(r.stderr)")
    }
}
