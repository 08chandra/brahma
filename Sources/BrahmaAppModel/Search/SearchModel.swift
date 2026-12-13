import Foundation
import Observation
import BrahmaCore

/// A message hit, raw (Plan G7: its text is internal; a view draws `SearchModel.shown(_:gate:timeZone:)`).
public struct SearchHit: Equatable, Identifiable, Sendable {
    var message: Message
    var channelTitle: String
    /// "owner" or the agent's handle.
    var senderHandle: String
    /// `.channel(id:)` for a channel or agent DM, `.dm(handle:)` for an owner DM.
    public var target: SidebarItem
    var idText: String
    public var id: EntityID { EntityID(idText) }

    var isOwner: Bool { senderHandle == "owner" }
    /// The message's id (an action value: open it), never drawn.
    var messageId: String { message.id }
}

/// Plan G7: a message hit as drawn: its header composed whole (`#channel · @sender · HH:mm`) and its text, each gated.
public struct ShownSearchHit: Equatable, Sendable {
    public var header: Shown
    public var text: Shown
}

/// One group of memory-wide results (Plan ML): `ITEMS`, `ASKS`, `HANDBOOK`, `RESOURCES` or `MEMORY`, at most
/// `SearchModel.groupLimit` hits, already filtered by the access engine at owner scope. Hits live in memory only.
public struct SearchGroup: Equatable, Identifiable, Sendable {
    var title: String
    public var hits: [MemoryHit]
    /// Plan G12b: the group's title as drawn.
    public var shownTitle: Shown {
        switch title {
        case "ITEMS": .engine("ITEMS")
        case "ASKS": .engine("ASKS")
        case "HANDBOOK": .engine("HANDBOOK")
        case "RESOURCES": .engine("RESOURCES")
        case "MEMORY": .engine("MEMORY")
        default: .withheldLine
        }
    }
    /// Plan G5 (Plan C carry): hits found but not drawn (their ref holds a stored value, or isn't drawable as it is); the view
    /// shows one withheld row for them rather than dropping them silently.
    public var withheld: Int = 0
    public var id: EntityID { EntityID(title) }

    public init(title: String, hits: [MemoryHit], withheld: Int = 0) {
        self.title = title; self.hits = hits; self.withheld = withheld
    }
}

@MainActor @Observable
public final class SearchModel {
    public nonisolated static let limit = 50
    /// Hits per memory group.
    public nonisolated static let groupLimit = 5
    /// The memory groups beside MESSAGES, in display order, with the sources each searches. Messages have their own group
    /// (`hits`); hand-offs and sprint retros are recorded memory, so they sit under MEMORY.
    public nonisolated static let groupSources: [(title: String, sources: Set<MemorySource>)] = [
        ("ITEMS", [.item]),
        ("ASKS", [.ask, .decision]),
        ("HANDBOOK", [.kb]),
        ("RESOURCES", [.resource]),
        ("MEMORY", [.memory, .handoff, .retro]),
    ]
    nonisolated static var groupOrder: [String] { groupSources.map(\.title) }

    public var query = ""
    public private(set) var hits: [SearchHit] = []
    /// Plan G7: message hits found but not drawn (their text holds a stored value); one withheld row stands for them. A hit
    /// whose match fell only inside a value is dropped (no query finds a value's characters).
    public private(set) var withheldMessages = 0
    /// The non-empty memory groups, in `groupOrder`.
    public private(set) var groups: [SearchGroup] = []
    public private(set) var isSearching = false
    /// Ruling FW-B6-10 (N2): set when the memory groups are left out because the stored values couldn't be read.
    private(set) var notice: String?
    /// Plan G12b: a notice is showing (the view draws the engine notice).
    public var hasNotice: Bool { notice != nil }

    public nonisolated static let memoryNeedsValues =
        "Memory results are hidden: the company's stored secrets couldn't be read, so no result could be checked."
    /// The inline notice's text (engine-written).
    public nonisolated static var memoryNeedsValuesText: Shown {
        .engine("Memory results are hidden: the company's stored secrets couldn't be read, so no result could be checked.")
    }

    /// The withheld row of a group (engine-written).
    public nonisolated static func withheldHitsText(_ n: Int) -> Shown {
        n == 1 ? .engine("1 result withheld: it held one of your stored values, or can't be shown as it is")
               : .engine("\(n) results withheld: they held one of your stored values, or can't be shown as they are")
    }

    @ObservationIgnored private let store: Store
    /// Ruling G-R (a): the company's display gate for a run (the app's, fresh: `AppModel.freshDisplayGate(for:)`, wired by
    /// `useGate`); on its own, the values read through `DisplayGateReader` from the vault it was made with.
    @ObservationIgnored private var gateFor: @MainActor (String) async -> DisplayGate
    @ObservationIgnored private var generation = 0
    /// Test seam: runs off-main with the query before a run searches (holds a run to prove stale results are dropped).
    @ObservationIgnored var beforeSearch: (@Sendable (String) async -> Void)?

    /// `secretVault`: the store the memory groups are gated with; nil (or unreadable): no memory groups (fail closed).
    public init(store: Store, secretVault: (any SecretVault)?) {
        self.store = store
        self.gateFor = { companyId in
            await DisplayGateReader.read(store: store, companyIds: [companyId], vault: secretVault)[companyId] ?? .unread
        }
    }

    /// Wires the app's gate (Ruling G-R (a)): a run gates its memory groups through it, never a vault read of its own.
    func useGate(_ gate: @escaping @MainActor (String) async -> DisplayGate) { gateFor = gate }

    /// Plan G5 (Plan C carry): a company switch forgets the last company's results and its locked-vault notice; a run still in
    /// flight for it is dropped.
    public func reset() {
        generation += 1
        query = ""
        hits = []
        withheldMessages = 0
        groups = []
        notice = nil
        isSearching = false
    }

    /// Plan G7: a message hit as drawn through `gate` (the view's observed gate: a value stored later redraws it withheld).
    public nonisolated static func shown(_ hit: SearchHit, gate: DisplayGate, timeZone: TimeZone) -> ShownSearchHit {
        let time = TimeText.hm(hit.message.createdAt, timeZone: timeZone)
        return ShownSearchHit(header: gate.line("\(hit.channelTitle) · \(hit.isOwner ? "You" : "@" + hit.senderHandle) · \(time)", max: 400),
                              text: gate.show(hit.message.text))
    }

    /// Searches `companyId` for the trimmed query. A blank query clears the hits without querying.
    public func run(companyId: String) async throws {
        generation += 1
        let gen = generation
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            hits = []
            withheldMessages = 0
            groups = []
            notice = nil
            isSearching = false
            return
        }
        isSearching = true
        defer { if gen == generation { isSearching = false } }
        let (store, hook) = (self.store, beforeSearch)
        // Ruling FW-B6-10 (N2), G-R (a): the memory groups are matched and shown against the company's display gate, fresh.
        let displayGate = await gateFor(companyId)
        let gate = displayGate.textGate
        let (found, groups, read) = try await Task.detached {
            await hook?(q)
            return (try Self.search(store: store, companyId: companyId, query: q, gate: displayGate),
                    try Self.searchMemory(store: store, companyId: companyId, query: q, gate: gate), gate != nil)
        }.value
        guard gen == generation else { return }  // a newer run (or a clear) superseded this one (R-243)
        hits = found.hits
        withheldMessages = found.withheld
        self.groups = groups
        notice = read ? nil : Self.memoryNeedsValues
    }

    /// One owner-scope `MemoryIndex.gatedSearch` per group, `groupLimit` hits each; empty groups are left out. Ruling
    /// FW-B6-10 (N2): matched on the vault-blanked text (no query finds a value), a hit whose ref holds a value dropped, the
    /// snippet cut by the gate; the title, snippet and taint reason (drawn verbatim) are `HandbookPresentation.shown`. `gate`
    /// nil: no groups.
    nonisolated static func searchMemory(store: Store, companyId: String, query: String,
                                         gate: GlobalSearch.TextGate?) throws -> [SearchGroup] {
        guard let gate else { return [] }
        let index = MemoryIndex(store: store)
        let now = Store.now()
        return try groupSources.compactMap { group in
            let found = try index.gatedSearch(companyId: companyId, scope: .owner, query: query, sources: group.sources,
                                              limit: groupLimit, now: now, gate: gate)
            let hits = drawable(found, gate: gate)
                .map { hit in
                var h = hit
                h.title = HandbookPresentation.shown(hit.title, gate: gate)
                h.snippet = hit.snippet.map { HandbookPresentation.shown($0, gate: gate) }
                h.taintReason = hit.taintReason.map { HandbookPresentation.shown($0, gate: gate) }
                return h
            }
            let withheld = found.count - hits.count
            return hits.isEmpty && withheld == 0 ? nil : SearchGroup(title: group.title, hits: Array(hits.prefix(groupLimit)), withheld: withheld)
        }
    }

    /// The hits whose ref the view may draw verbatim (it is also what opens the hit): one holding a value is dropped, and
    /// (Ruling FW-B6-11 (4)) so is one whose display form differs from it (a hidden or bidi character, odd white space),
    /// so the drawn ref is always exactly the gated final string.
    nonisolated static func drawable(_ hits: [MemoryHit], gate: GlobalSearch.TextGate) -> [MemoryHit] {
        hits.filter { !gate.holdsSecret($0.ref) && gate.final($0.ref, max: Int.max) == $0.ref && !InvisibleMarkers.holdsHidden($0.ref) }
    }

    /// Plan G7: the message search, gated on both ends. The store's match is re-checked on the text with every stored value
    /// redacted (`TextGate.redacted`, display form): a hit whose query words are not all left there matched only inside a
    /// value and is dropped, so the search is no oracle for a value's characters. A hit that still matches but holds a value
    /// is counted as withheld, never drawn. Values not read: no message hits (the memory notice says why).
    nonisolated static func search(store: Store, companyId: String, query: String,
                                   gate: DisplayGate) throws -> (hits: [SearchHit], withheld: Int) {
        guard let textGate = gate.textGate else { return ([], 0) }
        let words = query.split(whereSeparator: { $0.isWhitespace }).map { GlobalSearch.TextGate.display(String($0), inert: false) }
            .filter { !$0.isEmpty }
        var withheld = 0
        let messages = try store.searchMessages(companyId: companyId, query: query, limit: limit).filter { m in
            // G6–G9 fix round 1: hidden characters are dropped before the redaction, so a value split by them is joined and
            // redacted too, and its characters can't match.
            let joined = Self.withoutHidden(m.text)
            let visible = GlobalSearch.TextGate.display(textGate.redacted(joined), inert: false)
                .replacingOccurrences(of: #"\[redacted [^\]]*\]"#, with: " ", options: .regularExpression)
            guard words.allSatisfy({ visible.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) else { return false }
            if gate.holds(m.text) {
                // A value the redaction could not take out (split by characters it can't see through), or one carried with
                // hidden characters, is dropped uncounted: a count that moved with the query would be an oracle for its
                // characters.
                if InvisibleMarkers.holdsHidden(m.text) || gate.holds(textGate.redacted(joined)) { return false }
                withheld += 1
                return false
            }
            return true
        }
        guard !messages.isEmpty else { return ([], withheld) }
        let channels = Dictionary(try store.channels(companyId: companyId).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let agents = Dictionary(try store.agents(companyId: companyId).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return (messages.compactMap { m in
            guard let channel = channels[m.channelId] else { return nil }
            let sender = m.senderId == "owner" ? "owner" : (m.senderId == "system" ? "system" : agents[m.senderId] ?? "unknown")
            return SearchHit(message: m, channelTitle: ChannelTitle.title(channel), senderHandle: sender,
                             target: target(for: channel), idText: m.id)
        }, withheld)
    }

    /// `text` without the hidden, bidi and format characters (white space kept).
    nonisolated static func withoutHidden(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !(InvisibleMarkers.isHidden($0) && !$0.properties.isWhitespace) && $0.properties.generalCategory != .format
        }))
    }

    private nonisolated static func target(for channel: Channel) -> SidebarItem {
        guard channel.kind == .dm else { return .channel(id: channel.id) }
        let parts = channel.name.split(separator: ":").map(String.init)
        let handles = parts.first == "dm" ? Array(parts.dropFirst()) : parts
        if handles.contains("owner"), let other = handles.first(where: { $0 != "owner" }) { return .dm(handle: other) }
        return .channel(id: channel.id)
    }
}
