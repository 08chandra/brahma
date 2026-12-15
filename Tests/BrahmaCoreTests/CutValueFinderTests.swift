import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// What is left of a stored value at a cut (`CutValueFinder`), and what is left alone.
@Suite(.scratch, .serialized) struct CutValueFinderTests {
    private static func run(_ value: String, _ text: String, isPiece: Bool = false) -> String {
        CutValueFinder(knownValues: [("KEY", value)]).replacing(text, isPiece: isPiece) { "<\($0)>" }
    }
    static let webhook = "https://hooks.example.com/services/T0192/B7731/q8Zr51LmPx"
    static let database = "postgres://admin:hunter2-9931@db.internal.example/production"
    static let stripe = "sk_live_" + "51Hx9QqLmZ8RtVb2"

    /// Ordinary text that shares a value's generic start, or one word of it, holds no value.
    @Test(arguments: [
        (webhook, "Opens https://… in a browser"), (webhook, "Opens https://hooks.example.com/… in a browser"),
        (webhook, "see https://hooks.example.com/services/… for the format"), (stripe, "keys start with sk_live_… and are secret"),
        (database, "uses postgres://… here"), (database, "postgres…"), (database, "the …production database"),
        ("authentication-99817263", "the authentication… page"), ("quokka-marmalade-7741", "a quokka-… and more"),
    ]) func genericTextIsLeftAlone(_ value: String, _ text: String) {
        #expect(Self.run(value, text) == text)
    }
    @Test func aSnippetStartingWithACommonWordIsLeftAlone() {
        #expect(Self.run(Self.database, "postgres", isPiece: true) == "postgres")
        #expect(Self.run(Self.database, "postgres is the database we run in production", isPiece: true) == "postgres is the database we run in production")
        #expect(Self.run("my-production-key-8821", "production", isPiece: true) == "production")
    }

    @Test func whatOnlyTheValueHoldsIsReplaced() {
        #expect(Self.run(Self.webhook, "post to https://hooks.example.com/services/T0192/B77… now") == "post to <KEY>… now")
        #expect(Self.run(Self.stripe, "key sk_live_51Hx9QqLmZ… end") == "key <KEY>… end")
        #expect(Self.run(Self.database, "url postgres://admin:hunter2-99… end") == "url <KEY>… end")
        #expect(Self.run(Self.stripe, "a …QqLmZ8RtVb2 b") == "a …<KEY> b")
        #expect(Self.run(Self.stripe, "Hx9QqLmZ8Rt", isPiece: true) == "<KEY>")
        #expect(Self.run("quokka-marmalade-7741", "a quokka-marmalade… b") == "a <KEY>… b")
        #expect(Self.run("quokka_marmalade_7741", "a quokka\\_marmalade\\_7… b") == "a <KEY>… b", "through markdown's escapes")
        #expect(Self.run("first-half\nsecond-77", "x first-half secon… y") == "x <KEY>… y")
        #expect(Self.run("abababababab12345678", "abababababababab…") == "abababababababab…", "letters alone in one case are one word")
        #expect(Self.run("a1a1a1a1a1a1zz99", "xa1a1a1a1a1a1a1a1…") == "xa1a1<KEY>…", "the longest start a repeating text ends with")
    }

    @Test func textWithoutACutIsUntouched() {
        #expect(Self.run(Self.stripe, "sk_live_51Hx9QqLmZ") == "sk_live_51Hx9QqLmZ")
        #expect(Self.run(Self.stripe, "cafe\u{301} … \u{200D}…") == "cafe\u{301} … \u{200D}…")
    }

    /// Eight times the value's length, or eight times the cuts, takes about eight times as long (a quadratic one takes 64).
    @Test func costIsLinear() {
        func cost(_ value: String, _ text: String) -> Double {
            let finder = CutValueFinder(knownValues: [("KEY", value)])
            return (0..<3).map { _ in GateLinearityTests.cpu { _ = finder.replacing(text, isPiece: true) { $0 } } }.min()!
        }
        for (name, unit) in [("repeating", "a1"), ("almost", "a1a1a1a1a1b2"), ("mixed", "k9Zq-")] {
            func value(_ n: Int) -> String { String(repeating: unit, count: n / unit.count) + "END" }
            func text(_ n: Int, _ cuts: Int) -> String { String(repeating: String(repeating: unit, count: n / unit.count) + "x…", count: cuts) }
            let small = cost(value(4_000), text(4_000, 4)), long = cost(value(32_000), text(32_000, 4))
            #expect(long < small * 24 + 0.002, "\(name): value \(small) -> \(long)")
            let few = cost(value(1_000), text(1_000, 8)), many = cost(value(1_000), text(1_000, 64))
            #expect(many < few * 24 + 0.002, "\(name): cuts \(few) -> \(many)")
        }
    }
}

/// How long a held gate is kept.
@Suite(.scratch) struct HeldRetryTests {
    @Test func aHeldResultIsRetriedAfterAWhileAndAGoodOneKept() {
        var cache = HeldRetry<String>(), reads = 0
        func get(_ version: String, _ now: TimeInterval, held: Bool) -> String {
            cache.get(version: version, now: now) { reads += 1; return (held ? "held" : "open", held) }
        }
        #expect(get("1", 100, held: true) == "held")
        for t in stride(from: 100.0, to: 105, by: 0.5) { #expect(get("1", t, held: false) == "held") }
        #expect(reads == 1, "one vault read in the interval")
        #expect(get("1", 105, held: false) == "open" && reads == 2)
        #expect(get("1", 900, held: true) == "open" && reads == 2, "kept while the version stands")
        #expect(get("2", 900.1, held: true) == "held" && reads == 3)
        #expect(get("3", 900.2, held: false) == "open" && reads == 4, "a new version is read at once")
    }
}
