import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaAppModel

/// Final wave B6, item 18 (C7a completeness): the model data the ref views draw from — diff folds (the engine's wider context),
/// the SHARED / MENTIONED / READ BY footer, the Handbook revision picker, MergeRow chips on a diff, the steps' note strip and the
/// gated private cards for item, ask, release and run bodies. Every string checked here is a gated final string.
@MainActor @Suite(.scratch) struct FinalWaveB6Tests {
    static let gate = GlobalSearch.TextGate(knownValues: [])

    // MARK: Folds

    /// C7c C-1: a long unchanged run between two edits of one file is inside one hunk of the engine's CHANGES patch (context
    /// `ChangesLimits.contextLines`, wider than git's 3), so the unified rows fold it.
    @Test func changesPatchesCarryFoldableContext() async throws {
        let cw = try await ChangesWorld.make()
        let lines = (1...40).map { "line \($0)" }
        try cw.write("long.txt", lines.joined(separator: "\n") + "\n")
        try RefWorld.git(["add", "-A"], in: cw.wt)
        try RefWorld.git(["commit", "-q", "-m", "long"], in: cw.wt)
        var edited = lines
        edited[4] = "line 5 changed"
        edited[22] = "line 23 changed"
        try cw.write("long.txt", edited.joined(separator: "\n") + "\n")
        let snapshot = try cw.w.store.changesSnapshot(companyId: cw.w.company.id, key: cw.key, compare: .head, reader: .owner, knownValues: [],
                                                      now: cw.w.now)
        let diff = DiffModel.parse(patch: snapshot.patch, gate: Self.gate)
        let file = try #require(diff.files.firstIndex { $0.path == "long.txt" })
        #expect(diff.files[file].hunks.count == 1, "both edits in one hunk at the wider context")
        let folds = diff.collapsed(context: 3).filter { if case .fold(let f, _, _, _) = $0 { return f == file } else { return false } }
        #expect(!folds.isEmpty, "a fold row exists")
        // The engine's check still holds over the wider patch.
        #expect(ChangesTabModel.verify(diff, paths: snapshot.sectionPaths, hunks: snapshot.sectionHunks) == nil)
    }
}
