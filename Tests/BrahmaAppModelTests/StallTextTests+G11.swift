import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension StallTextTests {
    /// Plan G11 (D1): the stall line (top bar, WHY popover, menu bar) is drawn through the company's gate: a reason quoting
    /// a value stored later is withheld.
    @Test func stallLineIsGated() async throws {
        let w = try await WorkWorld.make()
        let line = try #require(w.model.stallLine)
        await w.model.refreshDisplayGates(force: true)
        #expect(w.model.shownStallLine?.text == line)
        #expect(w.model.shownStallReasons.first?.text == line)
        // Store the reason's own words as a value: the line is withheld everywhere it is drawn.
        try w.store.setSecret(companyId: w.company.id, name: "STALL_KEY", value: line, isTest: true, vault: w.model.secretVault)
        await w.model.refreshDisplayGates(force: true)
        #expect(w.model.shownStallLine == .withheldLine)
        #expect(w.model.shownStallReasons.allSatisfy { $0.isWithheld })
        #expect(w.model.menuBar.shownStall == .withheldLine)
        #expect(w.model.menuBar.rows.first?.shownStall == .withheldLine)
    }
}
