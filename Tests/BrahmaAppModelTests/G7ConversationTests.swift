import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G7 (D1): chat, activity, the sidebar, people, replay, the map and the turn stream draw only gated `Shown` text; a
/// value stored after the text was written is withheld at the next poll. The message search is gated on both ends (no
/// match inside a value, no hit text drawn raw), and chat cards built through an older gate are rebuilt.
@MainActor @Suite(.scratch) struct G7ConversationTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])
    static let plain = DisplayGate(knownValues: [("K", "zzzz" + "999999")])

    static func general(_ w: WorkWorld) throws -> Channel {
        try #require(try w.store.channel(companyId: w.company.id, name: "general"))
    }

    /// A chat over `target`, drawn through the app's observed gate of the company (read first).
    static func chat(_ w: WorkWorld, _ target: ChatTarget) async -> ChatModel {
        await w.model.refreshDisplayGates(force: true)
        let chat = ChatModel(store: w.store, companyId: w.company.id, target: target)
        let (model, id) = (w.model, w.company.id)
        chat.displayGate = { model.displayGate(for: id) }
        chat.cardMaker = { _ in [] }
        await chat.refresh()
        return chat
    }

    /// ChatModelTests.messageTextIsGatedBeforeStyling: the whole text is gated first; mention styling never splits a value
    /// out of the gate (a mention right before the value is withheld with it).
    @Test func messageTextIsGatedBeforeStyling() async throws {
        let w = try await WorkWorld.make()
        let general = try Self.general(w)
        _ = try MessageRouter(store: w.store).post(companyId: w.company.id, channel: "general", from: .agent(w.eng.id),
                                                   text: "ask @cto\(Self.value) about it")
        let chat = await Self.chat(w, .channel(id: general.id))
        let item = try #require(chat.messages.last)
        #expect(String(chat.shown(item, timeZone: .current).attributed.characters).contains(Self.value), "not a value yet")

        try w.store.setSecret(companyId: w.company.id, name: "CTO_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        let shown = chat.shown(item, timeZone: .current)
        #expect(shown.text.isWithheld)
        #expect(!String(shown.attributed.characters).contains(Self.value))
        #expect(!String(shown.attributed.characters).contains("abcdef"))
        #expect(shown.sender.text == "@eng-1" && shown.role?.text == "engineer")
        #expect(MessageText.attributed(Self.gate.show("hi @cto"), handles: ["cto"]).runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    /// Carry (G fix round 1, re-review minor 4): a chat's cards are built through the gate of their load; once the gate
    /// changes none of them is drawn, and the next load rebuilds every card through the new gate.
    @Test func chatCardsRebuildWhenTheGateChanges() async throws {
        let w = try await WorkWorld.make()
        let general = try Self.general(w)
        let chat = await Self.chat(w, .channel(id: general.id))
        let before = w.model.displayGate(for: w.company.id).fingerprint
        #expect(chat.attachmentsGateToken == before)

        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        let after = w.model.displayGate(for: w.company.id).fingerprint
        #expect(after != before)
        #expect(chat.cards(for: "any") == [], "built through the older gate: not drawn")
        await chat.refresh()
        #expect(chat.attachmentsGateToken == after, "rebuilt through the new gate")
    }

    /// The title, placeholder and read-only reason of a conversation are gated.
    @Test func chatTitleAndPlaceholderAreGated() async throws {
        let w = try await WorkWorld.make()
        let ch = try w.store.createChannel(companyId: w.company.id, name: "deploy-\(Self.value)", members: ["ceo"])
        let chat = await Self.chat(w, .channel(id: ch.id))
        #expect(chat.shownTitle.text.contains(Self.value))
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        #expect(chat.shownTitle.isWithheld && chat.shownPlaceholder.isWithheld)
    }

    /// G6–G9 fix round 1: a value split by hidden characters is no character oracle: a query for its first characters finds
    /// nothing and counts nothing, exactly as a query for characters it doesn't have.
    @Test func messageSearchHiddenSplitValueIsNoOracle() async throws {
        let w = try await WorkWorld.make()
        let r = MessageRouter(store: w.store)
        let value = Self.value
        let mid = value.index(value.startIndex, offsetBy: value.count / 2)
        let split = String(value[..<mid]) + "\u{200B}" + String(value[mid...])
        _ = try r.post(companyId: w.company.id, channel: "general", from: .agent(w.eng.id), text: "deploy \(split) now")
        let vault = MemoryVault()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: value, isTest: false, vault: vault)
        let search = SearchModel(store: w.store, secretVault: vault)
        var counts: [Int] = []
        for q in [String(value.prefix(4)), String(value[..<mid]), "zzzq", "deploy"] {
            search.query = q
            try await search.run(companyId: w.company.id)
            #expect(search.hits.isEmpty, "\(q)")
            counts.append(search.withheldMessages)
        }
        #expect(counts == [0, 0, 0, 0], "uncounted, whatever the query")
    }

    /// The message search: a query for a value's characters finds nothing (the match fell inside the value); a hit that
    /// matches outside a value but holds one is a withheld row, never drawn; a clean hit is drawn through the gate.
    @Test func messageSearchIsGatedOnBothEnds() async throws {
        let w = try await WorkWorld.make()
        let r = MessageRouter(store: w.store)
        _ = try r.post(companyId: w.company.id, channel: "general", from: .agent(w.eng.id), text: "rotate token \(Self.value) now")
        _ = try r.post(companyId: w.company.id, channel: "general", from: .agent(w.eng.id), text: "rotate nothing else")
        let vault = MemoryVault()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: vault)
        let search = SearchModel(store: w.store, secretVault: vault)

        search.query = Self.value
        try await search.run(companyId: w.company.id)
        #expect(search.hits.isEmpty && search.withheldMessages == 0, "no query finds a value")

        search.query = "token"
        try await search.run(companyId: w.company.id)
        #expect(search.hits.isEmpty && search.withheldMessages == 1, "found, not drawn, and said so")

        search.query = "rotate"
        try await search.run(companyId: w.company.id)
        #expect(search.hits.count == 1 && search.withheldMessages == 1)
        let hit = try #require(search.hits.first)
        let shown = SearchModel.shown(hit, gate: Self.gate, timeZone: .current)
        #expect(shown.text.text == "rotate nothing else" && shown.header.text.hasPrefix("#general · @eng-1 · "))
        #expect(SearchModel.shown(hit, gate: .unread, timeZone: .current).text.isWithheld)

        let locked = SearchModel(store: w.store, secretVault: nil)
        locked.query = "rotate"
        try await locked.run(companyId: w.company.id)
        #expect(locked.hits.isEmpty, "values not read: no message hits")
    }

    /// ActivityTextTests.lineIsGated.
    @Test func activityLineIsGated() {
        let e = ActivityEvent(companyId: "c", agentId: "a1", turnId: nil, kind: .message, text: "#general @ceo: use \(Self.value)", createdAt: .now)
        #expect(ActivityText.shown(e, handles: ["a1": "ceo"], gate: Self.plain).text == "#general @ceo: use \(Self.value)")
        #expect(ActivityText.shown(e, handles: ["a1": "ceo"], gate: Self.gate) == .withheldLine)
        let s = ActivityEvent(companyId: "c", agentId: "a1", turnId: nil, kind: .stateChanged, text: "ready -> running", createdAt: .now)
        #expect(ActivityText.shown(s, handles: ["a1": "ceo-\(Self.value)"], gate: Self.gate).isWithheld, "the handle too")
        #expect(ActivityText.shown(e, handles: [:], gate: .unread).isWithheld)
    }

    /// ShownRowsTests.sidebarChannelSlugsAndDMNamesAreGated.
    @Test func sidebarChannelSlugsAndDMNamesAreGated() {
        let held = SidebarRow(item: .channel(id: "c1"), title: "#deploy-\(Self.value)", unread: 2).shown(gate: Self.gate)
        #expect(held.name.isWithheld && held.label.isWithheld && held.glyph.text == "#" && held.unread == 2)
        let dm = SidebarRow(item: .dm(handle: "x"), title: "@\(Self.value)", unread: 0).shown(gate: Self.gate)
        #expect(dm.name.isWithheld && dm.label.isWithheld)
        let clean = SidebarRow(item: .channel(id: "c2"), title: "#general", unread: 0).shown(gate: Self.gate)
        #expect(clean.glyph.text == "#" && clean.name.text == "general" && clean.label.text == "#general")
    }

    /// ShownRowsTests.blockerAndSummaryAreGated: the people screens' blocker, role and last-turn summary.
    @Test func blockerAndSummaryAreGated() async throws {
        let w = try await WorkWorld.make()
        var a = w.eng
        a.blocker = .owner(reason: "needs \(Self.value)")
        let row = ShownAgentRow.make(a, turn: nil, handles: [:], gate: Self.gate, timeZone: .current)
        #expect(row.blocker?.isWithheld == true && row.handle.text == "@eng-1" && row.state.text == a.state.rawValue)
        let detail = AgentDetail(agent: a, stateLabel: "ready", blockerText: "Waiting on you: needs \(Self.value)",
                                 lastTurnLine: "No turns yet", lastTurnSummary: "pushed \(Self.value) to prod",
                                 canPause: true, canWake: false, canKill: true, team: "core")
        let shown = detail.shown(gate: Self.gate)
        #expect(shown.blocker?.isWithheld == true && shown.lastTurnSummary?.isWithheld == true)
        #expect(shown.team.text == "core" && shown.killTitle.text == "Kill @eng-1?")
        var held = a
        held.name = "eng-\(Self.value)"
        let killed = AgentDetail(agent: held, stateLabel: "ready", blockerText: "", lastTurnLine: "", lastTurnSummary: nil,
                                 canPause: true, canWake: false, canKill: true).shown(gate: Self.gate)
        #expect(killed.handle.isWithheld && !killed.killTitle.text.contains(Self.value) && !killed.killMessage.text.contains(Self.value))
    }

    /// ReplayModelTests.entriesAndConversationAreGated: a value stored after the line was written is withheld at the next
    /// render, through the app's observed gate.
    @Test func replayEntriesAreGated() async throws {
        let w = try await WorkWorld.make()
        _ = try MessageRouter(store: w.store).post(companyId: w.company.id, channel: "general", from: .agent(w.eng.id),
                                                   text: "deploying with \(Self.value)")
        await w.model.selectCompany(w.company.id)
        let replay = try #require(w.model.openReplay(agentId: w.eng.id))
        await replay.load()
        #expect(replay.shownEntries.contains { $0.text.text.contains(Self.value) }, "not a value yet")
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        #expect(!replay.shownEntries.isEmpty)
        #expect(!replay.shownEntries.contains { $0.text.text.contains(Self.value) || $0.actor.text.contains(Self.value) })
        #expect(replay.shownEntries.contains { $0.text.isWithheld })
        #expect(ReplayKind.allCases.allSatisfy { $0.shownLabel.text == $0.label })
    }

    /// MapTextTests.cardAndHoverTextAreGated.
    @Test func mapCardAndHoverTextAreGated() {
        let hover = MapHoverCard(handle: "@eng-1", role: "deploys \(Self.value)", stateLabel: "ready", blocker: "on \(Self.value)",
                                 department: "eng", state: .ready, team: "core", item: nil, manager: "@cto", reports: 2,
                                 trust: MapTrust(label: "T1", title: "trusted", tier: 1), perks: ["\(Self.value)"], meter: nil)
        let h = hover.shown(gate: Self.gate)
        #expect(h.handle.text == "@eng-1" && h.role.isWithheld && h.blocker.isWithheld && h.perks?.isWithheld == true)
        #expect(h.item.text == "—" && h.reports.text == "2" && h.hasBlocker)
        let team = MapTeamCard(title: "CORE", lead: "@\(Self.value)", counts: StateCounts([]),
                               members: [MapTeamMember(id: "a", handle: "@eng-1", label: "x \(Self.value)", state: .ready)], vacancies: 1)
        let t = team.shown(gate: Self.gate)
        #expect(t.lead.isWithheld && t.members[0].label.isWithheld && t.members[0].accessibility.isWithheld && t.title.text == "CORE")
        #expect(MapChip(text: "following \(Self.value)", isWarning: false, dismissible: true).shown(gate: Self.gate).text.isWithheld)
    }

    /// The turn stream: every line gated as one stream (a value split across two lines is withheld on both).
    @Test func turnStreamLinesAreGated() {
        let lines = [TurnStreamLine(id: 1, time: "10:00:00", kind: .toolUse, text: "export K=\(Self.value)"),
                     TurnStreamLine(id: 2, time: "10:00:01", kind: .toolUse, text: "ls -la")]
        let shown = TurnStream.shown(lines, gate: Self.gate)
        #expect(shown[0].text.isWithheld && shown[1].text.text == "ls -la" && shown[1].time.text == "10:00:01")
        #expect(TurnStream.shown(lines, gate: .unread).allSatisfy { $0.text.isWithheld })
    }
}
