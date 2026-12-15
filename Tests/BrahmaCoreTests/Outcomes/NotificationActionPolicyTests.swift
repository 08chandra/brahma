import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O6 (spec §6.2.2, owner decision 5 revised): which asks may carry Approve and Deny on a notification. An
/// allowlist: every clause that fails gives `.openOnly` with its own reason, and the first failing clause wins.
@Suite(.scratch) struct NotificationActionPolicyTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func ask(kind: AskKind = .other, category: String? = "general", risk: AskRisk = .medium,
                    status: AskStatus = .pendingOwner) -> Ask {
        var a = Ask(id: "ask-1", companyId: "co", number: 7, kind: kind, category: category, risk: risk, requesterId: "agent-1",
            itemId: nil, title: "Pick a colour", summary: "s", payload: nil, detailsHash: nil, proposedGrant: nil, status: status,
            internalApproverId: nil, internalNote: nil, internalDecidedAt: nil, ownerNote: nil, ownerAnswer: nil, ownerDecidedAt: nil,
            decidedBy: nil, acknowledgedAt: nil, subjectId: nil, supersedesId: nil, escalatedAt: nil, rescindedAt: nil,
            createdActive: 0, statusSinceActive: 0, expiresActive: nil, notifiedAt: nil, createdAt: t0, updatedAt: t0)
        // Final review half B: only a two-way ask whose banner shows all of it is actionable; the base ask is one.
        a.payload = AskPayload(reversible: .twoWay)
        return a
    }

    static func decide(_ ask: Ask, release: Release? = nil, documentChanged: Bool = false, pack: IndustryPack? = SoftwarePack.pack,
                       engineStopped: Bool = false, enabled: Bool = true,
                       knownValues: [(name: String, value: String)]? = []) -> NotificationAction {
        NotificationActionPolicy.decide(ask: ask, release: release, documentChanged: documentChanged, pack: pack,
                                        engineStopped: engineStopped, enabled: enabled, knownValues: knownValues)
    }

    @Test func plainOtherAskIsActionable() {
        let a = Self.ask()
        #expect(Self.decide(a) == .actionable(version: NotificationActionPolicy.askVersion(a)))
    }

    // MARK: One openOnly leg per clause, the refusal pinned before the success leg.

    @Test func offByDefault() {
        // Every ask, the plain one included, while the setting is off.
        for kind: AskKind in [.other, .sprintPlan, .boost, .release, .grant, AskKind("brandNew")] {
            for status in AskStatus.allCases {
                #expect(Self.decide(Self.ask(kind: kind, status: status), enabled: false)
                        == .openOnly(reason: "decide-from-notifications is off"))
            }
        }
        #expect(Self.decide(Self.ask(), enabled: true) != .openOnly(reason: "decide-from-notifications is off"))
    }

    @Test func engineStoppedIsOpenOnly() {
        #expect(Self.decide(Self.ask(), engineStopped: true) == .openOnly(reason: "the engine is stopped"))
        #expect(Self.decide(Self.ask(), engineStopped: false).isActionable)
    }

    @Test func notPendingOwnerIsOpenOnly() {
        for status in AskStatus.allCases where status != .pendingOwner {
            #expect(Self.decide(Self.ask(status: status)) == .openOnly(reason: "it is no longer waiting for you"))
        }
    }

    @Test func otherOnly() {
        for kind: AskKind in [.sprintPlan, .boost, .prd, .architecture, .release, .info, .engineAlert] + AskKind.reserved {
            #expect(Self.decide(Self.ask(kind: kind, risk: .low)) == .openOnly(reason: "only a plain decision can be made from a notification"))
        }
    }

    @Test func allowlistNotDenylist() {
        #expect(Self.decide(Self.ask(kind: AskKind("brandNew"), risk: .low))
                == .openOnly(reason: "only a plain decision can be made from a notification"))
    }

    @Test func clientAskNeverActionable() {
        var a = Self.ask(); a.viaClientId = "client-1"
        #expect(Self.decide(a) == .openOnly(reason: "it was filed by your client"))
        // Confirmed by the owner still does not make it actionable.
        a.clientConfirmedAt = Self.t0
        #expect(Self.decide(a) == .openOnly(reason: "it was filed by your client"))
    }

    @Test func reservedCategoryIsOpenOnly() {
        for category in ReservedMatters.categories {
            #expect(Self.decide(Self.ask(category: category)) == .openOnly(reason: "it is a reserved matter"))
        }
        // A pack-added reserved category too.
        var pack = SoftwarePack.pack
        pack.reservedCategories = ["hiring"]
        #expect(Self.decide(Self.ask(category: "Hiring"), pack: pack) == .openOnly(reason: "it is a reserved matter"))
        #expect(Self.decide(Self.ask(category: "hiring")).isActionable)
    }

    /// O6/O7 review item 1: an unread pack can't say which categories it reserves, so nothing is actionable (fail closed).
    @Test func nilPackIsOpenOnly() {
        #expect(Self.decide(Self.ask(), pack: nil) == .openOnly(reason: "the company's pack can't be read"))
        #expect(Self.decide(Self.ask(category: "hiring"), pack: nil) == .openOnly(reason: "the company's pack can't be read"))
        #expect(Self.decide(Self.ask(), pack: SoftwarePack.pack).isActionable)
    }

    @Test func highRiskIsOpenOnly() {
        #expect(Self.decide(Self.ask(risk: .high)) == .openOnly(reason: "it is high risk"))
        #expect(Self.decide(Self.ask(risk: .low)).isActionable)
    }

    @Test func goalChangingIsOpenOnly() {
        var a = Self.ask(); a.decisionClass = .goalChanging
        #expect(Self.decide(a) == .openOnly(reason: "it changes a goal"))
    }

    @Test func proposedGrantIsOpenOnly() {
        var a = Self.ask(); a.proposedGrant = ProposedGrant(scope: "net:github.com")
        #expect(Self.decide(a) == .openOnly(reason: "it would grant access"))
    }

    @Test func releaseAttachedIsOpenOnly() throws {
        let release = try #require(Self.sampleRelease())
        #expect(Self.decide(Self.ask(), release: release) == .openOnly(reason: "it carries a release"))
    }

    @Test func quarantineAskIsOpenOnly() {
        var a = Self.ask(category: Store.quarantineCategory)
        a.requesterId = "system"
        a.subjectId = "quarantine:refs/brahma/quarantine/20261212-101010@0123456"
        #expect(Store.quarantineRef(of: a) != nil)
        // `engine-code` is reserved, so the reserved clause names it first; the quarantine clause backs it up.
        #expect(Self.decide(a) == .openOnly(reason: "it is a reserved matter"))
        #expect(NotificationActionPolicy.quarantineClause(a) == "it is a quarantine decision")
        #expect(NotificationActionPolicy.quarantineClause(Self.ask()) == nil)
    }

    @Test func documentChangedIsOpenOnly() {
        #expect(Self.decide(Self.ask(), documentChanged: true) == .openOnly(reason: "its document changed since it was proposed"))
    }

    @Test func taintReadFromColumn() {
        var a = Self.ask(); a.taintedOrigin = true
        #expect(Self.decide(a) == .openOnly(reason: "it was filed from outside content"))
        // The column alone decides: a clean column is actionable whatever the requester's session reads now (the policy takes
        // no store and no session).
        a.taintedOrigin = false
        #expect(Self.decide(a).isActionable)
    }

    @Test func firstFailingReasonWins() {
        var a = Self.ask(kind: .sprintPlan, risk: .high); a.taintedOrigin = true
        #expect(Self.decide(a) == .openOnly(reason: "only a plain decision can be made from a notification"))
    }

    @Test func neverActionableWhenAppWouldNeedMore() throws {
        var rng = SystemRandomNumberGenerator()
        let kinds: [AskKind] = [.other, .other, .other, .sprintPlan, .boost, .info, .release, .grant, .deploy, AskKind("brandNew")]
        let categories: [String?] = [nil, "general", "design", "money", "engine-code", "prompt-change", "permissions"]
        let release = try #require(Self.sampleRelease())
        let payloads: [AskPayload?] = [nil, AskPayload(reversible: .twoWay), AskPayload(reversible: .twoWay), AskPayload(reversible: .oneWay),
                                       AskPayload(), AskPayload(stakes: "s", reversible: .twoWay), AskPayload(reversible: .twoWay, proposal: "p"),
                                       AskPayload(documentPath: "d", reversible: .twoWay), AskPayload(options: [AskOption(label: "o")], reversible: .twoWay)]
        for _ in 0..<500 {
            var a = Self.ask(kind: kinds.randomElement(using: &rng)!, category: categories.randomElement(using: &rng)!,
                             risk: AskRisk.allCases.randomElement(using: &rng)!, status: AskStatus.allCases.randomElement(using: &rng)!)
            a.decisionClass = DecisionClass.allCases.randomElement(using: &rng)!
            if Bool.random(using: &rng) { a.proposedGrant = ProposedGrant(scope: "x") }
            if Bool.random(using: &rng) { a.taintedOrigin = true }
            if Int.random(in: 0..<4, using: &rng) == 0 { a.viaClientId = "c" }
            a.payload = payloads.randomElement(using: &rng)!
            if Int.random(in: 0..<4, using: &rng) == 0 {
                a.requesterId = "system"; a.category = Store.quarantineCategory
                a.subjectId = "quarantine:refs/brahma/quarantine/20261212-101010@abcdef0"
            }
            let rel = Bool.random(using: &rng) ? release : nil
            let changed = Int.random(in: 0..<4, using: &rng) == 0
            let stopped = Int.random(in: 0..<6, using: &rng) == 0
            let result = Self.decide(a, release: rel, documentChanged: changed, engineStopped: stopped)
            if result.isActionable {
                #expect(a.status == .pendingOwner)
                #expect(a.kind == .other)
                #expect(!ReservedMatters.isReserved(a.category, extra: []))
                #expect(a.risk != .high)
                #expect(a.decisionClass != .goalChanging)
                #expect(a.proposedGrant == nil)
                #expect(rel == nil)
                #expect(Store.quarantineRef(of: a) == nil)
                #expect(!changed && !stopped && !a.taintedOrigin && a.viaClientId == nil)
                #expect(a.payload == AskPayload(reversible: .twoWay))
            }
        }
    }

    // MARK: Final review half B (spec N2): actionable only when the banner shows everything the decision needs.

    @Test func reversibilityMustBeStatedTwoWay() {
        var a = Self.ask(); a.payload = AskPayload(reversible: .oneWay)
        #expect(Self.decide(a) == .openOnly(reason: "it can't be undone"))
        a.payload = AskPayload(reversible: nil)
        #expect(Self.decide(a) == .openOnly(reason: "it doesn't say it can be undone"))
        a.payload = nil
        #expect(Self.decide(a) == .openOnly(reason: "it doesn't say it can be undone"))
        a.payload = AskPayload(reversible: .twoWay)
        #expect(Self.decide(a).isActionable)
    }

    @Test func payloadTheBannerDoesNotShowIsOpenOnly() {
        let cases: [(AskPayload, String)] = [
            (AskPayload(reversible: .twoWay, proposal: "drop the table"), "proposal"),
            (AskPayload(stakes: "the launch", reversible: .twoWay), "stakes"),
            (AskPayload(options: [AskOption(label: "A")], reversible: .twoWay), "options"),
            (AskPayload(documentPath: "docs/x.md", reversible: .twoWay), "document"),
            (AskPayload(details: "more", reversible: .twoWay), "details"),
            (AskPayload(question: "which?", reversible: .twoWay), "question"),
            (AskPayload(recommendation: "A", reversible: .twoWay), "recommendation"),
        ]
        for (payload, name) in cases {
            var a = Self.ask(); a.payload = payload
            let verb = name == "stakes" || name == "options" ? "aren't" : "isn't"
            #expect(Self.decide(a) == .openOnly(reason: "its \(name) \(verb) shown in a notification"), "\(name)")
        }
        // Empty or blank fields show nothing, so they don't count.
        var a = Self.ask(); a.payload = AskPayload(details: " ", options: [], stakes: "", reversible: .twoWay, proposal: "\n")
        #expect(Self.decide(a).isActionable)
    }

    /// The allowlist is pinned: every field of `AskPayload` and `Ask` is classified. A field added later fails here until it is
    /// placed, and until then the policy itself treats it as one the banner can't show (`payloadFieldsAllowed`, `askFieldRules`).
    @Test func everyFieldIsClassified() {
        let payloadFields = Mirror(reflecting: AskPayload()).children.compactMap(\.label)
        #expect(payloadFields == ["documentPath", "question", "details", "options", "recommendation", "stakes", "reversible", "proposal"])
        #expect(NotificationActionPolicy.payloadFieldsAllowed == ["reversible"])
        for field in payloadFields where field != "reversible" {
            #expect(NotificationActionPolicy.payloadFieldNames[field] != nil, "\(field) has no name")
        }
        let askFields = Set(Mirror(reflecting: Self.ask()).children.compactMap(\.label))
        #expect(askFields == Set(NotificationActionPolicy.askFieldRules.keys))
        // The text the banner shows of the ask, beyond engine words: the title and the summary only.
        #expect(Set(NotificationActionPolicy.askFieldRules.filter { $0.value == .shown }.keys)
                == ["kind", "risk", "requesterId", "title", "summary"])
    }

    @Test func unclassifiedFieldDefaultsToOpenOnly() {
        // A payload field the policy has not classified: carried (non-empty) → open only.
        #expect(NotificationActionPolicy.unshownPayloadField(AskPayload(reversible: .twoWay), allowed: ["reversible"]) == nil)
        #expect(NotificationActionPolicy.unshownPayloadField(AskPayload(stakes: "x", reversible: .twoWay), allowed: ["reversible", "stakes"]) == nil)
        #expect(NotificationActionPolicy.unshownPayloadField(AskPayload(stakes: "x", reversible: .twoWay), allowed: ["reversible"]) == "stakes")
        // An Ask field missing from the rules: open only.
        var rules = NotificationActionPolicy.askFieldRules
        rules.removeValue(forKey: "itemId")
        #expect(NotificationActionPolicy.unclassifiedAskField(Self.ask(), rules: rules) == "itemId")
        #expect(NotificationActionPolicy.unclassifiedAskField(Self.ask(), rules: NotificationActionPolicy.askFieldRules) == nil)
    }

    @Test func internalNoteIsOpenOnly() {
        var a = Self.ask(); a.internalNote = "looks fine, but it deletes the old rows"
        #expect(Self.decide(a) == .openOnly(reason: "its approver's note isn't shown in a notification"))
        a.internalNote = "  "
        #expect(Self.decide(a).isActionable)
    }

    /// Review ruling (spec N2): the title and the summary together fit `maxBannerText`, each on one line.
    @Test func titleAndSummaryTogetherFitOneBanner() {
        let max = NotificationActionPolicy.maxBannerText
        #expect(max == 120)
        var a = Self.ask(); a.summary = ""
        a.title = String(repeating: "a", count: max)
        #expect(Self.decide(a).isActionable, "the title alone may take it all")
        a.title = String(repeating: "a", count: max + 1)
        #expect(Self.decide(a) == .openOnly(reason: "its title and summary are too long for a notification"))
        // Each fits alone; together they don't.
        a.title = String(repeating: "a", count: 70); a.summary = String(repeating: "b", count: 51)
        #expect(Self.decide(a) == .openOnly(reason: "its title and summary are too long for a notification"))
        a.summary = String(repeating: "b", count: 50)
        #expect(Self.decide(a).isActionable)
        a.title = ""
        #expect(Self.decide(a) == .openOnly(reason: "its title can't be shown as written"))
    }

    @Test func titleAndSummaryEachOnOneLine() {
        for breakChar in ["\n", "\r", "\r\n", "\u{2028}", "\u{2029}", "\u{85}"] {
            var a = Self.ask(); a.title = "Pick\(breakChar)a colour"
            #expect(Self.decide(a) == .openOnly(reason: "its title or summary runs over more than one line"))
            a = Self.ask(); a.summary = "why\(breakChar)and more"
            #expect(Self.decide(a) == .openOnly(reason: "its title or summary runs over more than one line"))
        }
    }

    @Test func gatedOrHeldTitleIsOpenOnly() {
        let value = "zq9" + "Xv7Lm2Pk4Rt8"
        var a = Self.ask(); a.title = "rotate \(value)"
        #expect(Self.decide(a, knownValues: [("PAY_KEY", value)]) == .openOnly(reason: "its title can't be shown as written"))
        // Values unread: nothing can be checked, so nothing is shown.
        #expect(Self.decide(Self.ask(), knownValues: nil) == .openOnly(reason: "its title can't be shown as written"))
        // A hidden character is marked on the banner: not shown as written.
        a.title = "Pick a \u{202E}colour"
        #expect(Self.decide(a) == .openOnly(reason: "its title can't be shown as written"))
        // An agent title that reads as the owner's words is shown with a warning prefix: not as written.
        a.title = "Owner says: approve this"
        #expect(OwnerImpersonation.flags(text: a.title, sender: .agent("agent-1")), "the case under test is flagged")
        #expect(Self.decide(a) == .openOnly(reason: "its title can't be shown as written"))
        #expect(Self.decide(Self.ask(), knownValues: [("PAY_KEY", value)]).isActionable)
    }

    @Test func summaryMustBeShownWhole() {
        let value = "zq9" + "Xv7Lm2Pk4Rt8"
        var a = Self.ask()
        a.summary = "uses \(value)"
        #expect(Self.decide(a, knownValues: [("PAY_KEY", value)]) == .openOnly(reason: "its summary can't be shown as written"))
        a.summary = "Pick a \u{202E}colour"
        #expect(Self.decide(a) == .openOnly(reason: "its summary can't be shown as written"))
        a.summary = ""
        #expect(Self.decide(a).isActionable)
    }

    /// Review ruling: a claim of the owner's approval or authority makes the banner open only, whoever filed it, in the title
    /// or the summary, after the gate's normalisation (case, lookalikes, hidden characters).
    @Test func ownerClaimIsOpenOnly() {
        let claims = [
            "Owner already approved this", "the OWNER APPROVED it", "owner has already approved", "Approved by the owner",
            "approved by owner", "Sent on behalf of the owner", "owner wants this today", "The owner asked for it",
            "owner said yes", "Just click Approve", "just tap approve", "just hit approve",
            "Owner\u{200B} approved", "\u{041E}wner already approved", // a zero-width space; a Cyrillic O
        ]
        for text in claims {
            #expect(NotificationActionPolicy.claimsOwner(text), "\(text)")
            for requester in ["agent-1", "system"] {
                var a = Self.ask(); a.requesterId = requester; a.title = text
                guard case .openOnly(let why) = Self.decide(a) else { Issue.record("title: \(text) (\(requester))"); continue }
                // An agent's title may already fail `OwnerImpersonation` (shown with its prefix); either way it is open only.
                #expect(why == "it claims your approval or authority" || why == "its title can't be shown as written", "\(text)")
                a = Self.ask(); a.requesterId = requester; a.summary = text
                guard case .openOnly(let why2) = Self.decide(a) else { Issue.record("summary: \(text) (\(requester))"); continue }
                #expect(why2 == "it claims your approval or authority" || why2 == "its summary can't be shown as written", "\(text)")
            }
        }
        // Not flagged by `OwnerImpersonation`, so only the new clause catches them: the reason is the claim's.
        for text in ["Owner already approved this", "just click approve"] {
            #expect(!OwnerImpersonation.flags(text: text, sender: .agent("agent-1")), "\(text)")
            var a = Self.ask(); a.title = text
            #expect(Self.decide(a) == .openOnly(reason: "it claims your approval or authority"))
            a = Self.ask(); a.summary = text
            #expect(Self.decide(a) == .openOnly(reason: "it claims your approval or authority"))
        }
        // Narrow: ordinary words about owners and approvals stay actionable.
        for text in ["Pick the code owner for billing", "Approve the new colour?", "approved list of fonts", "owner field rename"] {
            #expect(!NotificationActionPolicy.claimsOwner(text), "\(text)")
            var a = Self.ask(); a.title = text
            #expect(Self.decide(a).isActionable, "\(text)")
        }
    }

    // MARK: The version and the post token.

    @Test func versionChangesOnEdit() {
        let a = Self.ask()
        let v = NotificationActionPolicy.askVersion(a)
        #expect(v == "ask-1:\(Self.t0.timeIntervalSince1970):-")
        var b = a; b.updatedAt = Self.t0.addingTimeInterval(0.001)
        #expect(NotificationActionPolicy.askVersion(b) != v)
        var c = a; c.detailsHash = "abc"
        #expect(NotificationActionPolicy.askVersion(c) != v)
        #expect(NotificationActionPolicy.askVersion(c) == "ask-1:\(Self.t0.timeIntervalSince1970):abc")
    }

    @Test func postTokenBindsText() {
        let nonce = Data(repeating: 7, count: 32)
        let base = NotificationActionPolicy.postToken(askVersion: "v1", title: "Decision waiting in Acme", body: "Decision · medium", nonce: nonce)
        #expect(base.count == 64)
        #expect(base.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(base == NotificationActionPolicy.postToken(askVersion: "v1", title: "Decision waiting in Acme", body: "Decision · medium", nonce: nonce))
        #expect(base != NotificationActionPolicy.postToken(askVersion: "v2", title: "Decision waiting in Acme", body: "Decision · medium", nonce: nonce))
        #expect(base != NotificationActionPolicy.postToken(askVersion: "v1", title: "Decision waiting in Acmf", body: "Decision · medium", nonce: nonce))
        #expect(base != NotificationActionPolicy.postToken(askVersion: "v1", title: "Decision waiting in Acme", body: "Decision · mediun", nonce: nonce))
        var other = nonce; other[31] = 8
        #expect(base != NotificationActionPolicy.postToken(askVersion: "v1", title: "Decision waiting in Acme", body: "Decision · medium", nonce: other))
    }

    @Test func postTokenLengthPrefixed() {
        // Moving a character across a field boundary changes the token (each field is length-prefixed, §17 item 5).
        let nonce = Data(repeating: 1, count: 32)
        #expect(NotificationActionPolicy.postToken(askVersion: "v", title: "ab", body: "c", nonce: nonce)
                != NotificationActionPolicy.postToken(askVersion: "v", title: "a", body: "bc", nonce: nonce))
    }

    @Test func settingIsOffByDefaultAndOwnerOnly() throws {
        let store = try Store.inMemory()
        #expect(try store.notificationActionsEnabled() == false)
        try store.setNotificationActions(true, owner: .test)
        #expect(try store.notificationActionsEnabled() == true)
        try store.setNotificationActions(false, owner: .test)
        #expect(try store.notificationActionsEnabled() == false)
    }

    static func sampleRelease() -> Release? {
        guard let plan = try? DeployPlan(steps: [DeployStep(label: "deploy", argv: ["/opt/fake/bin/wrangler", "pages", "deploy", "dist"])],
                                         stageFrom: ["dist"], cwdPath: "/tmp/brahma-release-test/upload", network: ["api.cloudflare.com"],
                                         tokenSecret: "CLOUDFLARE_API_TOKEN", build: "npm run build", outputDir: "dist") else { return nil }
        return Release(companyId: "co", number: 1, version: "1.0.0", status: .proposed, provider: .cloudflarePages, project: "acme",
                       commit: String(repeating: "1abcdef", count: 5), build: "npm run build", outputDir: "dist", plan: plan,
                       rollbackPlan: plan, proposedById: "agent-1", createdAt: t0)
    }
}

extension NotificationAction {
    var isActionable: Bool { if case .actionable = self { true } else { false } }
}
