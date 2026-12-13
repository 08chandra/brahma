import Foundation
import BrahmaCore

/// The owner's add-vacancy sheet. `validate` mirrors `Store.addVacancy`'s checks so the sheet can say what is wrong before
/// writing; the Store checks again. There is no fallback pack: a company whose pack is not installed cannot add seats.
public struct VacancyForm: Equatable, Sendable {
    public var role = ""
    /// The manager's raw handle (a lookup key); nil: under the Board. G12b: internal; the sheet binds `manager`.
    var managerHandle: String?
    public var team = ""
    public var note = ""

    /// The same rule `Store.addVacancy` (and 3a's `joinOrgChannels`) apply to a team name.
    static let teamPattern = "^[a-z0-9][a-z0-9_-]{0,63}$"

    public init(role: String = "", managerHandle: String? = nil, team: String = "", note: String = "") {
        self.role = role; self.managerHandle = managerHandle; self.team = team; self.note = note
    }

    /// G12b: the picked manager, as the sheet's picker binds it (the handle's typed key; nil is the Board).
    public var manager: EntityID? {
        get { managerHandle.map(EntityID.init) }
        set { managerHandle = newValue?.raw }
    }

    /// G12b: the picker's choices: the living agents by handle, each `@handle` cleaned and gated, keyed by the handle.
    public static func managerChoices(agents: [Agent], gate: DisplayGate) -> [ShownChoice] {
        agents.filter { $0.state != .killed }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            .map { ShownChoice(id: EntityID($0.name), shown: gate.line("@" + MapText.clean($0.name, max: 40))) }
    }

    /// G12b: "Pick a manager who is with the company" when the picked manager is not a living agent of `agents`.
    public func managerProblem(agents: [Agent]) -> String? {
        guard let managerHandle, !agents.contains(where: { $0.state != .killed && $0.name == managerHandle }) else { return nil }
        return "Pick a manager who is with the company"
    }

    public func validate(pack: IndustryPack?, packId: String) -> String? {
        guard let pack else { return "company pack \(packId) is not installed" }
        let role = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !role.isEmpty else { return "Pick a role" }
        guard pack.role(role) != nil else { return "unknown role \(role)" }
        let team = team.trimmingCharacters(in: .whitespacesAndNewlines)
        if !team.isEmpty, team.range(of: Self.teamPattern, options: .regularExpression) == nil {
            return "Team names are lowercase letters, digits, - and _"
        }
        // Counted before redaction, as the Store counts it.
        if note.count > Store.vacancyNoteLimit { return "Notes are at most \(Store.vacancyNoteLimit) characters" }
        return nil
    }
}
