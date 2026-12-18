import Foundation
import BrahmaCore

/// A panel of Company › Settings that can be scrolled to (Plan X1 Task 18: MODELS links to SECRETS; `settings:<section>`).
public enum SettingsSection: String, Equatable, Sendable, CaseIterable {
    case secrets, billing, models
    /// Plan O Task O7: the Notifications panel (its "Decide from notifications" toggle).
    case notifications
}

/// Plan O Task O12: a panel of Settings › What needs your approval that can be scrolled to (`approvals:<section>`).
public enum ApprovalsSection: String, Equatable, Sendable, CaseIterable {
    case setting, always, matrix, standing, limits
}

public enum SelectTarget: Equatable, Sendable {
    case missionControl, activity, agents
    case backlog, board, inbox
    /// Settings › Backups.
    case backups
    /// Inbox › Grants, Inbox › Digest, Company › Settings.
    case grants, digest, companySettings
    /// Plan O Task O12: Settings › What needs your approval (`approvals`), or scrolled to a section (`approvals:<section>`).
    case approvals
    /// Plan O Task O16: Mission Control, where the setup card is (`setup`).
    case setup
    /// Plan O Task O18: Mission Control with the Results strip (`results`).
    case results
    /// Plan O Task O18: Backlog with done items shown (the Shipped tile; `backlog-done`).
    case backlogDone
    case approvalsSection(ApprovalsSection)
    /// `settings:<section>` (Plan X1 Task 18): Company › Settings scrolled to that panel (`SettingsSection`).
    case settingsSection(SettingsSection)
    /// Work › Releases.
    case releases
    /// Work › Merge queue (Plan 4a; `merge`). `merge-settings` opens its sheet.
    case mergeQueue
    /// Work › Resources (Plan ML).
    case resources
    /// Handbook › PAGES (Plan ML).
    case handbook
    /// Handbook › MEMORY (the memory browser).
    case memory
    /// Work › Budget (Plan ML).
    case budget
    /// `replay:@<handle>[/yyyy-MM-dd]`: People with that agent's REPLAY open on that day (default today, owner's time zone).
    case replayAgent(handle: String, day: String?)
    /// `replay:<KEY>`: the backlog with that item's HISTORY open.
    case replayItem(key: String)
    /// `kb:<path>`: Handbook › PAGES with that page open (the path as given; pages are found case-insensitively).
    case kb(path: String)
    /// `preview:<name>` (a surface, lowercased), `preview:live` or `preview:artifacts`: Mission Control's preview pane on that tab.
    case preview(name: String)
    /// `artifact:<AR-n>` (through `Artifact.parseRef`; `artifact:A-3` is rejected): the ARTIFACTS tab on that artifact.
    case artifact(number: Int)
    case item(key: String)
    /// `release:<ref>`: Work › Releases with that release (`R-<n>`) selected in the inspector.
    case release(ref: String)
    /// `ask:<id>`: the Inbox, with that ask called out.
    case ask(id: String)
    case agent(handle: String)
    case channel(name: String)
    case dm(handle: String)
    case search(String)
    case sheet(AppSheet)
    /// Mission Control with the agent map.
    case map
    /// `ref:<companyId>/<canonical>` (Plan C): that company selected and the ref opened in the preview's OPENED slot. View-only: it
    /// never asks, shares, grants or spends, and a `ref:` without a company id is refused (nil).
    case ref(companyId: String, canonical: String)
    /// `find:<query>` (Plan C): the Show palette open with the query typed and its results shown, Enter never pressed.
    case find(String)
    /// `changes` (Plan C C6b): Mission Control's preview pane on the CHANGES tab (the board); `changes:<KEY>` selects that item's
    /// live diff vs main there.
    case changes(key: String?)

    public init?(_ s: String) {
        switch s {
        case "mission": self = .missionControl
        case "activity": self = .activity
        case "agents": self = .agents
        case "backlog": self = .backlog
        case "board": self = .board
        case "inbox": self = .inbox
        case "backups": self = .backups
        case "grants": self = .grants
        case "digest": self = .digest
        case "settings": self = .companySettings
        case "approvals": self = .approvals
        case "setup": self = .setup
        case "results": self = .results
        case "backlog-done": self = .backlogDone
        case "releases": self = .releases
        case "merge": self = .mergeQueue
        case "merge-settings": self = .sheet(.mergeSettings)
        case "resources": self = .resources
        case "handbook": self = .handbook
        case "memory": self = .memory
        case "budget": self = .budget
        case "new-item": self = .sheet(.newItem)
        case "hire": self = .sheet(.hire)
        case "new-company": self = .sheet(.newCompany)
        // Plan G13: the map's vacancy sheets (Mission Control's map is opened under them): `vacancy` adds a seat under the
        // Board, `vacancy:<handle>` under that agent, `fill-vacancy:<seat>` fills the open seat the map shows as `<seat>`.
        case "vacancy": self = .sheet(.vacancy(managerHandle: nil))
        case "map": self = .map
        case "changes": self = .changes(key: nil)
        default:
            guard let colon = s.firstIndex(of: ":") else { return nil }
            let key = s[..<colon]
            let value = String(s[s.index(after: colon)...])
            guard !value.isEmpty else { return nil }
            switch key {
            case "agent": self = .agent(handle: value.lowercased())
            case "settings":
                guard let section = SettingsSection(rawValue: value.lowercased()) else { return nil }
                self = .settingsSection(section)
            case "approvals":
                guard let section = ApprovalsSection(rawValue: value.lowercased()) else { return nil }
                self = .approvalsSection(section)
            case "item": self = .item(key: value.uppercased())
            case "release": self = .release(ref: value.uppercased())
            case "ask": self = .ask(id: value)
            case "channel": self = .channel(name: value.lowercased())
            case "dm": self = .dm(handle: value.lowercased())
            case "search": self = .search(value)
            case "kb": self = .kb(path: value)
            case "replay":
                guard let target = Self.replay(value) else { return nil }
                self = target
            case "preview": self = .preview(name: value.lowercased())
            case "artifact":
                guard let number = Artifact.parseRef(value) else { return nil }
                self = .artifact(number: number)
            case "ref":
                guard let split = PathBytes.splitAtFirstSlash(value) else { return nil }
                let companyId = split.head, canonical = split.tail
                guard !companyId.isEmpty, !canonical.isEmpty else { return nil }
                self = .ref(companyId: companyId, canonical: canonical)
            case "find": self = .find(value)
            case "changes": self = .changes(key: value.uppercased())
            case "vacancy": self = .sheet(.vacancy(managerHandle: value.lowercased()))
            case "fill-vacancy": self = .sheet(.fillVacancy(handle: EntityID(value.lowercased())))
            // Plan O Task O10: `replay-export:<KEY>` opens Export replay… for that item, `replay-export:week` for this week
            // (a key always has a number, so `week` is none).
            case "replay-export" where value.lowercased() == "week": self = .sheet(.replayExportWeek)
            case "replay-export": self = .sheet(.replayExport(itemKey: value.uppercased()))
            default: return nil
            }
        }
    }
}

extension SelectTarget {
    /// `@<handle>[/yyyy-MM-dd]` or `<KEY>`.
    static func replay(_ value: String) -> SelectTarget? {
        guard value.hasPrefix("@") else { return .replayItem(key: value.uppercased()) }
        let parts = PathBytes.components(value.dropFirst(), maxSplits: 1, omittingEmpty: false)
        guard let handle = parts.first, !handle.isEmpty else { return nil }
        guard parts.count == 2 else { return .replayAgent(handle: handle.lowercased(), day: nil) }
        // The day is checked as a calendar date (any zone will do for the form).
        guard Replay.dayInterval(parts[1], tz: TimeZone(identifier: "UTC")!) != nil else { return nil }
        return .replayAgent(handle: handle.lowercased(), day: parts[1])
    }
}

public struct LaunchOptions: Equatable, Sendable {
    public var smokeTest = false
    public var smokeHold: Double = 0
    public var smokeCloseWindow = false
    /// `--smoke-stop-engine-on-quit`: the smoke run's quit is Stop Engine and Quit (the menu item; ⌥ Quit), as a script cannot
    /// hold ⌥.
    public var smokeStopEngineOnQuit = false
    /// `--smoke-release=<path>`: the smoke hold ends as soon as this file exists (the script creates it once it has seen
    /// what it waits for); `smokeHold` is then only the upper bound.
    public var smokeRelease: String? // not drawn: a launch flag (a file path the smoke script watches)
    public var snapshotPath: String? // not drawn: a launch flag (where a snapshot is written)
    public var select: SelectTarget?
    /// Company name to select first (snapshots of the work screens use the seeded Initech).
    public var company: String? // not drawn: a launch flag (the company to select)
    /// `--map-demo`: install the synthetic map company.
    public var mapDemo = false
    /// `--map-demo-agents=<n>`, clamped to `OrgGenerator.range`.
    public var mapDemoAgents = 300
    /// `--map-bench=<seconds>`: run the map benchmark for that long. It implies `--map-demo` (the bench runs on the demo
    /// company's map window), so `--map-demo` need not be given with it.
    public var mapBench: Double?
    /// `--ui-snapshot-height=<points>`: the snapshot window's content height, clamped to 600...1600 (Plan O: the Results chart is
    /// drawn open only in a tall window).
    public var snapshotHeight = 800.0
    /// `--ui-text-dump <file>` (Plan G13): once the snapshot is taken (or the smoke hold ends), every string of the app's
    /// visible windows' accessibility trees (labels, values, titles, help and tooltips), the notices a recording poster was
    /// handed, and the pasteboard after Select All + Copy, one per line.
    public var textDump: URL?

    public init() {}

    public static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        while i < args.count {
            // `--smoke-hold=8` is the form the scripts use: a bare value argument ("8") makes AppKit treat the
            // launch as an open-file request, and SwiftUI then skips the main window.
            if let v = PathBytes.dropping(args[i], prefix: "--smoke-hold=").flatMap({ Double($0) }) {
                o.smokeHold = v
                i += 1
                continue
            }
            if args[i].hasPrefix("--map-demo-agents=") {
                if let n = PathBytes.dropping(args[i], prefix: "--map-demo-agents=").flatMap({ Int($0) }) {
                    o.mapDemoAgents = min(OrgGenerator.range.upperBound, max(OrgGenerator.range.lowerBound, n))
                }
                i += 1
                continue
            }
            if args[i].hasPrefix("--ui-snapshot-height=") {
                if let v = PathBytes.dropping(args[i], prefix: "--ui-snapshot-height=").flatMap({ Double($0) }), v.isFinite {
                    o.snapshotHeight = min(max(v, 600), 1600)
                }
                i += 1
                continue
            }
            if args[i].hasPrefix("--map-bench=") {
                if let v = PathBytes.dropping(args[i], prefix: "--map-bench=").flatMap({ Double($0) }), v.isFinite, v > 0 { o.mapBench = v }
                i += 1
                continue
            }
            if args[i].hasPrefix("--smoke-release=") {
                let path = PathBytes.dropping(args[i], prefix: "--smoke-release=") ?? ""
                if !path.isEmpty { o.smokeRelease = path }
                i += 1
                continue
            }
            switch args[i] {
            case "--smoke-test": o.smokeTest = true
            case "--smoke-close-window": o.smokeCloseWindow = true
            case "--smoke-stop-engine-on-quit": o.smokeStopEngineOnQuit = true
            case "--map-demo": o.mapDemo = true
            case "--smoke-hold":
                if i + 1 < args.count, let v = Double(args[i + 1]) { o.smokeHold = v; i += 1 }
            case "--ui-snapshot":
                if i + 1 < args.count { o.snapshotPath = args[i + 1]; i += 1 }
            case "--ui-text-dump":
                if i + 1 < args.count { o.textDump = URL(fileURLWithPath: args[i + 1]); i += 1 }
            case "--company":
                if i + 1 < args.count { o.company = args[i + 1]; i += 1 }
            case "--select":
                if i + 1 < args.count { o.select = SelectTarget(args[i + 1]); i += 1 }
            default: break
            }
            i += 1
        }
        return o
    }
}
