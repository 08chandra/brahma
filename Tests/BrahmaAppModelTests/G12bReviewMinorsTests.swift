import Testing
import Foundation
@testable import BrahmaAppModel
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// G12b review minors: ruling G-R13 at draw time, `EntityID` reflection, inert alternate descriptions, and the send and
/// show-bar errors under an unread gate.
@MainActor @Suite(.scratch) struct G12bReviewMinorsTests {
    static let value = "Zq7RvK2mWp9XtB4n"

    /// Ruling G-R13: a value split by U+FE0F or U+034F (default-ignorable, not `Cf`) is caught by `holdsSecret` and withheld
    /// when drawn; drawn text marks the character.
    @Test func defaultIgnorableSplitValueIsWithheld() {
        let gate = DisplayGate(knownValues: [("PAY_TOKEN", Self.value)])
        for split in ["\u{FE0F}", "\u{034F}", "\u{FE00}", "\u{115F}", "\u{3164}", "\u{180B}", "\u{E0100}"] {
            let mid = Self.value.index(Self.value.startIndex, offsetBy: 8)
            let text = "token " + Self.value[..<mid] + split + Self.value[mid...] + " here"
            #expect(gate.textGate?.holdsSecret(text) == true, Comment(rawValue: split.unicodeScalars.first!.debugDescription))
            #expect(gate.line(text).isWithheld, Comment(rawValue: split.unicodeScalars.first!.debugDescription))
            #expect(gate.show(text).isWithheld, Comment(rawValue: split.unicodeScalars.first!.debugDescription))
            #expect(InvisibleMarkers.isHidden(split.unicodeScalars.first!))
        }
        #expect(InvisibleMarkers.marked("a\u{FE0F}b") == "a\u{27E6}U+FE0F\u{27E7}b")
        #expect(!gate.line("an ordinary line").isWithheld)
    }

    @Test func entityIDReflectsNothing() {
        let id = EntityID("secret-raw-id")
        #expect(Mirror(reflecting: id).children.isEmpty)
        var dumped = ""
        dump(id, to: &dumped)
        #expect(!dumped.contains("secret-raw-id"))
        #expect(!String(reflecting: id).contains("secret-raw-id"))
    }

    @Test func inertDropsAlternateDescription() {
        var text = AttributedString("picture")
        text.alternateDescription = "alt words"
        text.imageURL = URL(string: "https://example.com/x.png")
        let inert = ShownMarkdown.inert(text)
        #expect(inert.runs.allSatisfy { $0.alternateDescription == nil && $0.imageURL == nil && $0.link == nil })
    }

    @Test func sendAndShowBarErrorsDrawTheEngineSentenceWhenUnread() throws {
        let w = try ChatModelTests().world()
        let chat = ChatModel(store: w.store, companyId: w.acme.id, target: .channel(id: w.general.id))
        chat.sendError = "Couldn't send: disk full"
        #expect(chat.shownSendError(.unread) == EngineLabels.errorHidden)
        #expect(chat.shownSendError(DisplayGate(knownValues: [])).map(\.text) == "Couldn't send: disk full")

        let bar = ShowBarModel(backend: ShowBarModelTests.canned([:]))
        bar.error = "Couldn't show: no such ref"
        #expect(bar.shownError(.unread) == EngineLabels.errorHidden)
        #expect(bar.shownError(DisplayGate(knownValues: [])).map(\.text) == "Couldn't show: no such ref")
    }
}
