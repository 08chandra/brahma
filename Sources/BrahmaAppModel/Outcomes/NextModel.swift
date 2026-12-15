import Foundation
import Observation
import BrahmaCore

/// Plan O Task O14 (spec §6.6, E4): the What next button and the Inbox card of a `next` ask. A view draws only `button()` and
/// `NextModel.card(...)`: the reason is engine text, every option's words are gated lines. Asking and choosing go through
/// the owner's own paths (`Store.requestNextTasks`, `Store.ownerChoose`) by `AppModel.ownerAct`, so the Inbox refreshes and a
/// refusal lands in the app's error line.
@MainActor @Observable
public final class NextModel {
    public nonisolated static let label: Shown = .engine("What next?")
    public nonisolated static let working: Shown = .engine("The concierge is working on your options")
    public nonisolated static let capped: Shown = .engine("Asked \(NextTasks.dailyCap) times today; try again tomorrow")
    public nonisolated static let unknown: Shown = .engine("What next can't be checked right now")
    public nonisolated static let taintMarker: Shown = .engine("Read from outside content: check the sources before choosing")
    public nonisolated static let question: Shown = .engine("Which of these should be the next task?")

    /// The button as drawn: disabled with its reason while one is open, past the daily cap, or before the status is read.
    public struct Button: Equatable, Sendable {
        public let enabled: Bool
        public let label: Shown
        public let reason: Shown?
    }

    /// A `next` ask's card: its options numbered from 1, the recommended one marked, the taint marker when the concierge
    /// read outside content (or the ask can't be read).
    public struct Card: Equatable, Sendable {
        public struct Option: Equatable, Sendable, Identifiable {
            public let number: Int
            public let title: Shown
            public let why: Shown
            public let sources: Shown
            public let recommended: Bool
            public var id: Int { number }
        }
        public let options: [Option]
        public let tainted: Shown?
    }

    @ObservationIgnored private let app: AppModel
    private(set) var companyId: String?
    private(set) var status: NextTasks.Status?
    @ObservationIgnored private var generation = 0

    public init(app: AppModel) { self.app = app }

    /// What a view watches to reread the status: the selected company and its Inbox (ids and states).
    public struct RefreshKey: Equatable, Sendable {
        let company: String?
        let inbox: [String]
    }

    public static func refreshKey(_ app: AppModel) -> RefreshKey {
        RefreshKey(company: app.selectedCompanyId, inbox: app.work.inbox.map { "\($0.id)|\($0.status.rawValue)" })
    }

    /// Rereads the selected company's status (what is open, today's count).
    public func refresh() async {
        let companyId = app.selectedCompanyId
        if self.companyId != companyId { status = nil }
        self.companyId = companyId
        guard let companyId else { return }
        generation += 1
        let mine = generation
        let store = app.store
        let read = await Task.detached { try? store.nextTasksStatus(companyId: companyId) }.value
        guard mine == generation, self.companyId == companyId else { return }
        status = read
    }

    public func button() -> Button {
        guard let status else { return Button(enabled: false, label: Self.label, reason: companyId == nil ? nil : Self.unknown) }
        if let open = status.open { return Button(enabled: false, label: Self.label, reason: Self.reason(open: open)) }
        if status.capped { return Button(enabled: false, label: Self.label, reason: Self.capped) }
        return Button(enabled: true, label: Self.label, reason: nil)
    }

    /// The reason for an open What next: the pending ask by its ref, or the concierge still working.
    nonisolated static func reason(open: String) -> Shown {
        if open.hasPrefix("A-"), let n = Int(open.dropFirst(2)) {
            return .engine("Answer \(EngineToken.ref(prefix: .A, number: n)) in your Inbox first")
        }
        return working
    }

    /// Asks the concierge (the owner's path); true when the request was made.
    @discardableResult
    public func ask() async -> Bool {
        guard let companyId = app.selectedCompanyId else { return false }
        let made = await app.ownerAct("ask what next") { store, owner in
            _ = try store.requestNextTasks(companyId: companyId, owner: owner)
            return true
        }
        await refresh()
        return made ?? false
    }

    /// The owner's pick on a `next` row: `option` 1…n makes the Backlog item (its key returned), nil rejects them all.
    @discardableResult
    public func choose(row: InboxRow, option: Int?) async -> String? {
        let askId = row.idText
        let key = await app.ownerAct(option == nil ? "reject the options" : "choose the option") { store, owner in
            try store.ownerChoose(askId: askId, option: option, owner: owner)?.key
        }
        await refresh()
        return key ?? nil
    }

    /// A `next` row's card as drawn through `gate`. `ask` is the row's ask record (its taint); nil marks it tainted.
    public nonisolated static func card(row: InboxRow, ask: Ask?, gate: DisplayGate) -> Card {
        // Fix round: the recommended option by its number (the engine's `details`), never by matching labels.
        let recommended = NextTasks.recommended(fromDetails: row.details)
        let options = row.options.enumerated().map { i, o in
            let n = i + 1
            let sources = NextTasks.sources(fromDetails: row.details, option: n)
            return Card.Option(number: n, title: gate.line(o.label, max: NextTasks.titleMax),
                               why: gate.line(o.pros, max: NextTasks.whyMax + 20),
                               sources: gate.line("Sources: " + (sources.isEmpty ? "none" : sources.joined(separator: ", ")), max: 400),
                               recommended: recommended == n)
        }
        return Card(options: options, tainted: ask?.taintedOrigin == false ? nil : taintMarker)
    }
}

extension AppModel {
    /// A `next` row's card through the company's gate, its taint read from the row's ask record.
    public func nextCard(_ row: InboxRow) -> NextModel.Card {
        NextModel.card(row: row, ask: work.inbox.first { row.isAsk($0.id) }, gate: companyGate)
    }
}
