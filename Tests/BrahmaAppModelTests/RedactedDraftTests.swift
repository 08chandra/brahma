import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G10 (spec §6.7): the redacted editor's text. A draft never holds a stored value; a value the redactor can't take
/// out gives no draft (the editor stays locked); every `[redacted …]` placeholder is found, an owner-typed one too.
@Suite(.scratch) struct RedactedDraftTests {
    typealias Rng = ShownTests.Rng

    @Test func draftNeverHoldsTheValue() {
        let seed = UInt64(ProcessInfo.processInfo.environment["BRAHMA_SEED"] ?? "") ?? UInt64.random(in: 1...UInt64.max)
        var rng = Rng(state: seed)
        var failures: [String] = []
        var drafts = 0
        for i in 0..<400 {
            let value = ShownTests.value(&rng)
            let tg = GlobalSearch.TextGate(knownValues: [("K", value)])
            let gate = DisplayGate(knownValues: [("K", value)])
            let raw = ShownTests.company(&rng) + " " + ShownTests.spelled(value, &rng) + " " + ShownTests.company(&rng)
            guard let draft = gate.redacted(raw) else { continue }
            drafts += 1
            if tg.holdsSecret(draft.text) || gate.holds(draft.text) || draft.text.contains(value) {
                failures.append("case \(i): \(raw.debugDescription) → \(draft.text.debugDescription)")
            }
            if draft.placeholders != RedactedDraft.remaining(in: draft.text) { failures.append("case \(i): placeholders") }
        }
        #expect(drafts > 0)
        #expect(failures.isEmpty, Comment(rawValue: "seed \(seed):\n" + failures.prefix(10).joined(separator: "\n")))
        // The plain spelling always redacts.
        let gate = DisplayGate(knownValues: [("STRIPE_TEST_KEY", "QzK7p2Lm9Xw4")])
        let draft = gate.redacted("key: QzK7p2Lm9Xw4 here")
        #expect(draft?.text == "key: [redacted stored secret STRIPE_TEST_KEY] here")
        #expect(draft?.placeholders == ["[redacted stored secret STRIPE_TEST_KEY]"])
        // Clean text: the draft is the text itself.
        #expect(gate.redacted("nothing here") == RedactedDraft(text: "nothing here", placeholders: []))
    }

    @Test func remainingFindsEveryPlaceholder() {
        let text = "a [redacted A] b [redacted B_2]\n[redacted owner typed this] [redacted] [not redacted X]"
        #expect(RedactedDraft.remaining(in: text) == ["[redacted A]", "[redacted B_2]", "[redacted owner typed this]"])
        #expect(RedactedDraft.remaining(in: "clean").isEmpty)
        #expect(RedactedDraft.refusal(["[redacted stored secret STRIPE_TEST_KEY]", "[redacted B]"])
            == "Remove or replace [redacted stored secret STRIPE_TEST_KEY], [redacted B] before saving: the stored value is never put back.")
    }

    @Test func unredactableSplitGivesNil() {
        let value = "QzK7p2Lm9Xw4"
        let gate = DisplayGate(knownValues: [("K", value)])
        // Split by U+200B: the gate sees it (skeleton), the redactor can't take it out.
        let split = value.map(String.init).joined(separator: "\u{200B}")
        #expect(gate.holds("x " + split))
        #expect(gate.redacted("x " + split) == nil)
        #expect(DisplayGate.unread.redacted("clean") == nil)
    }
}
