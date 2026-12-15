import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G3 (spec §6.6.1): log and terminal tails gated line by line; a value split across lines withholds the whole tail.
@Suite(.scratch) struct LineGateTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    @Test func cleanTailIsUnchangedButMarked() {
        let r = LineGate.gate(["GET / 200", "rtl \u{202E}here"], gate: Self.gate)
        #expect(!r.withheldWhole && r.lines.map(\.text) == ["GET / 200", "rtl ⟦U+202E⟧here"])
        #expect(!r.lines.contains { $0.isWithheld })
    }

    @Test func oneLineHoldingAValueIsWithheld() {
        let r = LineGate.gate(["start", "token=\(Self.value)", "done"], gate: Self.gate)
        #expect(!r.withheldWhole)
        #expect(r.lines == [Self.gate.show("start"), .withheldLine, Self.gate.show("done")])
    }

    @Test func splitAcrossLinesWithholdsTail() {
        let r = LineGate.gate(["one", "two", "key abcdef", "123456 end", "five"], gate: Self.gate)
        #expect(r.withheldWhole && r.lines.isEmpty)
        #expect(LineGate.lines(["key abcdef", "123456 end"], gate: Self.gate) == [.withheld])
        #expect(!r.lines.contains { $0.text.contains(Self.value) })
    }

    @Test func pemBlockWithholdsTail() {
        let pem = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA7\nabcdefXYZ\n-----END RSA PRIVATE KEY-----"
        let gate = DisplayGate(knownValues: [("PEM", pem)])
        let r = LineGate.gate(["booting"] + pem.components(separatedBy: "\n") + ["ready"], gate: gate)
        #expect(r.withheldWhole)
    }

    @Test func ansiCannotHideAValue() {
        let interleaved = "abc\u{1B}[31mdef\u{1B}[0m123\u{1B}[1m456"
        let r = LineGate.gate(["ok", interleaved], gate: Self.gate, ansi: true)
        #expect(r.withheldWhole || r.lines[1] == .withheldLine)
        // What the parser would draw from every kept line holds no value.
        for line in r.lines where !line.isWithheld {
            #expect(!AnsiText.parse(line.text).flatMap { $0 }.map(\.text).joined().contains(Self.value))
        }
        // A `\r` overwrite cannot assemble one either.
        let overwrite = "zzzzzz123456\rabcdef"
        let o = LineGate.gate([overwrite], gate: Self.gate, ansi: true)
        for line in o.lines where !line.isWithheld {
            #expect(!AnsiText.parse(line.text).flatMap { $0 }.map(\.text).joined().contains(Self.value))
        }
        // ANSI colors on a clean line are kept for the parser (no marker for ESC).
        let colored = LineGate.gate(["\u{1B}[32mok\u{1B}[0m"], gate: Self.gate, ansi: true)
        #expect(colored.lines.map(\.text) == ["\u{1B}[32mok\u{1B}[0m"])
    }

    @Test func nilGateWithholdsWhole() {
        #expect(LineGate.gate(["a"], gate: .unread).withheldWhole)
        #expect(LineGate.lines(["a"], gate: .unread) == [.withheld])
        #expect(LineGate.lines([], gate: .unread).isEmpty, "an empty tail has nothing to withhold")
    }

    @Test func longTailIsScannedThroughTheStreamGate() {
        let filler = (0..<4000).map { "line \($0) " + String(repeating: "x", count: 20) }
        let r = LineGate.gate(filler + ["key \(Self.value)"], gate: Self.gate)
        #expect(filler.joined(separator: "\n").utf8.count > LineGate.wholeLimit)
        #expect(!r.withheldWhole && r.lines.last == .withheldLine)
    }

    // MARK: G fix round 1 (M1): a piece of a multi-line value on a tail whose whole text holds none

    /// A stored PEM key: a header, body lines of 64 characters, a footer.
    static let pemBody = (0..<6).map { i in String((0..<64).map { j in Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")[(i * 7 + j * 13) % 64] }) }
    static let pem = (["-----BEGIN RSA PRIVATE KEY-----"] + pemBody + ["-----END RSA PRIVATE KEY-----"]).joined(separator: "\n")
    static let pemGate = DisplayGate(knownValues: [("PEM", pem)])

    static func drawn(_ lines: [Shown]) -> String { lines.filter { !$0.isWithheld }.map(\.text).joined(separator: "\n") }

    /// The BEGIN line has scrolled out of the window: the body lines left are drawn by no clean path.
    @Test func midPEMTailIsWithheld() {
        let tail = Array(Self.pemBody.suffix(3)) + ["-----END RSA PRIVATE KEY-----", "ready"]
        // Re-review minor 1: the window holds no whole value, but its lines are in the stored-value gate itself now.
        #expect(Self.pemGate.textGate?.holdsSecret(tail.joined(separator: "\n")) == true)
        let shown = LineGate.lines(tail, gate: Self.pemGate)
        for line in Self.pemBody.suffix(3) { #expect(!Self.drawn(shown).contains(line)) }
        #expect(Self.drawn(shown).contains("ready") || LineGate.isWithheldWhole(shown))
    }

    /// A multi-line value that is no PEM key, each of its lines logged with a timestamp prefix.
    @Test func prefixedMultiLineValueIsWithheld() {
        let value = "client_id=svc-7781-analytics\nclient_secret=Zq81mVv0pLx3T7rr"
        let gate = DisplayGate(knownValues: [("CRED", value)])
        let tail = ["10:00:01 starting", "10:00:02 client_id=svc-7781-analytics", "10:00:02 client_secret=Zq81mVv0pLx3T7rr", "10:00:03 ok"]
        let shown = LineGate.lines(tail, gate: gate)
        #expect(!Self.drawn(shown).contains("Zq81mVv0pLx3T7rr"))
        #expect(!Self.drawn(shown).contains("svc-7781-analytics"))
    }

    /// The key's body logged re-wrapped at 76 characters (BEGIN out of the window): no line equals a stored line.
    @Test func rewrappedBodyIsWithheld() {
        let compact = Self.pemBody.joined()
        var rewrapped: [String] = []
        var i = compact.startIndex
        while i < compact.endIndex {
            let j = compact.index(i, offsetBy: 76, limitedBy: compact.endIndex) ?? compact.endIndex
            rewrapped.append(String(compact[i..<j]))
            i = j
        }
        let tail = ["booting"] + rewrapped.dropFirst() + ["ready"]
        let shown = LineGate.lines(Array(tail), gate: Self.pemGate)
        for line in rewrapped.dropFirst() where line.count >= 32 { #expect(!Self.drawn(shown).contains(line), Comment(rawValue: line)) }
        // The same text with a prefix on each line.
        let prefixed = rewrapped.map { "[app] " + $0 }
        let p = LineGate.lines(prefixed, gate: Self.pemGate)
        for line in rewrapped where line.count >= 32 { #expect(!Self.drawn(p).contains(line), Comment(rawValue: line)) }
    }

    /// The other multi-line drawing paths: a text body scanned through `StreamGate`, and `show`/`line`.
    @Test func otherPathsSeeValueParts() {
        let mid = Self.pemBody.suffix(3).joined(separator: "\n")
        #expect(StreamGate.holds("header\n" + mid + "\nfooter", gate: Self.pemGate))
        #expect(Self.pemGate.show("notes\n" + mid).isWithheld)
        #expect(Self.pemGate.line(Self.pemBody[2]).isWithheld)
        #expect(Self.pemGate.holds(Self.pemBody[2]))
        #expect(!Self.pemGate.show("an ordinary note").isWithheld)
    }
}
