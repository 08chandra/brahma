import Foundation
import Observation
import BrahmaCore

public struct SearchHit: Equatable, Identifiable, Sendable {
    public var message: Message
    public var channelTitle: String
    /// "owner" or the agent's handle.
    public var senderHandle: String
    /// `.channel(id:)` for a channel or agent DM, `.dm(handle:)` for an owner DM.
    public var target: SidebarItem
    public var id: String

    public var isOwner: Bool { senderHandle == "owner" }
}

/// One group of memory-wide results (Plan ML): `ITEMS`, `ASKS`, `HANDBOOK`, `RESOURCES` or `MEMORY`, at most
/// `SearchModel.groupLimit` hits, already filtered by the access engine at owner scope. Hits live in memory only.
public struct SearchGroup: Equatable, Identifiable, Sendable {
    public var title: String
    public var hits: [MemoryHit]
    /// Plan G5 (Plan C carry): hits found but not drawn (their ref holds a stored value, or isn't drawable as it is); the view
    /// shows one withheld row for them rather than dropping them silently.
    public var withheld: Int = 0
    public var id: String { title }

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
    public nonisolated static var groupOrder: [String] { groupSources.map(\.title) }

    public var query = ""
    public private(set) var hits: [SearchHit] = []
    /// The non-empty memory groups, in `groupOrder`.
    public private(set) var groups: [SearchGroup] = []
    public private(set) var isSearching = false
    /// Ruling FW-B6-10 (N2): set when the memory groups are left out because the stored values couldn't be read.
    public private(set) var notice: String?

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
    @ObservationIgnored private let secretVault: (any SecretVault)?
    @ObservationIgnored private var generation = 0
    /// Test seam: runs off-main with the query before a run searches (holds a run to prove stale results are dropped).
    @ObservationIgnored var beforeSearch: (@Sendable (String) async -> Void)?

    /// `secretVault`: the store the memory groups are gated with; nil (or unreadable): no memory groups (fail closed).
    public init(store: Store, secretVault: (any SecretVault)?) { self.store = store; self.secretVault = secretVault }

    /// Plan G5 (Plan C carry): a company switch forgets the last company's results and its locked-vault notice; a run still in
    /// flight for it is dropped.
    public func reset() {
        generation += 1
        query = ""
        hits = []
        groups = []
        notice = nil
        isSearching = false
    }

    /// Searches `companyId` for the trimmed query. A blank query clears the hits without querying.
    public func run(companyId: String) async throws {
        generation += 1
        let gen = generation
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            hits = []
            groups = []
            notice = nil
            isSearching = false
            return
        }
        isSearching = true
        defer { if gen == generation { isSearching = false } }
        let (store, hook, vault) = (self.store, beforeSearch, secretVault)
        let (found, groups, read) = try await Task.detached {
            await hook?(q)
            // Ruling FW-B6-10 (N2): the memory groups are matched and shown against the values read now.
            let known = vault.flatMap { try? store.knownSecretValues(companyId: companyId, vault: $0) }
            let gate = known.map { GlobalSearch.TextGate(knownValues: $0) }
            return (try Self.search(store: store, companyId: companyId, query: q),
                    try Self.searchMemory(store: store, companyId: companyId, query: q, gate: gate), gate != nil)
        }.value
        guard gen == generation else { return }  // a newer run (or a clear) superseded this one (R-243)
        hits = found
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

    private nonisolated static func search(store: Store, companyId: String, query: String) throws -> [SearchHit] {
        let messages = try store.searchMessages(companyId: companyId, query: query, limit: limit)
        guard !messages.isEmpty else { return [] }
        let channels = Dictionary(try store.channels(companyId: companyId).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let agents = Dictionary(try store.agents(companyId: companyId).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return messages.compactMap { m in
            guard let channel = channels[m.channelId] else { return nil }
            let sender = m.senderId == "owner" ? "owner" : (m.senderId == "system" ? "system" : agents[m.senderId] ?? "unknown")
            return SearchHit(message: m, channelTitle: ChannelTitle.title(channel), senderHandle: sender,
                             target: target(for: channel), id: m.id)
        }
    }

    private nonisolated static func target(for channel: Channel) -> SidebarItem {
        guard channel.kind == .dm else { return .channel(id: channel.id) }
        let parts = channel.name.split(separator: ":").map(String.init)
        let handles = parts.first == "dm" ? Array(parts.dropFirst()) : parts
        if handles.contains("owner"), let other = handles.first(where: { $0 != "owner" }) { return .dm(handle: other) }
        return .channel(id: channel.id)
    }
}
