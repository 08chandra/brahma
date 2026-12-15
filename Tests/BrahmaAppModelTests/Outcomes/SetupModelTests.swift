import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O16 (spec §6.7, E2): the setup card as drawn. Stage titles, actor tags and state tags are engine text; a
/// detail (which may name an ask, a key or the company) is a gated line; each action maps to an app target.
@MainActor @Suite(.scratch) struct SetupModelTests {
    @Test func stagesProjected() async throws {
        let w = try await WorkWorld.make()
        let deploy = try w.ask(.deploy, title: "Ship 1.0", by: w.cto)
        await w.refresh()
        let model = SetupModel(app: w.model)
        await model.refresh()
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [])))
        #expect(rows.visibility == .full)
        #expect(rows.stages.map(\.title.text) == ["Goal", "Repo", "Team", "First check", "First preview", "First deploy"])
        #expect(rows.stages.map(\.tag.text) == ["DONE", "DONE", "DONE", "NEXT", "LATER", "WAIT"])
        let last = try #require(rows.stages.last)
        #expect(last.actor.text == "Needs your approval")
        #expect(last.detail.text == "Approve \(deploy.ref) (Deploy)")
        #expect(last.note?.text == "\(deploy.ref) needs your approval")
        // A stored value in a detail withholds that detail only; titles and tags are engine text.
        let gated = try #require(model.rows(gate: DisplayGate(knownValues: [("X", "Approve \(deploy.ref) (Deploy)")])))
        #expect(gated.stages.last?.detail.isWithheld == true)
        #expect(gated.stages.last?.title.isWithheld == false && gated.stages.last?.actor.isWithheld == false)
        let unread = try #require(model.rows(gate: .unread))
        #expect(unread.stages.allSatisfy { $0.detail.isWithheld && !$0.title.isWithheld && !$0.tag.isWithheld })
    }

    @Test func actionTargets() async throws {
        let w = try await WorkWorld.make()
        let deploy = try w.ask(.deploy, title: "Ship 1.0", by: w.cto)
        await w.refresh()
        let app = w.model
        #expect(SetupModel.target(.settings, app: app) == .companySettings)
        #expect(SetupModel.target(.releases, app: app) == .releases)
        #expect(SetupModel.target(.agents, app: app) == .agents)
        #expect(SetupModel.target(.backlog, app: app) == .backlog)
        #expect(SetupModel.target(.preview, app: app) == .missionControl)
        #expect(SetupModel.target(.ask(deploy.ref), app: app) == .ask(id: deploy.id))
        #expect(SetupModel.target(.ask("A-999"), app: app) == .inbox, "an ask not in the Inbox opens the Inbox")
        let model = SetupModel(app: app)
        await model.refresh()
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.stages.last?.target == .ask(id: deploy.id))
        #expect(SelectTarget("setup") == .setup)
        app.apply(.inbox)
        app.apply(.setup)
        #expect(app.sidebarSelection == .missionControl)
    }

    @Test func dismissHides() async throws {
        let w = try await WorkWorld.make()
        let model = SetupModel(app: w.model)
        await model.refresh()
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.visibility == .full)
        await model.dismiss()
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.visibility == .hidden)
        #expect(try w.store.setupCard(companyId: w.company.id).dismissed)
        await model.restore()
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.visibility == .full)
    }

    /// Round 2: Settings' "Show setup checklist" is a toggle on whether the card shows; on after hiding brings it back.
    @Test func showToggle() async throws {
        let w = try await WorkWorld.make()
        let model = SetupModel(app: w.model)
        await model.refresh()
        #expect(model.isShown == true)
        await model.setShown(false)
        #expect(model.isShown == false)
        await model.setShown(true)
        #expect(model.isShown == true)
    }

    /// The app's engine words are the core's, letter for letter.
    @Test func engineWordsMatchCore() {
        for id in SetupStageID.allCases { #expect(SetupModel.title(id).text == id.title) }
        for a in [SetupActor.you, .agents, .yourApproval] { #expect(SetupModel.actor(a).text == a.label) }
        for st in [SetupState.done, .next, .later, .waiting("x")] { #expect(SetupModel.tag(st).text == st.tag.uppercased()) }
    }
}
