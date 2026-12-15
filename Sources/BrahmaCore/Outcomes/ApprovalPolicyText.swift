import Foundation
import GRDB

/// Plan O Task O11 (spec §6.5, owner decision 10): the "What needs your approval" page, generated from the decision functions
/// themselves (`AutonomyPolicy.ownerRole`, the grant ledger, `TierBudget`), so it can't drift from behaviour.
///
/// The page holds engine words and numbers, plus company text in exactly these places: grant values, the handles and item keys
/// in grant phrases (`ApprovalPage.GrantLine.value`/`.phrase`). A view draws those through the display gate.
public struct ApprovalPage: Codable, Equatable, Sendable {
    /// Section 1: the company's autonomy preset.
    public struct Setting: Codable, Equatable, Sendable {
        public var preset: AutonomyPreset
        public var title: String
        public var meaning: String
    }

    /// Section 2: what is the owner's under every preset. Every line is engine words.
    public struct AlwaysYours: Codable, Equatable, Sendable {
        /// Reserved ask kinds, plus questions and engine alerts (`AskKind.isDecision == false`), as `AskKind.title`.
        public var kinds: [AskKind]
        /// Reserved categories, built-in then the pack's extras, each `(category, plain words)`.
        public var categories: [Category]
        /// The goal-changing line.
        public var goalChanging: String
        /// The supersede rule (`AutonomyPolicy.supersedeRule`).
        public var supersedes: String
        /// Owner ruling 2026-12-15: an ask from outside content is always the owner's (`AutonomyPolicy.outsideContentRule`).
        public var outsideContent: String

        public struct Category: Codable, Equatable, Sendable {
            public var category: String
            public var plain: String
        }

        public init(kinds: [AskKind], categories: [Category], goalChanging: String, supersedes: String, outsideContent: String) {
            self.kinds = kinds; self.categories = categories; self.goalChanging = goalChanging; self.supersedes = supersedes
            self.outsideContent = outsideContent
        }

        enum CodingKeys: String, CodingKey { case kinds, categories, goalChanging, supersedes, outsideContent }

        /// A page written before the outside-content rule (owner ruling 2026-12-15) has no `outsideContent`: it reads as the rule.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kinds = try c.decode([AskKind].self, forKey: .kinds)
            categories = try c.decode([Category].self, forKey: .categories)
            goalChanging = try c.decode(String.self, forKey: .goalChanging)
            supersedes = try c.decode(String.self, forKey: .supersedes)
            outsideContent = try c.decodeIfPresent(String.self, forKey: .outsideContent) ?? AutonomyPolicy.outsideContentRule
        }
    }

    /// Section 3: one decision kind at one risk, and what each preset does with it.
    public struct MatrixRow: Codable, Equatable, Sendable {
        public var kind: AskKind
        public var risk: AskRisk
        /// In `AutonomyPreset.allCases` order.
        public var cells: [Cell]

        public struct Cell: Codable, Equatable, Sendable {
            public var preset: AutonomyPreset
            public var role: OwnerRole
            public var text: String { ApprovalPolicyText.cellText(role) }
        }
    }

    /// Section 4.
    public struct Standing: Codable, Equatable, Sendable {
        public var presets: [PresetLine]
        public var grants: [GrantLine]

        public struct PresetLine: Codable, Equatable, Sendable {
            public var preset: AccessPreset
            public var meaning: String
            public var on: Bool
        }
    }

    /// One active grant. `value` and `phrase` are company text (a domain or path; a handle or item key).
    public struct GrantLine: Codable, Equatable, Sendable {
        public var number: Int
        public var ref: String
        public var kind: GrantKind
        public var value: String
        public var phrase: String
    }

    /// Section 5: spending limits the engine enforces.
    public struct Limits: Codable, Equatable, Sendable {
        public var tiers: [TierLine]
        /// 0…1: the share of the company's weekly share Ultra runs may use.
        public var ultraShare: Double
        /// 0…1: the share of the weekly allowance the company may use.
        public var weeklyShare: Double
        public var grantsNeverSpend: String

        public struct TierLine: Codable, Equatable, Sendable {
            public var tier: EffortTier
            public var maxTurns: Int
            public var maxTokens: Int
            public var maxCostLE: Double
        }
    }

    public var setting: Setting
    public var alwaysYours: AlwaysYours
    public var matrix: [MatrixRow]
    public var standing: Standing
    public var limits: Limits

    /// The cell the page shows for one ask, resolved from the page's own sections (never by calling the policy): what
    /// `everyCellMatchesOwnerRole` compares with `AutonomyPolicy.ownerRole`. Nil: the page has no line for it.
    public func rendered(kind: AskKind, risk: AskRisk, category: String?, decisionClass: DecisionClass,
                         preset: AutonomyPreset) -> OwnerRole? {
        if let c = ReservedMatters.normalize(category), alwaysYours.categories.contains(where: { $0.category == c }) { return .approve }
        if alwaysYours.kinds.contains(kind) { return .approve }
        if decisionClass == .goalChanging { return .approve }
        return matrix.first { $0.kind == kind && $0.risk == risk }?.cells.first { $0.preset == preset }?.role
    }
}

public enum ApprovalPolicyText {
    /// Every decision kind the matrix covers: the gates, then `other` and `boost`. Reserved kinds are in "Always yours".
    static func decisionKinds() -> [AskKind] { AskKind.gates + [.other, .boost] }

    /// Every kind the page accounts for.
    public static func everyKind() -> [AskKind] {
        var seen = Set<AskKind>()
        return (AskKind.reserved + AskKind.gates + [.other, .boost, .info, .engineAlert] + AskKind.planOKinds).filter { seen.insert($0).inserted }
    }

    public static func cellText(_ role: OwnerRole) -> String { role == .approve ? "You decide" : "You're told" }

    /// The kinds of the matrix the owner decides under `preset` at every risk, and those decided only at high risk (the
    /// rest the owner is told about): read from `AutonomyPolicy.ownerRole`.
    public static func meaningGroups(_ preset: AutonomyPreset, extraReserved: [String]) -> (always: [AskKind], highOnly: [AskKind]) {
        var always: [AskKind] = [], high: [AskKind] = []
        for kind in decisionKinds() {
            let roles = AskRisk.allCases.map {
                AutonomyPolicy.ownerRole(kind: kind, risk: $0, category: nil, preset: preset, extraReserved: extraReserved)
            }
            if roles.allSatisfy({ $0 == .approve }) { always.append(kind) }
            else if roles == AskRisk.allCases.map({ $0 == .high ? OwnerRole.approve : .fyi }) { high.append(kind) }
        }
        return (always, high)
    }

    /// The preset's one-line meaning, generated from `meaningGroups` so it can't disagree with the matrix.
    public static func meaning(_ preset: AutonomyPreset, extraReserved: [String]) -> String {
        let (always, high) = meaningGroups(preset, extraReserved: extraReserved)
        func list(_ kinds: [AskKind]) -> String {
            let t = kinds.map(\.title)
            return t.count <= 1 ? t.joined() : t.dropLast().joined(separator: ", ") + " and " + t.last!
        }
        if always.count == decisionKinds().count { return "You decide every decision before the work goes ahead." }
        if always.isEmpty && high.isEmpty {
            return "Agents go ahead with every decision below and tell you; what is always yours still waits for you."
        }
        var parts: [String] = []
        if !always.isEmpty { parts.append("\(list(always)) at any risk") }
        if !high.isEmpty { parts.append("\(list(high)) when high-risk") }
        return "You decide " + parts.joined(separator: ", and ") + "; you're told about the rest."
    }

    public static func meaning(_ preset: AccessPreset) -> String {
        switch preset {
        case .readOnlyWebForEngineers: "Engineers may read well-known documentation sites without asking."
        case .autoModeLowRisk: "Under Auto, low-risk web reads are approved for the asking agent until the sprint ends."
        }
    }

    public static let goalChangingLine = "Any decision that changes the company's goal."
    public static let grantsNeverSpend = "Grants open access; they never allow spending."

    /// The page. `handles` maps agent id → handle and `itemKeys` item id → key (for the grant phrases); `activeNow` is the
    /// company's active seconds now (for "about N active hours left"); `weeklyShare` is the owner-wide share.
    public static func page(company: Company, pack: IndustryPack?, grants: [Grant], presets: Set<AccessPreset>, sprints: [Sprint],
                            now: Date, handles: [String: String] = [:], itemKeys: [String: String] = [:], activeNow: Double? = nil,
                            weeklyShare: Double = 0.7, calendar: Calendar = .current) -> ApprovalPage {
        let extra = pack?.reservedCategories ?? []
        // Section 2, generated: a row is "always yours" when it is `.approve` under every preset, `auto` included.
        func always(_ kind: AskKind, category: String?, decisionClass: DecisionClass = .taste) -> Bool {
            AutonomyPreset.allCases.allSatisfy {
                AutonomyPolicy.ownerRole(kind: kind, risk: .low, category: category, preset: $0, extraReserved: extra,
                                         decisionClass: decisionClass) == .approve
            } && AskRisk.allCases.allSatisfy {
                AutonomyPolicy.ownerRole(kind: kind, risk: $0, category: category, preset: .auto, extraReserved: extra,
                                         decisionClass: decisionClass) == .approve
            }
        }
        let kinds = everyKind().filter { always($0, category: nil) }
        var seen = Set<String>()
        let categories = (ReservedMatters.categories + extra.compactMap(ReservedMatters.normalize))
            .filter { seen.insert($0).inserted }
            .filter { always(.other, category: $0) }
            .map { ApprovalPage.AlwaysYours.Category(category: $0, plain: ReservedMatters.plainWords($0)) }
        // Section 3: the kinds that depend on the preset, by risk.
        let matrix = everyKind().filter { !kinds.contains($0) }.flatMap { kind in
            AskRisk.allCases.map { risk in
                ApprovalPage.MatrixRow(kind: kind, risk: risk, cells: AutonomyPreset.allCases.map {
                    .init(preset: $0, role: AutonomyPolicy.ownerRole(kind: kind, risk: risk, category: nil, preset: $0,
                                                                     extraReserved: extra))
                })
            }
        }
        let sprintById = Dictionary(sprints.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = grants.filter { $0.revokedAt == nil }.sorted { $0.number < $1.number }.map { g in
            ApprovalPage.GrantLine(
                number: g.number, ref: g.ref, kind: g.kind, value: g.value,
                phrase: GrantPhrase.text(g, sprint: g.sprintId.flatMap { sprintById[$0] },
                                         itemKey: g.scope == .item ? g.scopeRef.flatMap { itemKeys[$0] } : nil,
                                         handle: (g.scope == .agent ? g.scopeRef : g.requesterId).flatMap { handles[$0] },
                                         activeNow: activeNow, calendar: calendar))
        }
        let share = 1 - (company.ownerReserve ?? (1 - weeklyShare))
        return ApprovalPage(
            setting: .init(preset: company.autonomy, title: company.autonomy.title, meaning: meaning(company.autonomy, extraReserved: extra)),
            alwaysYours: .init(kinds: kinds, categories: categories, goalChanging: goalChangingLine, supersedes: AutonomyPolicy.supersedeRule,
                               outsideContent: AutonomyPolicy.outsideContentRule),
            matrix: matrix,
            standing: .init(presets: AccessPreset.allCases.map { .init(preset: $0, meaning: meaning($0), on: presets.contains($0)) },
                            grants: lines),
            limits: .init(tiers: EffortTier.allCases.map {
                let b = TierBudget.of($0)
                return .init(tier: $0, maxTurns: b.maxTurns, maxTokens: b.maxTokens, maxCostLE: b.maxCostLE)
            }, ultraShare: company.ultraShare, weeklyShare: share, grantsNeverSpend: grantsNeverSpend))
    }

    /// The page read from the store: the active grants (`Store.grants`), the enabled presets, the sprints and handles.
    public static func page(store: Store, companyId: String, now: Date = Date(), calendar: Calendar = .current) throws -> ApprovalPage {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("company \(companyId)") }
        let grants = try store.grants(companyId: companyId)
        let handles = Dictionary(try store.agents(companyId: companyId).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var keys: [String: String] = [:]
        for g in grants where g.scope == .item { if let id = g.scopeRef, let k = try store.workItem(id: id)?.key { keys[id] = k } }
        return page(company: company, pack: store.catalog.pack(company.packId), grants: grants,
                    presets: try store.enabledPresets(companyId: companyId), sprints: try store.sprints(companyId: companyId), now: now,
                    handles: handles, itemKeys: keys, activeNow: store.activeNow(companyId: companyId), weeklyShare: store.weeklyShare(),
                    calendar: calendar)
    }

    /// `page` with every company text replaced by its gated form (`ResultsText.shown`: `(withheld)` when it holds a stored value,
    /// `(held)` for all of it when `gate` is nil): the grants' values and phrases, and the categories the pack adds.
    public static func gated(_ page: ApprovalPage, gate: GlobalSearch.TextGate?) -> ApprovalPage {
        func shown(_ s: String) -> String { ResultsText.shown(s, max: 1000, gate: gate) ?? "" }
        var p = page
        p.alwaysYours.categories = page.alwaysYours.categories.map {
            ReservedMatters.categories.contains($0.category) ? $0 : .init(category: shown($0.category), plain: shown($0.plain))
        }
        p.standing.grants = page.standing.grants.map { g in
            var g = g
            g.value = shown(g.value); g.phrase = shown(g.phrase)
            return g
        }
        return p
    }

    /// The plain-text page (`brahma approvals`): sections 1–5, one line each entry. The caller passes it through `safe()`.
    public static func lines(_ page: ApprovalPage) -> [String] {
        var out = ["Your setting: \(page.setting.title)", "  \(page.setting.meaning)", "  Change it: brahma company autonomy <company> everything|important|auto", ""]
        out.append("Always yours, whatever the setting:")
        out += page.alwaysYours.kinds.map { "  \($0.title)" }
        out += page.alwaysYours.categories.map { "  \($0.plain)" }
        out.append("  \(page.alwaysYours.goalChanging)")
        out.append("  \(page.alwaysYours.supersedes)")
        out.append("  \(page.alwaysYours.outsideContent)")
        out.append("")
        out.append("Depends on your setting (" + AutonomyPreset.allCases.map {
            $0 == page.setting.preset ? "[\($0.title)]" : $0.title
        }.joined(separator: " | ") + "):")
        for row in page.matrix {
            out.append("  \(row.kind.title), \(row.risk.rawValue) risk: " + row.cells.map(\.text).joined(separator: " | "))
        }
        out.append("")
        out.append("Standing permissions:")
        out += page.standing.presets.map { "  \($0.preset.rawValue) (\($0.on ? "on" : "off")): \($0.meaning)" }
        if page.standing.grants.isEmpty { out.append("  No active grants.") }
        out += page.standing.grants.map { "  \($0.ref) \($0.kind.rawValue) \($0.value): \($0.phrase)" }
        out.append("")
        out.append("Spending limits the engine enforces:")
        out += page.limits.tiers.map {
            "  \($0.tier.label) items: \($0.maxTurns) turns, \($0.maxTokens / 1000)k tokens, $\(String(format: "%.2f", $0.maxCostLE)) LE"
        }
        out.append("  Ultra runs: up to \(Int((page.limits.ultraShare * 100).rounded()))% of the company's weekly share")
        out.append("  This company's weekly share: \(Int((page.limits.weeklyShare * 100).rounded()))% of the allowance")
        out.append("  \(page.limits.grantsNeverSpend)")
        return out
    }
}

/// Plan O (spec §6.5 item 4): how long a grant lasts and for whom, in plain words.
public enum GrantPhrase {
    public static func text(_ grant: Grant, sprint: Sprint?, itemKey: String?, handle: String?, activeNow: Double? = nil,
                            calendar: Calendar = .current) -> String {
        let who = handle.map { "@\($0)" } ?? "the agent"
        var text: String
        switch grant.scope {
        case .once: text = "Approved once: the next turn of \(who) only"
        case .item: text = "For \(itemKey ?? "its item") while it's open"
        case .agent: text = "For \(who)"
        case .role: text = "For every \(grant.scopeRef ?? "role") agent"
        case .company: text = "For every agent"
        }
        if grant.scope != .once {
            switch grant.duration {
            case .turn: text += ", for one turn"
            case .always: text += ", until you revoke it"
            case .sprint:
                if let sprint {
                    text += ", until \(sprint.name) ends"
                    if let start = sprint.startedAt, let end = calendar.date(byAdding: .day, value: sprint.timeboxDays, to: start) {
                        let f = DateFormatter()
                        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
                        f.dateFormat = "MMM d"
                        text += " (about \(f.string(from: end)))"
                    }
                } else {
                    text += ", for a while"
                }
            }
        }
        if let uses = grant.usesLeft { text += "; \(uses) use\(uses == 1 ? "" : "s") left" }
        if let expires = grant.expiresActive, let activeNow {
            let hours = max(0, Int(((expires - activeNow) / 3600).rounded()))
            text += "; about \(hours) active hour\(hours == 1 ? "" : "s") left"
        }
        return text
    }
}

extension ReservedMatters {
    /// Plan O (spec §6.5 item 2): plain words for each built-in category. A category missing here shows as itself.
    public static let plain: [String: String] = [
        "money": "Anything that spends money",
        "outbound": "Anything sent outside the company",
        "termination": "Letting an agent go",
        "prompt-change": "Changes to agents' instructions",
        "contracts": "Contracts",
        "pricing": "Pricing",
        "legal": "Legal matters",
        "press": "Press and public statements",
        "exec-staffing": "Hiring or changing leads",
        "permissions": "Permissions",
        "connectors": "Connecting outside services",
        "stage": "Changing the company's stage",
        "data-deletion": "Deleting data",
        "engine-code": "Changes to Brahma's own code",
    ]

    public static func plainWords(_ category: String) -> String { plain[category] ?? category }
}

extension AskKind {
    /// Kinds Plan O adds (O13's `next`); listed here so the approvals page covers them.
    static var planOKinds: [AskKind] { [.next] }
}

extension OwnerRole: Codable {}
