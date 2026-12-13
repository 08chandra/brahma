import Foundation
import BrahmaCore

/// The owner's new-item and edit-item form. Nothing here can set `inReview`, `done` or a check result.
public struct ItemForm: Equatable, Sendable {
    public var type: String = WorkItemType.task.rawValue
    public var title = ""
    public var description = ""
    public var acceptanceCriteria = ""
    /// The shell command the engine runs to judge the work; empty for none.
    public var checkCommand = ""
    public var checkTimeoutSeconds = 600
    /// One glob per line.
    public var touchPaths = ""
    public var priority = 2
    public var tier: EffortTier = .m
    public var intensity: WorkIntensity = .auto
    /// Assignee handle, without "@".
    public var assignee = ""
    public var reviewer = ""
    /// Parent item key such as "ACME-3".
    public var parentKey = ""
    public var startReady = false

    public static let priorities = Array(0...4)
    /// The store's limits, repeated so the form can refuse before writing.
    static let maxTitle = 200
    static let maxDescription = 20_000
    static let maxCriteria = 10_000

    /// Plan G10 (spec §6.7): the free-text fields the editor opens redacted.
    public enum Field: String, CaseIterable, Hashable, Sendable {
        case title, description, acceptanceCriteria, checkCommand, touchPaths
    }

    /// Plan G10: fields that held a stored value the redactor couldn't take out: shown withheld, read-only, and never written
    /// back (`AppModel.updateItem` leaves them as stored).
    public internal(set) var lockedFields: Set<Field> = []
    /// Fix round 1 (minor): fields that opened redacted (they held a stored value): always written as changed, so a
    /// placeholder left in one blocks the save even untouched.
    public internal(set) var redactedFields: Set<Field> = []

    public init() {}

    /// Plan G10 (D6): the edit form through the company's gate. A clean field opens as stored; a field holding a stored value
    /// opens redacted (`[redacted NAME]`); a field the redactor can't clean is withheld (`RefBodies.withheldText`) and locked.
    /// Nil when the values can't be read: no editor opens.
    public init?(item: WorkItem, handles: [String: String], parentKey: String = "", gate: DisplayGate) {
        guard gate.isRead else { return nil }
        self.init(item: item, handles: handles, parentKey: parentKey)
        for field in Field.allCases {
            let raw = self[field]
            guard gate.holds(raw) else { continue }
            if let draft = gate.redacted(raw) {
                self[field] = draft.text
                redactedFields.insert(field)
            } else {
                self[field] = RefBodies.withheldText
                lockedFields.insert(field)
            }
        }
    }

    /// One free-text field, by name.
    subscript(field: Field) -> String {
        get {
            switch field {
            case .title: title
            case .description: description
            case .acceptanceCriteria: acceptanceCriteria
            case .checkCommand: checkCommand
            case .touchPaths: touchPaths
            }
        }
        set {
            switch field {
            case .title: title = newValue
            case .description: description = newValue
            case .acceptanceCriteria: acceptanceCriteria = newValue
            case .checkCommand: checkCommand = newValue
            case .touchPaths: touchPaths = newValue
            }
        }
    }

    /// Plan G10: the `[redacted …]` placeholders left in the fields a save would write, in field order. Fix round 1 (minor):
    /// as `AppModel.updateItem` checks: a field that opened redacted, or one changed from `opened` (the form as the editor
    /// opened it); an untouched clean field (an engine-written placeholder in it) is left as stored.
    func placeholdersLeft(opened: ItemForm?) -> [String] {
        Field.allCases.filter { !lockedFields.contains($0) && (redactedFields.contains($0) || self[$0] != opened?[$0]) }
            .flatMap { RedactedDraft.remaining(in: self[$0]) }
    }

    /// Plan G10: why Save is disabled (a placeholder is left in a changed field), gated; nil when none is left.
    public func saveRefusal(opened: ItemForm?, gate: DisplayGate) -> Shown? {
        let left = placeholdersLeft(opened: opened)
        return left.isEmpty ? nil : gate.line(RedactedDraft.refusal(left), max: 400)
    }

    /// Fix round 1 (MUST 2): the refusal for changed fields that hold a stored value at save time (names the fields only).
    static func holdsValueRefusal(_ fields: [Field]) -> String {
        "Not saved: " + fields.map(\.rawValue).joined(separator: ", ")
            + " holds one of your stored values (or they can't be read). Remove it and save again."
    }

    /// The raw form (internal: the app opens the gated one; tests and the new-item path use this).
    init(item: WorkItem, handles: [String: String], parentKey: String = "") {
        type = item.type.rawValue; title = item.title; description = item.description
        acceptanceCriteria = item.acceptanceCriteria
        checkCommand = item.checkSpec?.command ?? ""; checkTimeoutSeconds = item.checkSpec?.timeoutSeconds ?? 600
        touchPaths = item.touchPaths.joined(separator: "\n")
        priority = item.priority; tier = item.tier; intensity = item.intensity
        assignee = item.ownerId.flatMap { handles[$0] } ?? ""
        reviewer = item.reviewerId.flatMap { handles[$0] } ?? ""
        self.parentKey = parentKey
        startReady = item.status == .ready
    }

    public var trimmedTitle: String {
        title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var touchPathList: [String] {
        touchPaths.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var checkSpec: CheckSpec? {
        let c = checkCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.isEmpty ? nil : CheckSpec(command: c, timeoutSeconds: checkTimeoutSeconds, paths: [])
    }

    static func handle(_ raw: String) -> String? {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("@") { h.removeFirst() }
        return h.isEmpty ? nil : h.lowercased()
    }

    /// The first thing wrong with the form, or nil.
    public func validate(knownHandles: Set<String> = []) -> String? {
        if trimmedTitle.isEmpty { return "Title is required" }
        if trimmedTitle.count > Self.maxTitle { return "Title is longer than \(Self.maxTitle) characters" }
        if type.trimmingCharacters(in: .whitespaces).isEmpty { return "Type is required" }
        if !Self.priorities.contains(priority) { return "Priority must be between P0 (most urgent) and P4" }
        if description.count > Self.maxDescription { return "Description is longer than \(Self.maxDescription) characters" }
        if acceptanceCriteria.count > Self.maxCriteria {
            return "Acceptance criteria are longer than \(Self.maxCriteria) characters"
        }
        if !checkCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if checkCommand.count > CheckSpec.maxCommandLength {
                return "The check command is longer than \(CheckSpec.maxCommandLength) characters"
            }
            if !(1...3600).contains(checkTimeoutSeconds) { return "The check timeout must be between 1 and 3600 seconds" }
        }
        if let a = Self.handle(assignee), !knownHandles.isEmpty, !knownHandles.contains(a) { return "@\(a) isn't in this company" }
        if let r = Self.handle(reviewer), !knownHandles.isEmpty, !knownHandles.contains(r) { return "@\(r) isn't in this company" }
        if let a = Self.handle(assignee), a == Self.handle(reviewer) { return "The assignee can't also review the item" }
        for p in touchPathList {
            if p.hasPrefix("/") { return "Path \(p) must be relative to the repository" }
            if p.split(separator: "/").contains("..") { return "Path \(p) must not contain .." }
        }
        return nil
    }
}

