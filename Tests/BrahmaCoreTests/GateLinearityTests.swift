import Darwin
import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 2, finding 11: the gate's cost grows with the text, not with its square (an earlier pattern took 25 s on
/// 80 KB of `<`). Each input is read at one size and at eight times it: a linear gate takes about 8 times as long, a quadratic
/// one 64. Measured as this thread's CPU time, so other work on the machine does not count; the small size is the best of three.
@Suite(.scratch, .serialized) struct GateLinearityTests {
    static let inputs: [(name: String, unit: String)] = [
        ("angle", "<"), ("open tag", "<a "), ("marker start", "[redacted "), ("marker", "[redacted PAY_TOKEN] "), ("bracket", "["), ("slug", "kb:"),
        ("slug path", "kb:a/"), ("percent", "%"), ("percent escape", "%41"), ("split escape", "%7 3"), ("entity start", "&#"),
        ("entity zeros", "&#0"), ("entity", "&#115;"), ("amp", "&amp;"), ("backslash", "\\"), ("json", "\\u0041"), ("brace", "\\u{"),
        ("space", " "), ("newline", "\n"), ("dash", "-"), ("begin", "-----BEGIN "), ("pattern", "sk-"), ("akia", "AKIA"), ("quote", "\""),
        ("joiner", "\u{200D}"), ("accent", "e\u{301}"), ("slash", "/"), ("word", "a"), ("dot", "a."), ("equals", "key="), ("colon", "https://a:"),
        ("value", EncodedSecretGateTests.value + " "), ("value start", "Zq7RvK2mWp9XtB4"), ("encoded value", EncodedSecretGateTests.percentAll(EncodedSecretGateTests.value) + " "),
    ]

    static func cpu(_ body: () -> Void) -> Double {
        func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
        let start = now()
        body()
        return now() - start
    }

    static func check(_ what: String, small: Int = 6_000, _ run: (String) -> Void) {
        for slow in offenders(small: small, run) { Issue.record("\(what), \(slow)") }
    }

    static func offenders(_ only: [(name: String, unit: String)] = inputs, small: Int = 6_000, _ run: (String) -> Void) -> [String] {
        var out: [String] = []
        for (name, unit) in only {
            let a = String(repeating: unit, count: max(1, small / unit.utf8.count)), b = String(repeating: unit, count: max(1, small * 8 / unit.utf8.count))
            run(a)   // warm
            let one = (0..<3).map { _ in cpu { run(a) } }.min() ?? 0
            let eight = cpu { run(b) }
            // Under 30 ms nothing is told apart from noise.
            if eight >= max(0.03, one * 24) { out.append("\(name): \(one) s for \(small) bytes, \(eight) s for \(small * 8)") }
        }
        return out
    }

    /// The measure itself tells a quadratic scan from a linear one: the pattern `matchText` blanked its markers with until now.
    @Test func aQuadraticScanIsSeen() {
        let start = [(name: "marker start", unit: "[redacted ")]
        func blank(_ pattern: String) -> [String] {
            Self.offenders(start) { _ = $0.replacingOccurrences(of: pattern, with: " ", options: .regularExpression) }
        }
        #expect(!blank(#"\[redacted [^\]]*\]"#).isEmpty)
        #expect(blank(#"\[redacted [^\[\]]*\]"#).isEmpty)
    }

    @Test func displayGate() { let g = EncodedSecretGateTests.gate; Self.check("holdsSecret") { _ = g.holdsSecret($0) } }
    @Test func storedText() { let r = EncodedReaderPathTests.redactor(); Self.check("applyForReader") { _ = r.applyForReader($0) } }
    @Test func cutText() { let r = EncodedReaderPathTests.redactor(); Self.check("cutAtEnd") { _ = r.applyForReader($0, cutAtEnd: true) } }
    @Test func matchText() { let g = EncodedSecretGateTests.gate; Self.check("matchText") { _ = g.matchText($0) } }
    /// A text that holds a value takes the longer way: it is redacted and its markers blanked.
    @Test func matchTextHoldingAValue() {
        let g = EncodedSecretGateTests.gate
        Self.check("matchText with a value") { _ = g.matchText(EncodedSecretGateTests.value + " " + $0) }
    }
    @Test func redacted() { let g = EncodedSecretGateTests.gate; Self.check("redacted") { _ = g.redacted($0) } }
    @Test func textFindings() {
        let finder = EncodedValueFinder(knownValues: EncodedReaderPathTests.known)
        Self.check("readableFindings") { _ = SecretScan.readableFindings($0, knownValues: EncodedReaderPathTests.known, finder: finder) }
    }
    @Test func fileRedaction() {
        Self.check("ContentScan.redact") { _ = ContentScan.redact(text: $0, findings: [], knownValues: EncodedReaderPathTests.known) }
    }

    /// A value that its own marker spells: each place is looked up among the markers, not compared with every one.
    @Test func valuesInsideMarkers() throws {
        let r = EncodedReaderPathTests.redactor([("PAY_TOKEN", "PAY_TOKEN"), ("OTHER", "[redacted")])
        Self.check("applyForReader in markers") { _ = r.applyForReader($0) }
        let dir = try tempDir()
        Self.check("scrubFile in markers") { text in
            let file = dir.appending(path: "a.log")
            do { try Data(text.utf8).write(to: file); try r.scrubFile(file) } catch { Issue.record("\(error)") }
        }
    }

    /// The merge and push scan, over one long added line and over many short ones.
    @Test func mergeScan() {
        Self.check("merge scan") { text in
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let diff = "diff --git a/p.txt b/p.txt\n--- a/p.txt\n+++ b/p.txt\n@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+" + $0 }.joined(separator: "\n") + "\n"
            _ = SecretScan.findings(diff: diff, knownValues: EncodedReaderPathTests.known)
        }
        let lines: [(name: String, unit: String)] = [("value lines", EncodedSecretGateTests.value + "\n"), ("percent lines", "%41%42\n"), ("split lines", "%4\n"), ("markers", "[redacted PAY_TOKEN]\n")]
        for slow in Self.offenders(lines, { text in
            let diff = "diff --git a/p.txt b/p.txt\n--- a/p.txt\n+++ b/p.txt\n@@ -0,0 +1 @@\n+" + text.replacingOccurrences(of: "\n", with: "\n+") + "\n"
            _ = SecretScan.findings(diff: diff, knownValues: EncodedReaderPathTests.known + [("PAY_TOKEN", "PAY_TOKEN")])
        }) { Issue.record("merge scan, \(slow)") }
    }
}
