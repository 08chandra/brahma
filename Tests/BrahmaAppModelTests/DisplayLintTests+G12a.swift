import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G12a (Ruling G-R12): the `modifier` rule sees `Shown` arguments, and the G12a rules are zero over their whole scope.
extension DisplayLintTests {
    @Test func modifierSkipsShownArguments() {
        func hit(_ text: String) -> Bool { !DisplayLint.hits(.modifier, in: text).isEmpty }
        #expect(!hit(".help(shown: row.titleShown)"))
        #expect(!hit(".accessibilityLabel(\n  shown: card.label)"))
        #expect(!hit(".alert(Text(shown: title), isPresented: $on) {}"))
        #expect(!hit(".navigationTitle(shown: model.shownCompanyName)"))
        #expect(hit(".help(row.title)"), "a raw argument is still a hit")
        #expect(hit(".help(Text(verbatim: x))"))
        #expect(hit(".accessibilityLabel(Text(\"Close\"))"), "a literal goes in bare: `.accessibilityLabel(\"Close\")`")
        #expect(hit(".help(on ? \"a\" : \"b\")"), "a choice of literals is `shown:` with engine text")
    }

    /// Plan G12 (final fix wave, should-fix 6): every rule but `escape` is zero over its whole scope.
    @Test func everyRuleIsZero() throws {
        let counts = try DisplayLint.scanLines()
        for rule in DisplayLint.Rule.allCases where rule != .escape {
            #expect(counts[rule, default: [:]].isEmpty, "\(rule.rawValue): \(counts[rule, default: [:]])")
        }
    }

    /// Plan G12 (owner decision 8): the escapes are at most the cap, and each says why after a colon (`// engine-text: why`,
    /// `// not drawn: why`).
    @Test func escapesAreCappedAndExplained() throws {
        let lines = try DisplayLint.scanLines()[.escape] ?? [:]
        #expect(lines.values.reduce(0) { $0 + $1.count } <= DisplayLint.escapeCap)
        var unexplained: [String] = []
        for (path, numbers) in lines {
            let text = try String(contentsOf: DisplayLint.packageRoot.appending(path: path), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
            for n in numbers {
                let line = String(text[n - 1])
                if line.range(of: #"//\s*(?:engine-text|not drawn)\s*:\s*\S.{7,}"#, options: .regularExpression) == nil {
                    unexplained.append("\(path):\(n)")
                }
            }
        }
        #expect(unexplained.isEmpty, "\(unexplained)")
        func explained(_ s: String) -> Bool { s.range(of: #"//\s*(?:engine-text|not drawn)\s*:\s*\S.{7,}"#, options: .regularExpression) != nil }
        #expect(!explained("    public var gate: String // not drawn"))
        #expect(explained("    public var gate: String // not drawn: an opaque memo key"))
    }

    @Test func modifierRuleIsZero() throws {
        let counts = try DisplayLint.scan()
        #expect(counts[.modifier, default: [:]].isEmpty, "\(counts[.modifier, default: [:]])")
    }
}

extension ShownRowsTests {
    /// Plan G12a: engine sentences re-typed as `Shown` match the strings they replace.
    @Test func g12aEngineLabelsMatch() {
        for row in AccessModel.presetRows {
            #expect(row.shownTitle.text == row.title && row.shownDetail.text == row.detail && row.shownPresetCode.text == row.preset.rawValue)
        }
        var counts = StateCounts([])
        counts.running = 1; counts.ready = 2; counts.blocked = 3; counts.sleeping = 4
        #expect(counts.shownLine.text == counts.line)
    }
}

extension ShownRowsTests {
    @Test func foldTextsMatch() {
        for n in [1, 2, 40] {
            #expect(DiffRowItem.shownFoldText(n).text == DiffRowItem.foldText(n))
            #expect(DiffRowItem.shownExpandLabel(n).text == "Expand " + DiffRowItem.foldText(n))
        }
    }
}

extension ShownRowsTests {
    @Test func artifactScriptTextsMatch() {
        #expect(ArtifactScripts.shownEnableTitle.text == ArtifactScripts.enableTitle)
        #expect(ArtifactScripts.shownDisableTitle.text == ArtifactScripts.disableTitle)
        #expect(ArtifactScripts.shownWarning.text == ArtifactScripts.warning)
    }
}
