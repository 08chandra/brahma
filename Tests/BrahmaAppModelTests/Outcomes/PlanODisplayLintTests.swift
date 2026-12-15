import Testing
import Foundation

/// Plan O (Global Constraints, spec §9 "The lint gate"): every file Plan O creates starts, and stays, at zero in every
/// `DisplayLint` rule, and has no entry in `display-lint-baseline.json`.
@Suite(.scratch) struct PlanODisplayLintTests {
    /// The folders and files Plan O creates in the app targets.
    static func isPlanOFile(_ path: String) -> Bool {
        path.hasPrefix("Sources/BrahmaApp/Views/Outcomes/") || path.hasPrefix("Sources/BrahmaAppModel/Outcomes/")
            || path == "Sources/BrahmaAppModel/Display/ShownRows+PlanO.swift"
    }

    @Test func planOFilesHaveNoBaseline() throws {
        let baseline = try DisplayLint.baseline()
        let listed = baseline.values.flatMap(\.keys).filter(Self.isPlanOFile)
        #expect(listed.isEmpty, "\(listed)")
    }

    @Test func planOFilesHaveNoHits() throws {
        let lines = try DisplayLint.scanLines()
        var hits: [String] = []
        for (rule, files) in lines {
            for (file, at) in files where Self.isPlanOFile(file) { hits.append("\(rule.rawValue): \(file) at \(at)") }
        }
        #expect(hits.isEmpty, Comment(rawValue: hits.joined(separator: "\n")))
    }
}
