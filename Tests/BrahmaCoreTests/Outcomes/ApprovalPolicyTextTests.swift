import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O11 (spec §6.5, §11 "Policy parity"): the approvals page is generated from `AutonomyPolicy.ownerRole`, the
/// grant ledger and `TierBudget`, and every cell it shows matches the policy.
@Suite(.scratch) struct ApprovalPolicyTextTests {
    static func company(_ preset: AutonomyPreset = .important) throws -> Company {
        let store = try Store.inMemory()
        var c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        c.autonomy = preset
        return c
    }

    static func grant(_ number: Int, scope: GrantScope, duration: GrantDuration, scopeRef: String? = nil, requester: String? = "a1",
                      sprintId: String? = nil, usesLeft: Int? = nil, expiresActive: Double? = nil, revoked: Bool = false) -> Grant {
        Grant(id: "g\(number)", companyId: "c", number: number, askId: nil, kind: .webDomain, value: "docs.example.com",
              scope: scope, scopeRef: scopeRef, requesterId: requester, duration: duration, sprintId: sprintId,
              expiresActive: expiresActive, usesLeft: usesLeft, approvedBy: "owner", createdAt: Date(timeIntervalSince1970: 0),
              revokedAt: revoked ? Date(timeIntervalSince1970: 1) : nil, revokedBy: revoked ? "owner" : nil, lastUsedAt: nil)
    }

    @Test func everyCellMatchesOwnerRole() throws {
        var pack = try #require(PackCatalog.builtin.pack("software"))
        pack.reservedCategories += ["clinical"]
        for current in AutonomyPreset.allCases {
            var c = try Self.company(current)
            c.autonomy = current
            let page = ApprovalPolicyText.page(company: c, pack: pack, grants: [], presets: [], sprints: [], now: Date())
            let kinds = AskKind.reserved + AskKind.gates + [.other, .boost, .info, .engineAlert] + AskKind.planOKinds
            for preset in AutonomyPreset.allCases {
                for kind in kinds {
                    for risk in AskRisk.allCases {
                        for category in [nil, "general", "money", "clinical"] as [String?] {
                            for dc in DecisionClass.allCases {
                                let policy = AutonomyPolicy.ownerRole(kind: kind, risk: risk, category: category, preset: preset,
                                                                      pack: pack, decisionClass: dc)
                                let shown = page.rendered(kind: kind, risk: risk, category: category, decisionClass: dc, preset: preset)
                                #expect(shown == policy, "\(preset) \(kind) \(risk) \(category ?? "-") \(dc)")
                            }
                        }
                    }
                }
            }
            #expect(page.setting.preset == current)
            #expect(page.setting.title == current.title)
        }
    }

    @Test func matrixOnlyHoldsKindsThatDependOnTheSetting() throws {
        let page = ApprovalPolicyText.page(company: try Self.company(), pack: nil, grants: [], presets: [], sprints: [], now: Date())
        #expect(Set(page.matrix.map(\.kind)) == Set(AskKind.gates + [.other, .boost]))
        for kind in AskKind.reserved + [.info, .engineAlert] { #expect(page.alwaysYours.kinds.contains(kind)) }
        #expect(page.matrix.count == 6 * AskRisk.allCases.count)
    }

    @Test func packExtrasShown() throws {
        var pack = try #require(PackCatalog.builtin.pack("software"))
        pack.reservedCategories += ["Clinical "]
        let page = ApprovalPolicyText.page(company: try Self.company(), pack: pack, grants: [], presets: [], sprints: [], now: Date())
        let cats = page.alwaysYours.categories.map(\.category)
        #expect(cats.prefix(ReservedMatters.categories.count) == ArraySlice(ReservedMatters.categories))
        #expect(cats.contains("clinical"))
        // A missing plain entry falls back to the raw category.
        #expect(page.alwaysYours.categories.first { $0.category == "clinical" }?.plain == "clinical")
        #expect(page.alwaysYours.categories.first { $0.category == "money" }?.plain == "Anything that spends money")
        for c in ReservedMatters.categories { #expect(ReservedMatters.plain[c] != nil, "\(c) has no plain words") }
    }

    @Test func grantPhrases() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let sprint = Sprint(id: "s1", companyId: "c", number: 4, team: nil, goal: "g", cadence: .sprint, status: .active,
                            milestoneItemId: nil, askId: nil, timeboxDays: 5, timeboxTurns: 200, startedActive: 0, lastStandupActive: nil,
                            createdAt: Date(timeIntervalSince1970: 0), startedAt: Date(timeIntervalSince1970: 1_765_000_000),
                            closedAt: nil, summary: nil, leadId: nil)
        func phrase(_ g: Grant, _ s: Sprint? = nil, key: String? = nil, active: Double? = nil) -> String {
            GrantPhrase.text(g, sprint: s, itemKey: key, handle: "ada", activeNow: active, calendar: cal)
        }
        #expect(phrase(Self.grant(1, scope: .once, duration: .turn)) == "Approved once: the next turn of @ada only")
        #expect(phrase(Self.grant(2, scope: .item, duration: .always, scopeRef: "i1"), key: "INITE-3")
                == "For INITE-3 while it's open, until you revoke it")
        #expect(phrase(Self.grant(3, scope: .agent, duration: .sprint, sprintId: "s1"), sprint)
                == "For @ada, until Sprint 4 ends (about Dec 11)")
        #expect(phrase(Self.grant(4, scope: .agent, duration: .always)) == "For @ada, until you revoke it")
        #expect(phrase(Self.grant(5, scope: .role, duration: .always, scopeRef: "engineer")) == "For every engineer agent, until you revoke it")
        #expect(phrase(Self.grant(6, scope: .company, duration: .turn)) == "For every agent, for one turn")
        #expect(phrase(Self.grant(7, scope: .company, duration: .sprint)) == "For every agent, for a while")
        #expect(phrase(Self.grant(8, scope: .agent, duration: .always, usesLeft: 1)) == "For @ada, until you revoke it; 1 use left")
        #expect(phrase(Self.grant(9, scope: .agent, duration: .sprint, usesLeft: 3, expiresActive: 7200 * 3), active: 7200)
                == "For @ada, for a while; 3 uses left; about 4 active hours left")
        // Every scope × duration has a phrase that names how long it lasts (once: one turn by definition).
        for scope in GrantScope.allCases {
            for d in GrantDuration.allCases {
                let p = phrase(Self.grant(10, scope: scope, duration: d, sprintId: "s1"), sprint, key: "K-1")
                #expect(!p.isEmpty)
                if scope != .once {
                    #expect(p.contains("until") || p.contains("one turn") || p.contains("a while"), "\(scope) \(d): \(p)")
                }
            }
        }
    }

    @Test func revokedGrantsHidden() throws {
        let page = ApprovalPolicyText.page(company: try Self.company(), pack: nil,
                                           grants: [Self.grant(1, scope: .agent, duration: .always, revoked: true),
                                                    Self.grant(2, scope: .agent, duration: .always)],
                                           presets: [.autoModeLowRisk], sprints: [], now: Date(), handles: ["a1": "ada"])
        #expect(page.standing.grants.map(\.ref) == ["G-2"])
        #expect(page.standing.presets.first { $0.preset == .autoModeLowRisk }?.on == true)
        #expect(page.standing.presets.first { $0.preset == .readOnlyWebForEngineers }?.on == false)
        // From the store: a revoked grant is gone from the page.
        let store = try Store.inMemory()
        let c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        var live = Self.grant(1, scope: .company, duration: .always); live.companyId = c.id
        var dead = Self.grant(2, scope: .company, duration: .always); dead.companyId = c.id
        try store.writer.write { db in try live.insert(db); try dead.insert(db) }
        _ = try store.revokeGrant(companyId: c.id, number: 2)
        #expect(try ApprovalPolicyText.page(store: store, companyId: c.id).standing.grants.map(\.ref) == ["G-1"])
    }

    @Test func limitsSection() throws {
        var c = try Self.company()
        c.ultraShare = 0.15
        c.ownerReserve = 0.4
        let page = ApprovalPolicyText.page(company: c, pack: nil, grants: [], presets: [], sprints: [], now: Date())
        #expect(page.limits.tiers.map(\.tier) == EffortTier.allCases)
        for line in page.limits.tiers {
            let b = TierBudget.of(line.tier)
            #expect(line.maxTurns == b.maxTurns && line.maxTokens == b.maxTokens && line.maxCostLE == b.maxCostLE)
        }
        #expect(page.limits.ultraShare == 0.15)
        #expect(abs(page.limits.weeklyShare - 0.6) < 1e-9)
        #expect(page.limits.grantsNeverSpend == "Grants open access; they never allow spending.")
        let text = ApprovalPolicyText.lines(page)
        #expect(text.contains("  S items: \(TierBudget.small.maxTurns) turns, \(TierBudget.small.maxTokens / 1000)k tokens, $\(String(format: "%.2f", TierBudget.small.maxCostLE)) LE"))
        #expect(text.contains("  Ultra runs: up to 15% of the company's weekly share"))
        #expect(text.contains("  Grants open access; they never allow spending."))
        // The owner-wide share applies without a company override.
        c.ownerReserve = nil
        #expect(abs(ApprovalPolicyText.page(company: c, pack: nil, grants: [], presets: [], sprints: [], now: Date(), weeklyShare: 0.8)
            .limits.weeklyShare - 0.8) < 1e-9)
    }

    /// O11/O12 review: each preset's one-line meaning agrees with the matrix: it is generated from the same `ownerRole` cells.
    @Test func meaningAgreesWithMatrix() throws {
        for preset in AutonomyPreset.allCases {
            let page = ApprovalPolicyText.page(company: try Self.company(preset), pack: nil, grants: [], presets: [], sprints: [], now: Date())
            let groups = ApprovalPolicyText.meaningGroups(preset, extraReserved: [])
            for row in page.matrix {
                let role = try #require(row.cells.first { $0.preset == preset }).role
                if groups.always.contains(row.kind) { #expect(role == .approve, "\(preset) \(row.kind) \(row.risk)") }
                else if groups.highOnly.contains(row.kind) { #expect(role == (row.risk == .high ? .approve : .fyi), "\(preset) \(row.kind) \(row.risk)") }
                else { #expect(role == .fyi, "\(preset) \(row.kind) \(row.risk)") }
            }
            #expect(page.setting.meaning == ApprovalPolicyText.meaning(preset, extraReserved: []))
        }
        #expect(ApprovalPolicyText.meaning(.important, extraReserved: [])
                == "You decide Idea / PRD, Architecture and Release at any risk, and Decision and Mode boost when high-risk; you're told about the rest.")
        #expect(ApprovalPolicyText.meaning(.everything, extraReserved: []) == "You decide every decision before the work goes ahead.")
        #expect(ApprovalPolicyText.meaning(.auto, extraReserved: [])
                == "Agents go ahead with every decision below and tell you; what is always yours still waits for you.")
    }

    /// O11/O12 review: the supersede rule (`Store.internalDecide`) is on the page, from the constant the store's rule shares.
    @Test func supersedeRuleShown() throws {
        let page = ApprovalPolicyText.page(company: try Self.company(.auto), pack: nil, grants: [], presets: [], sprints: [], now: Date())
        #expect(page.alwaysYours.supersedes == AutonomyPolicy.supersedeRule)
        #expect(ApprovalPolicyText.lines(page).contains("  " + AutonomyPolicy.supersedeRule))
    }

    /// Owner ruling 2026-12-15: the outside-content rule is on the page; a page encoded before it (no `outsideContent`) decodes
    /// with the rule.
    @Test func outsideContentRuleShownAndDefaultedWhenAbsent() throws {
        let page = ApprovalPolicyText.page(company: try Self.company(.auto), pack: nil, grants: [], presets: [], sprints: [], now: Date())
        #expect(page.alwaysYours.outsideContent == AutonomyPolicy.outsideContentRule)
        #expect(ApprovalPolicyText.lines(page).contains("  " + AutonomyPolicy.outsideContentRule))
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as? [String: Any])
        var always = try #require(json["alwaysYours"] as? [String: Any])
        always.removeValue(forKey: "outsideContent")
        json["alwaysYours"] = always
        let old = try JSONDecoder().decode(ApprovalPage.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old == page)
    }

    @Test func presetColumnMarkedInText() throws {
        let page = ApprovalPolicyText.page(company: try Self.company(.auto), pack: nil, grants: [], presets: [], sprints: [], now: Date())
        #expect(ApprovalPolicyText.lines(page).contains("Depends on your setting (Ask me everything | Ask me what matters | [Auto]):"))
    }
}
