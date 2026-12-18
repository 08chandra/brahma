import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService


@MainActor @Suite(.scratch) struct WorkModelTests {
    @Test func ownerCreatesAndEditsItem() async throws {
        let w = try await WorkWorld.make()
        let epic = try w.item("Epic", type: .epic)
        var form = ItemForm()
        form.title = "Add login"
        form.type = "story"
        form.description = "Users sign in"
        form.checkCommand = "swift test --filter Login"
        form.priority = 1
        form.tier = .s
        form.assignee = "@eng-1"
        form.reviewer = "eng-2"
        form.parentKey = epic.key.lowercased()
        form.startReady = true
        let created = try #require(await w.model.createItem(form))
        #expect(w.model.errorMessage == nil)
        #expect(created.authorId == "owner" && created.status == .ready && created.priority == 1 && created.tier == .s)
        #expect(created.ownerId == w.eng.id && created.reviewerId == w.eng2.id && created.parentId == epic.id)
        #expect(created.checkSpec?.command == "swift test --filter Login")
        #expect(w.model.selectedItemKey == created.key)
        #expect(w.model.selectedItem?.id == created.id)

        // Editing changes only what changed: the check keeps its revision.
        var edit = ItemForm(item: created, handles: w.model.handles, parentKey: epic.key)
        edit.title = "Add login page"
        edit.priority = 0
        edit.intensity = .thorough
        let updated = try #require(await w.model.updateItem(key: created.key, edit))
        #expect(updated.title == "Add login page" && updated.priority == 0 && updated.intensity == .thorough)
        #expect(updated.checkRevision == created.checkRevision)
        #expect(updated.ownerId == w.eng.id)
        let moved = try #require(await w.model.moveItem(key: created.key, to: .backlog))
        #expect(moved.status == .backlog)
        let prioritized = try #require(await w.model.setPriority(key: created.key, 3))
        #expect(prioritized.priority == 3)
        let intense = try #require(await w.model.setIntensity(key: created.key, .auto))
        #expect(intense.intensity == .auto)
        #expect(w.model.backlogItemRows.contains { $0.key == created.key && $0.depth == 1 })

        // A form that fails validation never reaches the store.
        var bad = ItemForm()
        bad.title = " "
        #expect(await w.model.createItem(bad) == nil)
        #expect(w.model.errorMessage == "Title is required")
    }

    @Test func ownerCannotMoveToDone() async throws {
        let w = try await WorkWorld.make()
        let item = try w.item("Ready one", status: .ready)
        for target in [WorkItemStatus.done, .inReview] {
            w.model.errorMessage = nil
            #expect(await w.model.moveItem(key: item.key, to: target) == nil)
            #expect(w.model.errorMessage != nil)
            #expect(try w.store.workItem(id: item.id)?.status == .ready)
        }
        w.model.errorMessage = nil
        #expect(await w.model.moveItem(key: item.key, to: .blocked)?.status == .blocked)
        #expect(await w.model.moveItem(key: item.key, to: .ready)?.status == .ready)
        #expect(w.model.errorMessage == nil)
    }

    @Test func setManagerSurfacesOrgError() async throws {
        let w = try await WorkWorld.make()
        await w.model.setManager(agentId: w.eng.id, managerId: w.cto.id)
        await w.model.setManager(agentId: w.cto.id, managerId: w.ceo.id)
        #expect(w.model.errorMessage == nil)
        #expect(w.model.detail(agentId: w.eng.id)?.managerHandle == "cto")
        #expect(w.model.detail(agentId: w.cto.id)?.reportCount == 1)
        // A loop is refused with a plain sentence.
        await w.model.setManager(agentId: w.ceo.id, managerId: w.eng.id)
        #expect(w.model.errorMessage == "That would make a reporting loop: a manager cannot report to someone below them.")
        // A killed manager is refused.
        w.model.errorMessage = nil
        await w.model.kill(agentId: w.eng2.id)
        await w.model.setManager(agentId: w.cto.id, managerId: w.eng2.id)
        #expect(w.model.errorMessage == "That manager has left the company.")
        // The span limit names the manager.
        w.model.errorMessage = nil
        for i in 0..<7 { _ = try w.store.hire(companyId: w.company.id, name: "dev-\(i)", role: "engineer", model: "sonnet", managerId: w.ceo.id) }
        await w.model.tick(forceSnapshot: true)
        await w.model.setManager(agentId: w.eng.id, managerId: w.ceo.id)
        #expect(w.model.errorMessage?.hasPrefix("@ceo would have") == true)
        #expect(w.model.errorMessage?.hasSuffix("direct reports; the limit is 7.") == true)
    }

    @Test func selectItemTarget() async throws {
        let w = try await WorkWorld.make()
        let item = try w.item("Find me")
        await w.refresh()
        #expect(SelectTarget("backlog") == .backlog && SelectTarget("board") == .board && SelectTarget("inbox") == .inbox)
        #expect(SelectTarget("item:acme-3") == .item(key: "ACME-3"))
        #expect(SelectTarget("new-item") == .sheet(.newItem))
        #expect(SelectTarget("item:") == nil)
        // Plan G13: the map's vacancy sheets have launch flags; the map is opened under them.
        #expect(SelectTarget("vacancy") == .sheet(.vacancy(managerHandle: nil)))
        #expect(SelectTarget("vacancy:CTO") == .sheet(.vacancy(managerHandle: "cto")))
        #expect(SelectTarget("fill-vacancy:Engineer-3") == .sheet(.fillVacancy(handle: EntityID("engineer-3"))))
        #expect(SelectTarget("fill-vacancy:") == nil)
        w.model.apply(.sheet(.vacancy(managerHandle: nil)))
        #expect(w.model.presentedSheet == .vacancy(managerHandle: nil))
        #expect(w.model.sidebarSelection == .missionControl)
        w.model.presentedSheet = nil
        w.model.apply(.item(key: item.key))
        #expect(w.model.sidebarSelection == .backlog)
        #expect(w.model.selectedItemKey == item.key)
        #expect(w.model.selectedItem?.title == "Find me")
        // `release:<ref>` (Task 12 snapshots): Work › Releases with that release's inspector open.
        #expect(SelectTarget("release:r-1") == .release(ref: "R-1"))
        w.model.apply(.release(ref: "R-1"))
        #expect(w.model.sidebarSelection == .releases)
        #expect(w.model.selectedReleaseRef == "R-1")
        w.model.apply(.board); #expect(w.model.sidebarSelection == .board)
        w.model.apply(.inbox); #expect(w.model.sidebarSelection == .inbox)
        #expect(w.model.chat == nil)
        // Switching company forgets the open item.
        let other = try w.store.createCompany(name: "Other", goal: "g", workspacesRoot: w.paths.workspaces)
        await w.model.selectCompany(other.id)
        #expect(w.model.selectedItemKey == nil)
        let parsed = LaunchOptions.parse(["brahma", "--select", "item:acme-9"])
        #expect(parsed.select == .item(key: "ACME-9"))
    }

    @Test func snapshotTruncationIsVisible() async throws {
        let w = try await WorkWorld.make()
        for i in 1...3 { try w.item("Item \(i)") }
        let limited = try WorkSnapshot.load(store: w.store, companyId: w.company.id, limit: 2)
        #expect(limited.items.count == 2 && limited.totalItems == 3 && limited.truncated)
        let full = try WorkSnapshot.load(store: w.store, companyId: w.company.id)
        #expect(full.items.count == 3 && full.totalItems == 3 && !full.truncated)
        #expect(full.timeZone == w.store.ownerTimeZone())
        #expect(w.model.ownerTimeZone == w.store.ownerTimeZone())
    }

    /// Plan R Task 19: Retry is the service's `Recheck`; a fresh passing report clears the account hold (the app's owner write).
    @Test func retryEngineClearsAccountHold() async throws {
        let w = try await WorkWorld.make()
        let client = FakeEngineClient()
        client.doctor = DoctorLine(passed: 3, warned: 0, failed: 1, at: Date(timeIntervalSince1970: 1))
        client.recheckGives = DoctorLine(passed: 4, warned: 0, failed: 0, at: Date(timeIntervalSince1970: 2))
        let engine = try await Self.connected(w, client)
        try w.store.setHold(reason: .account, detail: "logged out", now: Date())
        await w.refresh()
        #expect(w.model.work.hold?.reason == .account)
        await w.model.retryEngine()
        #expect(w.model.errorMessage == nil)
        #expect(client.requests.contains("Recheck"))
        #expect(try w.store.engineHold() == nil)
        #expect(w.model.work.hold == nil && w.model.holdBanner == nil)
        #expect(try w.store.events(afterId: 0).contains { $0.kind == .usage && $0.text == "engine resumed" })
        await engine.close()
    }

    @Test func retryEngineKeepsHoldWhenDoctorFails() async throws {
        let w = try await WorkWorld.make()
        let client = FakeEngineClient()
        client.doctor = DoctorLine(passed: 3, warned: 0, failed: 1, at: Date(timeIntervalSince1970: 1))
        client.recheckGives = DoctorLine(passed: 3, warned: 0, failed: 1, at: Date(timeIntervalSince1970: 2))
        let engine = try await Self.connected(w, client)
        try w.store.setHold(reason: .cli, detail: "2.1.306 → 2.1.307", now: Date())
        await w.model.retryEngine()
        #expect(w.model.errorMessage?.hasPrefix("Claude Code check failed (1 failed)") == true)
        #expect(try w.store.engineHold()?.reason == .cli)
        await engine.close()
    }

    /// STOP EVERYTHING with a wedged service: the row is written and the groups signalled from the app's own Store; the
    /// service gets only the send-only nudge, so nothing waits on it.
    @Test func stopEverythingWorksWithWedgedService() async throws {
        let w = try await WorkWorld.make()
        let client = FakeEngineClient()
        let engine = try await Self.connected(w, client)
        client.wedged = true
        await w.model.stopEverything()
        #expect(try w.store.engineStopped() != nil)
        #expect(client.requests.contains("Nudge"))
        client.wedged = false
        await engine.close()
    }

    /// A connection to `client` that answered once.
    static func connected(_ w: WorkWorld, _ client: FakeEngineClient) async throws -> EngineConnection {
        let time = FakeTime()
        let engine = EngineConnection(paths: w.paths, client: client, installer: nil, program: nil, build: BuildStamp(version: "1", build: "dev"),
                                      ownerKeyStore: nil, ownerKey: { Data("k".utf8) }, sleep: { try await time.sleep($0) }, now: { time.now })
        w.model.engine = engine
        engine.start()
        await time.parked()   // the first poll answered; the monitor waits on the manual clock from here
        try #require(engine.status == .service)
        return engine
    }
}
