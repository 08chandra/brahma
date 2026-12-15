import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G12b (ruling G-R11), the map: ids are `EntityID`s, the drawn text is internal and reaches a view only as `Shown`.
@Suite(.scratch) struct MapGatedTextTests {
    static let secret = "Zq81Xv02Lm77PqR4"
    static let gate = DisplayGate(knownValues: [(name: "TOKEN", value: secret)])

    static func model(names: [String]) -> MapModel {
        var agents = Array(agentsFromPlan(plan(5, pack: SoftwarePack.pack)).prefix(names.count))
        for i in agents.indices { agents[i].name = names[i] }
        var m = MapModel()
        m.apply(MapInputs(agents: agents, pack: SoftwarePack.pack), now: 0)
        return m
    }

    @Test func controllerErrorIsNotLocalizedAndDrawsItsMessage() {
        // G12b: no `LocalizedError`, so `localizedDescription` never carries it; `MapText.errorText` reads `message`.
        #expect((MapControllerError.stale as Any) as? LocalizedError == nil)
        #expect(MapText.errorText(MapControllerError.stale) == "This map belongs to another company")
        #expect(MapText.errorText(MapControllerError.replaying) == MapControllerError.replaying.message)
    }

    @Test func idsNeverPrintTheirText() {
        let hit = MapHit.agent(EntityID("a-" + Self.secret))
        #expect(!String(describing: hit).contains(Self.secret))
        #expect(!String(describing: CameraTarget.agent(EntityID(Self.secret))).contains(Self.secret))
        #expect(!String(describing: OrgTree.vacancyNodeId(EntityID(Self.secret))).contains(Self.secret))
        #expect(OrgTree.vacancyId(ofNode: OrgTree.vacancyNodeId("v-1")) == "v-1")
        #expect(OrgTree.vacancyId(ofNode: OrgTree.boardId) == nil)
    }

    @Test func followChoicesAndFindRowsGoThroughTheGate() throws {
        let m = Self.model(names: ["ceo", Self.secret, "eng"])
        let labels = m.livingLabels()
        #expect(labels.count == 3)
        #expect(labels.map { $0.shownHandle(.noStoredValues()).text } == ["@" + Self.secret, "@ceo", "@eng"])
        let held = try #require(labels.first { $0.handle == "@" + Self.secret })
        #expect(held.shownHandle(Self.gate).isWithheld)
        // A find row holding a value is left out; the others are "@handle · role".
        #expect(m.shownSearchRow(held.id, gate: Self.gate) == nil)
        let ceo = try #require(labels.first { $0.handle == "@ceo" })
        #expect(m.shownSearchRow(ceo.id, gate: Self.gate)?.text.hasPrefix("@ceo · ") == true)
        #expect(m.shownSearchRow("nobody", gate: Self.gate) == nil)
    }

    @Test func vacancyFormManagerIsATypedChoice() {
        let agents = agentsFromPlan(plan(5, pack: SoftwarePack.pack))
        var form = VacancyForm(managerHandle: agents[1].name)
        #expect(form.manager == EntityID(agents[1].name))
        #expect(form.managerProblem(agents: agents) == nil)
        form.manager = "gone"
        #expect(form.managerHandle == "gone")
        #expect(form.managerProblem(agents: agents) == "Pick a manager who is with the company")
        form.manager = nil
        #expect(form.managerHandle == nil && form.managerProblem(agents: agents) == nil)
        let choices = VacancyForm.managerChoices(agents: agents, gate: .noStoredValues())
        #expect(choices.map(\.id) == agents.map(\.name).sorted().map { EntityID($0) })
        #expect(choices.allSatisfy { $0.shown.text.hasPrefix("@") })
    }

    @Test func fillPreviewDrawsThroughTheGate() {
        let p = FillPreview(handle: Self.secret, roleTitle: "Engineer", companyName: "Acme", managerHandle: nil, team: nil)
        #expect(p.shownQuestion(Self.gate).isWithheld)
        #expect(p.shownRoleTitle(Self.gate).text == "Engineer")
        #expect(p.shownManager(Self.gate).text == "Board")
        #expect(p.shownTeam(Self.gate).text == "—")
        #expect(p.shownCompanyName(Self.gate).text == "Acme")
    }
}
