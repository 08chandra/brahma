import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G12a: the styled-text primitives the views draw through instead of `Text(verbatim:)`: a `Shown` cut into pieces
/// (markers and line breaks styled on their own), rendered Markdown gated on its characters, and a line of styled runs
/// gated whole.
@Suite(.scratch) struct ShownPiecesTests {
    static let value = "QzK7p2Lm9Xw4" + "Rt8B"
    let gate = DisplayGate(knownValues: [("K", ShownPiecesTests.value)])

    @Test func piecesAreStretchesOfTheGatedText() {
        let shown = gate.show("a\u{202E}b\nc")
        let pieces = shown.pieces
        #expect(pieces.map(\.kind) == [.plain, .marker, .plain, .lineBreak, .plain])
        #expect(pieces.map(\.shown.text).joined() == shown.text)
        #expect(pieces[1].shown.text == "\u{27E6}U+202E\u{27E7}")
        #expect(pieces.allSatisfy { !$0.shown.isWithheld })
        let withheld = gate.show("key \(Self.value)")
        #expect(withheld.pieces == [ShownPiece(shown: withheld, kind: .plain)])
        // A bracket that is not a marker stays plain text.
        #expect(gate.show("\u{27E6}not one").pieces.map(\.kind) == [.plain])
    }

    @Test func markdownIsGatedOnItsCharacters() throws {
        let clean = AttributedString("# Notes\nplain words")
        #expect(gate.markdown(clean) == gate.markdown(clean))
        #expect(!gate.markdown(clean).isWithheld && gate.markdown(clean).attributed == clean)
        let holding = gate.markdown(AttributedString("the key is \(Self.value)"))
        #expect(holding.isWithheld && String(holding.attributed.characters) == RefBodies.withheldText)
        #expect(DisplayGate.unread.markdown(clean).isWithheld, "values unread: withheld")
        // A view's styling never changes the characters.
        let styled = gate.markdown(clean).styled { text, range, _ in text[range].inlinePresentationIntent = .stronglyEmphasized }
        #expect(String(styled.attributed.characters) == String(clean.characters))
        let changed = gate.markdown(clean).styled { text, _, _ in text = AttributedString("other") }
        #expect(changed == gate.markdown(clean), "a transform that changes the characters is dropped")
    }

    @Test func engineTitlesMatchTheCoreTitles() {
        for s in MergeStrategy.allCases { #expect(s.shownTitle.text == s.title) }
        #expect(PreviewBodies.openAPIUnreadable.text == "the OpenAPI file couldn't be read")
    }

    @Test func runsAreGatedAsOneLine() throws {
        // A value split across highlighter tokens is still caught: the line is gated whole.
        #expect(gate.runs(["let k = \"", "QzK7p2", "Lm9Xw4Rt8B", "\""]) == nil)
        let runs = try #require(gate.runs(["let ", "x", " = 1"]))
        #expect(runs.map(\.text) == ["let ", "x", " = 1"])
        #expect(DisplayGate.unread.runs(["x"]) == nil)
        #expect(try #require(gate.runs(["a\u{200B}b"])).first?.text == "a\u{27E6}U+200B\u{27E7}b", "hidden characters marked")
    }
}
