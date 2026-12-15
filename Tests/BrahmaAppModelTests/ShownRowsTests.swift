import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G5 (H5, H6): the backlog's review flags and the grant ledger's values are drawn through the company's gate.
@MainActor @Suite(.scratch) struct ShownRowsTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    @Test func reviewFlagsAreGated() async throws {
        let w = try await WorkWorld.make()
        var item = try w.item("Rotate keys")
        item.reviewFlags = ["conflict: secrets/\(Self.value).env", "touches CI config"]
        let row = ItemRows.row(item, handles: [:], run: nil)
        let shown = ShownRows.item(row, gate: Self.gate)
        #expect(shown.reviewFlags == [.withheldLine, Self.gate.line("touches CI config", max: 400)])
        // The hover text is the joined flags through one multi-line `show` (spec §6.2): withheld whole, never a join of parts.
        #expect(shown.reviewFlagsHelp == .withheld)
        let clean = ShownRows.item(ItemRows.row({ var i = item; i.reviewFlags = ["a", "b\u{202E}"]; return i }(), handles: [:], run: nil),
                                   gate: Self.gate)
        #expect(clean.reviewFlagsHelp.text == "a\nb⟦U+202E⟧")
        #expect(ShownRows.item(row, gate: .unread).reviewFlags.allSatisfy { $0.isWithheld })
    }

    @Test func grantValueIsGated() throws {
        let row = GrantRow(id: "g", number: 3, ref: "G-3", kind: "webDomain", value: "\(Self.value).evil.com", scopeText: "@eng-1",
                           expiresText: "never", approvedBy: "owner", uses: "0", lastUsed: "—", isActive: true)
        let shown = ShownRows.grant(row, gate: Self.gate)
        #expect(shown.value == .withheldLine)
        #expect(shown.ref.text == "G-3" && shown.scopeText.text == "@eng-1" && shown.number == 3 && shown.isActive)
        #expect(!"\(shown)".contains(Self.value))
        #expect(ShownRows.grant(row, gate: .unread).value.isWithheld)
        let (store, _) = try makeHome()
        #expect(AccessModel(store: store).revokeConfirmation(number: 3).text
                == "Revoke G-3? It stops at the agent's next turn.")
    }
}
