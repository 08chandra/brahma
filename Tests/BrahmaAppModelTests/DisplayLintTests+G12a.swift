import Testing
import Foundation
@testable import BrahmaCore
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
