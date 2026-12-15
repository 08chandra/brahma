import Testing
import Foundation
@testable import BrahmaAppModel
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan G12b (ruling G-R11): a row's company text reaches a view as `CompanyText`, which shows nothing of itself and is drawn
/// only through a gate; the editors a card opens get the text redacted; the secret sheet's default name is withheld with it.
@MainActor @Suite(.scratch) struct G12bCompanyTextTests {
    static let value = "Zq7RvK2mWp9XtB4n"
    static let gate = DisplayGate(knownValues: [("PAY_TOKEN", value)])

    @Test func companyTextShowsNothingOfItself() {
        let text = CompanyText("holds " + Self.value)
        #expect(text.description == "CompanyText")
        #expect(Mirror(reflecting: text).children.isEmpty)
        var dumped = ""
        dump(text, to: &dumped)
        #expect(!dumped.contains(Self.value))
        #expect(!String(reflecting: text).contains(Self.value))
    }

    /// Composition happens before the gate: the whole is gated (a value split across the parts is still caught), and a case
    /// change is applied before the gate sees the text.
    @Test func composedTextIsGatedWhole() {
        let half = Self.value.index(Self.value.startIndex, offsetBy: 8)
        let first = CompanyText(String(Self.value[..<half])), second = CompanyText(String(Self.value[half...]))
        #expect(!Self.gate.line(first).isWithheld && !Self.gate.line(second).isWithheld)
        #expect(Self.gate.line("ref " + first + second + " end").isWithheld)
        #expect(Self.gate.line([first, second].joined(separator: "")).isWithheld)
        #expect(Self.gate.line("DENY " + CompanyText("A-12")).text == "DENY A-12")
        #expect(Self.gate.line(CompanyText("a-12").uppercased()).text == "A-12")
        #expect(DisplayGate.unread.line(CompanyText("A-12")).isWithheld)
    }

    /// Behaviour change: the human task's post editor opens the post redacted (a stored value is never put in the editor),
    /// and opens nothing while the values can't be read.
    @Test func postEditorOpensRedacted() throws {
        let task = HumanTask(template: nil, title: "Launch", steps: ["Post it"], links: [], fields: [],
                             postText: "We launched with \(Self.value) today")
        let ask = try LiveCardsTests.taskAsk(task)
        let card = try #require(HumanTaskCard.make(ask: ask, shownTitle: ask.title, handles: [:], itemKeys: [:]))
        let draft = try #require(card.postDraft(Self.gate))
        #expect(!draft.text.contains(Self.value) && draft.heldValue)
        #expect(draft.placeholders.count == 1)
        #expect(card.postDraft(.unread) == nil)
        let clean = try #require(card.postDraft(DisplayGate(knownValues: [])))
        #expect(clean.text == "We launched with \(Self.value) today" && !clean.heldValue)
    }

    /// Behaviour change: the secret sheet's default name comes through the gate (empty when it holds a value, or the values
    /// can't be read).
    @Test func secretNameHintIsGated() throws {
        let row = try FinalWaveB6Tests.inboxRow(LiveCardsTests.ask(.other, title: "secret STRIPE_KEY for INITE-2", payload: nil))
        #expect(row.secretNameHint(Self.gate) == "STRIPE_KEY")
        #expect(row.secretNameHint(.unread) == "")
        #expect(row.secretNameHint(DisplayGate(knownValues: [("K", "STRIPE_KEY")])) == "")
        let none = try FinalWaveB6Tests.inboxRow(LiveCardsTests.ask(.other, title: "a secret, please", payload: nil))
        #expect(none.secretNameHint(Self.gate) == "")
    }

    @Test func approveLabelIsEngineWords() throws {
        var row = try FinalWaveB6Tests.inboxRow(LiveCardsTests.ask(.other, payload: nil))
        #expect(row.shownApproveLabel == Shown.engine("Approve") && row.approveLabel == "Approve")
        row.mergesIntoMain = true
        #expect(row.shownApproveLabel == Shown.engine("Merge into main") && row.approveLabel == "Merge into main")
    }
}
