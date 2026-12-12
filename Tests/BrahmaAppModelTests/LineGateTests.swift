import Testing
import Foundation
@testable import BrahmaCore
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
}
