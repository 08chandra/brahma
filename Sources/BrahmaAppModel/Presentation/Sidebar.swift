import Foundation
import BrahmaCore

public enum SidebarItem: Hashable, Sendable {
    case missionControl, activity, agents
    case backlog, board, inbox
    /// Work › Releases (symbol `shippingbox`; mono chip = open releases).
    case releases
    /// Work › Merge queue (Plan 4a; symbol `arrow.triangle.merge`; mono chip = open requests).
    case mergeQueue
    /// Work › Resources: the owner's files, folders and links (symbol `paperclip`).
    case resources
    /// Work › Handbook: the company handbook's pages and the memory browser (symbol `book.closed`).
    case handbook
    /// Work › Budget: this week's pace and spend by mode, and the storage meter (symbol `gauge`).
    case budget
    /// Inbox › Grants (the ledger and presets) and Inbox › Digest.
    case inboxGrants, inboxDigest
    case settingsBackups
    /// Settings › Engine (Plan R Task 19, symbol `engine.combustion`): the engine service, its login service and its log.
    case settingsEngine
    /// Company › Settings: permissions, network, secrets, notifications.
    case companySettings
    /// Settings › What needs your approval (Plan O Task O12, symbol `checkmark.shield`).
    case approvals
    case channel(id: String)
    case dm(handle: String)
}

/// A sidebar conversation row, raw (Plan G7: its title is internal; a view draws `shown(gate:)`).
public struct SidebarRow: Equatable, Identifiable, Sendable {
    public var item: SidebarItem
    var title: String
    public var unread: Int
    public var id: SidebarItem { item }

    /// Plan G7: the row as drawn: the glyph (`#`, `@` or none: engine), the name (a channel slug or DM name, gated whole
    /// with its glyph) and the accessibility label.
    public func shown(gate: DisplayGate) -> ShownSidebarRow {
        let glyph: Shown = title.hasPrefix("#") ? .engine("#") : title.hasPrefix("@") ? .engine("@") : .engine("")
        let name: Shown
        if gate.holds(title) {
            name = .withheldLine
        } else {
            name = gate.line(title.hasPrefix("#") || title.hasPrefix("@") ? String(title.dropFirst()) : title)
        }
        return ShownSidebarRow(item: item, glyph: glyph, name: name, label: gate.line(title), unread: unread)
    }

    init(item: SidebarItem, title: String, unread: Int) {
        self.item = item
        self.title = title
        self.unread = unread
    }
}

public struct SidebarSections: Equatable, Sendable {
    public var channels: [SidebarRow] = []
    public var directMessages: [SidebarRow] = []
    public var agentConversations: [SidebarRow] = []

    public init() {}

    public init(channels: [Channel], unread: [String: Int]) {
        for c in channels {
            let title = ChannelTitle.title(c)
            let count = unread[c.id] ?? 0
            switch c.kind {
            case .channel:
                self.channels.append(SidebarRow(item: .channel(id: c.id), title: title, unread: count))
            case .dm:
                let handles = c.name.split(separator: ":").dropFirst().map(String.init)
                if handles.contains("owner"), let other = handles.first(where: { $0 != "owner" }) {
                    directMessages.append(SidebarRow(item: .dm(handle: other), title: title, unread: count))
                } else {
                    agentConversations.append(SidebarRow(item: .channel(id: c.id), title: title, unread: count))
                }
            }
        }
    }
}

/// Plan G7: a sidebar conversation row as drawn.
public struct ShownSidebarRow: Equatable, Identifiable, Sendable {
    public var item: SidebarItem
    public var glyph: Shown
    public var name: Shown
    /// The accessibility label (the title whole, gated).
    public var label: Shown
    public var unread: Int
    public var id: SidebarItem { item }
}
