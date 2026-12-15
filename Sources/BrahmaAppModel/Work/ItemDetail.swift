import Foundation
import BrahmaCore

/// What the backlog inspector shows besides the item's own fields: its newest events, what it waits for, and where its work lives.
/// Plan G6: its text is internal (raw); a view draws `ShownItemDetail` (`AppModel.itemCard`).
public struct ItemDetail: Equatable, Sendable {
    struct EventLine: Equatable, Sendable, Identifiable {
        var id: Int64
        var time: Date
        var actor: String
        var kind: String
        var text: String
    }

    struct Dependency: Equatable, Sendable, Identifiable {
        var key: String
        var title: String
        var status: WorkItemStatus
        var id: String { key }
    }

    /// The inspector shows this many events, newest first.
    public static let eventLimit = 20

    var key: String
    var events: [EventLine] = []
    var dependencies: [Dependency] = []
    /// The mono tail of the newest check run's output, nil when there is none.
    var checkTail: String?
    /// "item/<KEY>" while the item has a branch or a lease.
    var branch: String?
    var worktree: String?
    var parentKey: String?
    /// Final review half B: an item the owner's MCP client filed: `ClientLabel.line` (who, whether the owner confirmed it, and
    /// the command that does). Nil for any other item.
    var clientLine: String?
    var clientUnconfirmed = false

    static func load(store: Store, item: WorkItem, handles: [String: String], workspace: String) throws -> ItemDetail {
        var d = ItemDetail(key: item.key)
        let clients = Dictionary(try store.ownerClients().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func actor(_ id: String) -> String {
            if id == "owner" { return "you" }
            if let client = ClientLabel.clientId(actor: id) { return ClientLabel.who(clients[client]) }
            return handles[id].map { "@" + $0 } ?? "Brahma"
        }
        let events = try store.itemEvents(itemId: item.id, limit: eventLimit)
        d.events = events.reversed().compactMap { e in
            e.id.map {
                EventLine(id: $0, time: e.createdAt, actor: e.viaClientId.map { ClientLabel.who(clients[$0]) } ?? actor(e.actorId),
                          kind: e.kind.rawValue, text: e.text)
            }
        }
        if let client = item.viaClientId, let company = try store.company(id: item.companyId) {
            d.clientLine = ClientLabel.line(ref: item.key, companySlug: company.slug, name: clients[client],
                                            confirmed: item.clientConfirmedAt != nil,
                                            edited: item.clientConfirmedAt != nil && store.clientTextEdited(item))
            d.clientUnconfirmed = item.clientConfirmedAt == nil
        }
        d.dependencies = try store.dependencies(itemId: item.id).map { Dependency(key: $0.key, title: $0.title, status: $0.status) }
        if let run = try store.latestVerifications(companyId: item.companyId)[item.id], let tail = run.outputTail, !tail.isEmpty {
            d.checkTail = tail
        }
        let hasLease = try store.lease(itemId: item.id) != nil
        if hasLease || item.linkedBranch != nil || item.status == .inProgress || item.status == .inReview {
            d.branch = item.linkedBranch ?? "item/\(item.key)"
            if !workspace.isEmpty {
                d.worktree = GitWorkspace(root: URL(fileURLWithPath: workspace, isDirectory: true)).worktreePath(key: item.key).path
            }
        }
        if let parent = item.parentId { d.parentKey = try store.workItem(id: parent)?.key }
        return d
    }
}

extension AppModel {
    /// The inspector's extra detail for an item, read off the main actor, raw. Task 10 fix round 2 (Ruling 5) under Plan G:
    /// the "Waits for" titles are drawn through the company's gate with the card (`ShownRows.itemDetail`): withheld when one
    /// holds a stored value, every one withheld when the values can't be read.
    public func itemDetail(key: String) async -> ItemDetail? {
        guard let item = item(key: key) else { return nil }
        let store = self.store, handles = self.handles, workspace = work.workspace
        return try? await Task.detached { try ItemDetail.load(store: store, item: item, handles: handles, workspace: workspace) }.value
    }

    /// The company's own auto-merge toggle (off by default; turning it off revokes). Never goes through `updateCompany`.
    public func setAutoMergeSmall(_ on: Bool) async {
        guard let companyId = selectedCompanyId else { return }
        let store = self.store
        do {
            try await Task.detached { try store.setAutoMergeSmall(companyId: companyId, on) }.value
            await tick(forceSnapshot: true)
        } catch {
            errorMessage = "Couldn't change auto-merge: \(error)"
        }
    }

    public var autoMergeSmall: Bool { selectedCompany?.company.autoMergeSmall ?? false }

    /// Takes the plan tier the CLI reported as the configured one (the owner confirmed the alert).
    public func confirmReportedPlan() async {
        let store = self.store
        do {
            try await Task.detached {
                guard let reported = try store.latestProbe()?.reportedSubscription,
                      let tier = PlanTier(reportedSubscription: reported) else { return }
                try store.setPlanTier(tier)
            }.value
            await tick(forceSnapshot: true)
        } catch {
            errorMessage = "Couldn't save the plan: \(error)"
        }
    }
}
