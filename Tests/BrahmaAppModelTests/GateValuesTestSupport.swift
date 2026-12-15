import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Ruling G-R (a): the app's render, card and sharing paths take the company's `DisplayGate` (which carries the values
/// opaquely), never raw values. These test-only conveniences build that gate from values, as `AppModel` reads it.
extension RefRenderContext {
    init(companyId: String, owner: OwnerPrincipal, knownValues: [(name: String, value: String)], paths: BrahmaPaths, archives: any ArchiveReader,
         timeZone: TimeZone, tempRoot: URL, handles: [String: String], now: Date, scratchPrefix: String = "open-tab") throws {
        try self.init(companyId: companyId, owner: owner, gate: DisplayGate(knownValues: knownValues), paths: paths, archives: archives,
                      timeZone: timeZone, tempRoot: tempRoot, handles: handles, now: now, scratchPrefix: scratchPrefix)
    }

    /// This context over a gate read from `values`.
    func with(knownValues values: [(name: String, value: String)]) throws -> RefRenderContext {
        try replacingGate(DisplayGate(knownValues: values))
    }
}

extension RefBodies {
    static func answerBody(message: Message, refs: [WorkRef], by: String, knownValues: [(name: String, value: String)],
                           title: String? = nil) -> RefBody {
        answerBody(message: message, refs: refs, by: by, gate: GlobalSearch.TextGate(knownValues: knownValues), title: title)
    }

    static func kbRevision(path: String, section: String?, revision: Int, store: Store, companyId: String,
                           knownValues: [(name: String, value: String)]) throws -> RefKBRevision? {
        try kbRevision(path: path, section: section, revision: revision, store: store, companyId: companyId,
                       gate: GlobalSearch.TextGate(knownValues: knownValues))
    }
}

extension SharingRows {
    static func make(events: [ActivityEvent], reads: [RefRead]?, handles: [String: String] = [:], timeZone: TimeZone = .current,
                     knownValues: [(name: String, value: String)]) -> [SharingRow] {
        make(events: events, reads: reads, handles: handles, timeZone: timeZone, gate: GlobalSearch.TextGate(knownValues: knownValues))
    }
}
