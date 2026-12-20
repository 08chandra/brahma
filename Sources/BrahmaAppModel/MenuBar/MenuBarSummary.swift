import Foundation
import BrahmaCore

/// Plan G11 (D1): a menu bar row. The raw texts are internal; the menu draws the `shown…` fields, each gated with the row's
/// own company's values (a native NSMenu: the theme does not apply, but the text is the gate's).
public struct MenuCompanyRow: Equatable, Identifiable, Sendable {
    var idText: String
    public var id: EntityID { EntityID(idText) }
    var name: String
    var statusText: String
    var toggleTitle: String
    public var isRunning: Bool
    /// Why nothing is running in this company (its first stall reason), nil while anything runs.
    var stallLine: String? = nil
    public var shownName: Shown
    public var shownStatus: Shown
    public var shownToggleTitle: Shown
    public var shownStall: Shown?

    init(id: String, name: String, statusText: String, toggleTitle: String, isRunning: Bool, stallLine: String?, gate: DisplayGate) {
        self.idText = id; self.name = name; self.statusText = statusText; self.toggleTitle = toggleTitle
        self.isRunning = isRunning; self.stallLine = stallLine
        shownName = gate.line(name)
        shownStatus = gate.line(statusText)
        shownToggleTitle = gate.line(toggleTitle)
        shownStall = stallLine.map { gate.line($0, max: 400) }
    }
}

public struct MenuBarSummary: Equatable, Sendable {
    var totals: String
    var pending: String
    var engine: String
    public var rows: [MenuCompanyRow]
    public var anyRunningAgents: Bool
    /// Asks waiting for the owner across all companies (shown next to the menu bar icon when above zero).
    public var badge: Int = 0
    /// Why nothing is running, for the first running company with nothing running; nil when all is well.
    var stall: String? = nil
    /// The owner's emergency stop holds (Task 7c): the menu offers Resume instead of STOP EVERYTHING.
    public var stopped: Bool = false
    /// The stop's first line ("STOPPED by the owner since HH:mm"), nil while not stopped.
    var stopLine: String? = nil
    /// Plan G11: the totals and pending lines (engine words and counts), the engine line (it can quote a failure: the
    /// app-wide gate), the stall line (its company's gate) and the stop line, as drawn.
    public var shownTotals: Shown
    public var shownPending: Shown
    public var shownEngine: Shown
    public var shownStall: Shown?
    public var shownStopLine: Shown?

    /// `gate`: a company's gate (`AppModel.displayGate(for:)`); `appWide`: every company's (`AppModel.appWideGate`).
    public static func make(companies: [CompanySummary], engine: EngineStatus?, stop: EngineStopRow? = nil,
                            timeZone: TimeZone = .current, gate: (String) -> DisplayGate = { _ in .unread },
                            appWide: DisplayGate = .unread) -> MenuBarSummary {
        let running = companies.reduce(0) { $0 + $1.counts.running }
        let ready = companies.reduce(0) { $0 + $1.counts.ready }
        let n = companies.count
        let totals = companies.isEmpty
            ? "No companies yet"
            : "\(running) running · \(ready) ready across \(n) \(n == 1 ? "company" : "companies")"
        let shownTotals: Shown = companies.isEmpty ? .engine("No companies yet")
            : n == 1 ? .engine("\(running) running · \(ready) ready across \(n) company")
            : .engine("\(running) running · \(ready) ready across \(n) companies")
        let waiting = companies.reduce(0) { $0 + $1.waitingOnOwner }
        let unread = companies.reduce(0) { $0 + $1.unread }
        let rows = companies.map { c -> MenuCompanyRow in
            let isRunning = c.company.status == .running
            let name = c.company.name
            return MenuCompanyRow(
                id: c.id.raw, name: name,
                statusText: isRunning ? "Running · \(c.counts.running) running · \(c.counts.ready) ready" : "Paused",
                toggleTitle: isRunning ? "Pause \(name)" : "Resume \(name)",
                isRunning: isRunning, stallLine: c.stallLine, gate: gate(c.id.raw))
        }
        let stallRow = rows.first { $0.isRunning && $0.stallLine != nil }
        let stall = stallRow.flatMap { row in row.stallLine.map { n > 1 ? "\(row.name): \($0)" : $0 } }
        let stopLine = stop.map { EmergencyStop.statusLine($0, timeZone: timeZone) }
        let engineText = engineLine(engine)
        return MenuBarSummary(totals: totals, pending: "\(waiting) waiting on you · \(unread) unread",
                              engine: engineText, rows: rows, anyRunningAgents: running > 0,
                              badge: companies.reduce(0) { $0 + $1.inboxCount }, stall: stall,
                              stopped: stop != nil, stopLine: stopLine,
                              shownTotals: shownTotals, shownPending: .engine("\(waiting) waiting on you · \(unread) unread"),
                              shownEngine: appWide.line(engineText, max: 400),
                              shownStall: stallRow.flatMap { row in stall.map { gate(row.id.raw).line($0, max: 400) } },
                              shownStopLine: stopLine.map { appWide.line($0, max: 400) })
    }

    private static func engineLine(_ status: EngineStatus?) -> String {
        switch status {
        case .service?: "Engine: running"
        case .waitingForLock?: EngineHeldText.menu
        case .starting?: "Engine: starting…"
        case .suspended(let reason)?: "Engine: paused — \(reason)"
        case .stopping?: "Engine: stopping…"
        case .stopped?: "Engine: stopped"
        case .updatePending?: "Engine: updating to this version…"
        case .olderElsewhere?: "Engine: an older one from another copy of Brahma"
        case .newerEngine?: "Engine: newer than this app — update Brahma"
        case .otherBuild?: "Engine: another build of Brahma"
        case .crashLoop?: "Engine: stopped after repeated crashes"
        case .failed(let m)?: "Engine: stopped — \(m)"
        case nil: "Engine: not connected"
        }
    }
}

extension AppModel {
    public var menuBar: MenuBarSummary {
        MenuBarSummary.make(companies: snapshot.companies, engine: engine?.status, stop: snapshot.stop, timeZone: snapshot.ownerTimeZone,
                            gate: { self.displayGate(for: $0) }, appWide: appWideGate)
    }
}
