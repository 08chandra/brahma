import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// G10–G12a review minors: the draw-time gates of styled text see through the markers drawn before them, Markdown keeps no
/// link, the app-wide notices keep the engine's sentence under an unread gate, and an upper-cased value is still withheld.
@MainActor @Suite(.scratch) struct G12aMinorsTests {
    static let value = "QzK7p2Lm9Xw4" + "Rt8B"
    static var split: String { "QzK7p2Lm\u{200B}9Xw4Rt8B" }
    let gate = DisplayGate(knownValues: [("K", G12aMinorsTests.value)])

    /// Should-fix: `renderPrechecked` and the diff's highlighter mark hidden characters before the draw-time gate; a value split
    /// by U+200B (stored after the precheck) must still be caught through its marker.
    @Test func markedTextIsGatedAsWritten() throws {
        // Rendered (and marked) before the value was stored: the precheck saw no value.
        let rendered = SafeMarkdown.renderPrechecked("the key is \(Self.split)")
        #expect(String(rendered.characters).contains("\u{27E6}U+200B\u{27E7}"))
        #expect(gate.markdown(rendered).isWithheld)
        // A highlighter's spans carry the marker as their own run.
        let spans = InvisibleMarkers.mark("let k = \"\(Self.split)\"").spans
        #expect(gate.runs(spans.map(\.text)) == nil)
        #expect(gate.runs(["a\u{27E6}U+200B\u{27E7}b"]) != nil, "a marker alone holds nothing")
    }

    @Test func markdownIsGatedAcrossRunsEntitiesAndLinks() throws {
        // Multi-run: the value split across emphasis.
        let multi = SafeMarkdown.renderPrechecked("**QzK7p2Lm**9Xw4Rt8B")
        #expect(multi.runs.count > 1 && gate.markdown(multi).isWithheld)
        // An entity the renderer decodes.
        let entity = SafeMarkdown.renderPrechecked("QzK7p2Lm&#57;Xw4Rt8B")
        #expect(gate.markdown(entity).isWithheld)
        // A link's target holds the value; its text does not.
        var linked = AttributedString("docs")
        linked.link = URL(string: "https://example.com/\(Self.value)")
        #expect(gate.markdown(linked).isWithheld)
        // A clean link is drawn inert: no link, no image URL.
        var clean = AttributedString("docs")
        clean.link = URL(string: "https://example.com/readme")
        clean.imageURL = URL(string: "https://example.com/a.png")
        let drawn = gate.markdown(clean)
        #expect(!drawn.isWithheld && String(drawn.attributed.characters) == "docs")
        #expect(drawn.attributed.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
        // `styled` can't add one back.
        let restyled = drawn.styled { text, range, _ in text[range].link = URL(string: "https://example.com/\(Self.value)") }
        #expect(restyled.attributed.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    /// A secret cased before the gate (a field label, a cap label) is still a secret.
    @Test func anUpperCasedValueIsWithheld() {
        #expect(gate.line(("Paste " + Self.value).uppercased()).isWithheld)
        #expect(gate.line(Self.value.lowercased()).isWithheld)
    }

    /// Under an unread app-wide gate the startup notice, the error and the plan alert draw the engine's sentence.
    @Test func appWideNoticesKeepTheEngineSentenceWhenUnread() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: MemoryVault())
        let model = AppModel(store: store, paths: paths, secretVault: UnreadableVault())
        model.navDefaults = TestDefaults.make("g12a-minors-notices")
        await model.load()
        await model.selectCompany(company.id)
        await model.tick(forceSnapshot: true)
        #expect(model.appWideGate == .unread)
        model.setStartupNotice("keychain at /Users/acme/Library is locked")
        #expect(model.shownStartupNotice == EngineLabels.startupNoticeHidden)
        model.report("Search failed: \(Self.value)")
        #expect(model.shownError == EngineLabels.errorHidden)
        #expect(model.shownError?.isWithheld == false)
        let alert = PlanTierText.shownMismatch(PlanMismatch(reported: .max20x, configured: .pro))
        #expect(alert.text == PlanTierText.mismatch(reported: .max20x, configured: .pro) && !alert.isWithheld)
    }

    /// Nit-level wiring: the backlog form rekeys on the gate's token and the KB editor redrafts on it (source pins).
    @Test func editorsRebuildOnTheGateToken() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp/Views")
        let backlog = try String(contentsOf: views.appendingPathComponent("BacklogView.swift"), encoding: .utf8)
        // Final fix wave (MUST 2): the form re-gates on the gate's token, keeping edits (`FinalFixWaveGTests`).
        #expect(backlog.contains(".onChange(of: model.displayGate(for: item).fingerprint)") && backlog.contains("saveRefusal(opened:"))
        let kb = try String(contentsOf: views.appendingPathComponent("Handbook/KBEditSheet.swift"), encoding: .utf8)
        #expect(kb.contains(".onChange(of: handbook.gateToken)") && kb.contains("handbook.editorGate("))
    }
}
