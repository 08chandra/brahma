import Foundation
import BrahmaCore

// Plan O (spec §9): the `Shown` projections of Plan O's pages. They live beside G's `ShownRows.swift` (not in it) so the
// Plan O lanes never edit G's file at the same place; the rules are G's: engine words are literals or `EngineText`, and
// every company text (a grant value, a handle or item key in a grant phrase, a pack's extra category) is a gated line.

/// Plan O Task O12 (spec §6.5): the "What needs your approval" page as drawn.
public struct ApprovalRows: Sendable, Equatable {
    public struct Column: Sendable, Equatable, Identifiable {
        public let preset: AutonomyPreset
        public let title: Shown
        /// The company's current preset: the highlighted column.
        public let isCurrent: Bool
        public var id: AutonomyPreset { preset }
    }

    public struct Cell: Sendable, Equatable, Identifiable {
        public let preset: AutonomyPreset
        public let text: Shown
        public let ownerDecides: Bool
        public let isCurrent: Bool
        public var id: AutonomyPreset { preset }
    }

    public struct MatrixRow: Sendable, Equatable, Identifiable {
        public let id: String
        public let kind: Shown
        public let risk: Shown
        public let cells: [Cell]
    }

    public struct Line: Sendable, Equatable, Identifiable {
        public let id: String
        public let text: Shown
    }

    public struct PresetLine: Sendable, Equatable, Identifiable {
        public let preset: AccessPreset
        public let code: Shown
        public let meaning: Shown
        public let on: Bool
        public var id: AccessPreset { preset }
    }

    public struct GrantLine: Sendable, Equatable, Identifiable {
        public let number: Int
        public let ref: Shown
        public let kind: Shown
        /// Company text (a domain or a path), gated.
        public let value: Shown
        /// Company text (a handle, an item key), gated whole.
        public let phrase: Shown
        public var id: Int { number }
    }

    public let preset: AutonomyPreset
    public let settingTitle: Shown
    public let settingMeaning: Shown
    public let columns: [Column]
    public let alwaysYours: [Line]
    public let matrix: [MatrixRow]
    public let presets: [PresetLine]
    public let grants: [GrantLine]
    public let limits: [Line]
}

extension ShownRows {
    /// The approvals page through `gate`. Engine words come from the switches below (each the core constant's literal, pinned
    /// by `ApprovalsModelTests.engineWordsMatchCore`); a pack's extra category and every grant's value and phrase are lines.
    static func approvals(_ page: ApprovalPage, gate: DisplayGate) -> ApprovalRows {
        let current = page.setting.preset
        var always: [ApprovalRows.Line] = page.alwaysYours.kinds.map {
            .init(id: "kind:" + $0.rawValue, text: .engine("\(EngineToken.askKind($0))"))
        }
        always += page.alwaysYours.categories.map {
            .init(id: "cat:" + $0.category, text: categoryWords($0.category) ?? gate.line($0.plain))
        }
        always.append(.init(id: "goal", text: .engine("Any decision that changes the company's goal.")))
        always.append(.init(id: "supersedes", text: .engine("An ask that replaces one you decided, or are still deciding, always comes back to you.")))
        always.append(.init(id: "outside", text: .engine("An ask that came from outside content always waits for you; an agent approver only adds its note.")))
        let matrix = page.matrix.map { row in
            ApprovalRows.MatrixRow(
                id: row.kind.rawValue + ":" + row.risk.rawValue, kind: .engine("\(EngineToken.askKind(row.kind))"), risk: riskWords(row.risk),
                cells: row.cells.map {
                    .init(preset: $0.preset, text: $0.role == .approve ? .engine("You decide") : .engine("You're told"),
                          ownerDecides: $0.role == .approve, isCurrent: $0.preset == current)
                })
        }
        let presets = page.standing.presets.map {
            ApprovalRows.PresetLine(preset: $0.preset, code: presetCode($0.preset), meaning: presetMeaning($0.preset), on: $0.on)
        }
        let grants = page.standing.grants.map {
            ApprovalRows.GrantLine(number: $0.number, ref: .engine("\(EngineToken.ref(prefix: .G, number: $0.number))"),
                                   kind: grantKind($0.kind), value: gate.line($0.value, max: 400), phrase: gate.line($0.phrase, max: 400))
        }
        var limits: [ApprovalRows.Line] = page.limits.tiers.map {
            let cost = $0.maxCostLE
            let tokens = $0.maxTokens / 1000
            let line: Shown = switch $0.tier {
            case .s: .engine("S items: \($0.maxTurns) turns, \(tokens)k tokens, $\(cost, format: .number.precision(.fractionLength(2))) LE")
            case .m: .engine("M items: \($0.maxTurns) turns, \(tokens)k tokens, $\(cost, format: .number.precision(.fractionLength(2))) LE")
            case .l: .engine("L items: \($0.maxTurns) turns, \(tokens)k tokens, $\(cost, format: .number.precision(.fractionLength(2))) LE")
            }
            return .init(id: "tier:" + $0.tier.rawValue, text: line)
        }
        limits.append(.init(id: "ultra", text: .engine("Ultra runs: up to \(Int((page.limits.ultraShare * 100).rounded()))% of the company's weekly share")))
        limits.append(.init(id: "share", text: .engine("This company's weekly share: \(Int((page.limits.weeklyShare * 100).rounded()))% of the allowance")))
        limits.append(.init(id: "grants", text: .engine("Grants open access; they never allow spending.")))
        return ApprovalRows(
            preset: current, settingTitle: current.shownTitle,
            // The literal is the generated sentence for the built-in matrix; a pack that changed it (none does) draws the
            // generated text gated.
            settingMeaning: autonomyMeaningMatches(page) ? autonomyMeaning(current) : gate.line(page.setting.meaning, max: 400),
            columns: AutonomyPreset.allCases.map { .init(preset: $0, title: $0.shownTitle, isCurrent: $0 == current) },
            alwaysYours: always, matrix: matrix, presets: presets, grants: grants, limits: limits)
    }

    static func autonomyMeaning(_ p: AutonomyPreset) -> Shown {
        switch p {
        case .everything: .engine("You decide every decision before the work goes ahead.")
        case .important: .engine("You decide Idea / PRD, Architecture and Release at any risk, and Decision and Mode boost when high-risk; you're told about the rest.")
        case .auto: .engine("Agents go ahead with every decision below and tell you; what is always yours still waits for you.")
        }
    }

    static func autonomyMeaningMatches(_ page: ApprovalPage) -> Bool { autonomyMeaning(page.setting.preset).text == page.setting.meaning }

    static func presetMeaning(_ p: AccessPreset) -> Shown {
        switch p {
        case .readOnlyWebForEngineers: .engine("Engineers may read well-known documentation sites without asking.")
        case .autoModeLowRisk: .engine("Under Auto, low-risk web reads are approved for the asking agent until the sprint ends.")
        }
    }

    static func presetCode(_ p: AccessPreset) -> Shown {
        switch p {
        case .readOnlyWebForEngineers: .engine("readonly-web-engineers")
        case .autoModeLowRisk: .engine("auto-low-risk")
        }
    }

    static func riskWords(_ r: AskRisk) -> Shown {
        switch r {
        case .low: .engine("low risk")
        case .medium: .engine("medium risk")
        case .high: .engine("high risk")
        }
    }

    static func grantKind(_ k: GrantKind) -> Shown {
        switch k {
        case .networkDomain: .engine("network_domain")
        case .webDomain: .engine("web_domain")
        case .readPath: .engine("read_path")
        case .extension: .engine("extension")
        }
    }

    /// The built-in categories' plain words (`ReservedMatters.plain`); nil for a pack's own category (company text).
    static func categoryWords(_ category: String) -> Shown? {
        switch category {
        case "money": .engine("Anything that spends money")
        case "outbound": .engine("Anything sent outside the company")
        case "termination": .engine("Letting an agent go")
        case "prompt-change": .engine("Changes to agents' instructions")
        case "contracts": .engine("Contracts")
        case "pricing": .engine("Pricing")
        case "legal": .engine("Legal matters")
        case "press": .engine("Press and public statements")
        case "exec-staffing": .engine("Hiring or changing leads")
        case "permissions": .engine("Permissions")
        case "connectors": .engine("Connecting outside services")
        case "stage": .engine("Changing the company's stage")
        case "data-deletion": .engine("Deleting data")
        case "engine-code": .engine("Changes to Brahma's own code")
        default: nil
        }
    }
}

/// Plan O Task O18 (spec §6.8, E1, E8): the Results strip and the timeline as drawn. Titles, numbers and the engine's words
/// are engine text; a line naming an item, a release version, a hosting project, a URL, a preview or a stored setting value
/// is a gated line (whole).
public struct ResultsRows: Sendable, Equatable {
    public enum TileID: String, Sendable, Equatable { case shipped, live, spend, approvals }

    public struct Tile: Sendable, Equatable, Identifiable {
        public let id: TileID
        public let title: Shown
        public let value: Shown
        public let lines: [Shown]
        /// Drawn with the warning colour (a rolled-back release, a failed main check).
        public let warn: Bool
        public let target: SelectTarget
        /// The sheet the tile's Export replay… button opens (Shipped: this week's); nil draws no button.
        public var export: AppSheet? = nil
    }

    public struct Bar: Sendable, Equatable, Identifiable {
        public let day: Date
        public let merges: Int
        public var id: Date { day }
    }

    public struct Mark: Sendable, Equatable, Identifiable {
        public let id: Int
        public let at: Date
        public let kind: OutcomeTimeline.Kind
        public let label: Shown
    }

    /// The turning points whose label is drawn, by mark id, with how many older ones close before it share that label ("+1"):
    /// labels of marks under six days apart would be drawn over each other. Every mark still has its line.
    public var labelled: [Int: Int] {
        var counts: [Int: Int] = [:]
        var anchor: Mark?
        for mark in marks.filter({ $0.kind != .merge }).sorted(by: { ($0.at, $0.id) > ($1.at, $1.id) }) {
            if let anchor, anchor.at.timeIntervalSince(mark.at) < 6 * 86_400 {
                counts[anchor.id, default: 0] += 1
            } else {
                anchor = mark
                counts[mark.id] = 0
            }
        }
        return counts
    }

    /// The count beside a shared label; nil when the label is one mark's alone.
    public static func more(_ count: Int) -> Shown? { count > 0 ? .engine("+\(count)") : nil }

    /// Nothing to draw in the timeline: it says so instead of an empty grid.
    public var isChartEmpty: Bool { marks.isEmpty && bars.allSatisfy { $0.merges == 0 } }

    public let tiles: [Tile]
    public let bars: [Bar]
    public let marks: [Mark]
}
