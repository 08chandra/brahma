import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension MenuBarSummaryTests {
    /// Plan G11 (D1): each menu row is gated with its own company's values; the totals and the engine line are engine text.
    @Test func rowsAreGatedPerCompany() async throws {
        let (store, paths) = try makeHome()
        let acmeValue = "Qz" + "K7p2Lm9Xw4", globexValue = "Zr" + "8Tq2Wm5Pk3"
        let acme = try store.createCompany(name: "Acme \(acmeValue)", goal: "g", workspacesRoot: paths.workspaces)
        let globex = try store.createCompany(name: "Globex \(globexValue)", goal: "g", workspacesRoot: paths.workspaces)
        let model = AppModel(store: store, paths: paths)
        await model.load()
        try store.setSecret(companyId: acme.id, name: "ACME_KEY", value: acmeValue, isTest: true, vault: model.secretVault)
        await model.refreshDisplayGates(force: true)
        var menu = model.menuBar
        var a = try #require(menu.rows.first { $0.id.raw == acme.id })
        var g = try #require(menu.rows.first { $0.id.raw == globex.id })
        #expect(a.shownName == .withheldLine && a.shownToggleTitle == .withheldLine)
        #expect(g.shownName.text == "Globex \(globexValue)", "Acme's value is not Globex's")
        #expect(g.shownToggleTitle.text.contains("Globex"))
        #expect(menu.shownTotals.text == menu.totals && menu.shownEngine.text == menu.engine)
        // Globex's own value withholds Globex's row.
        try store.setSecret(companyId: globex.id, name: "GLOBEX_KEY", value: globexValue, isTest: true, vault: model.secretVault)
        await model.refreshDisplayGates(force: true)
        menu = model.menuBar
        a = try #require(menu.rows.first { $0.id.raw == acme.id })
        g = try #require(menu.rows.first { $0.id.raw == globex.id })
        #expect(g.shownName == .withheldLine && g.shownStatus.text.isEmpty == false)
        #expect(MenuBarSummary.make(companies: [], engine: nil).shownTotals.text == "No companies yet")
    }
}
