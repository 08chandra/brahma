import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix: the shared gate (`TextGate.holdsSecret`) reads a text's decoded forms (`EncodedText`): every-byte
/// percent escapes, HTML references (any number of leading zeros), `\u`/`\x` escapes, alone and chained; and the replay
/// scrub reads a line with its hidden characters removed.
@Suite(.scratch) struct EncodedSecretGateTests {
    static let value = "Zq7RvK2mWp9XtB4n"
    static let gate = GlobalSearch.TextGate(knownValues: [("PAY_TOKEN", value)])

    // MARK: Forms

    static func percentAll(_ s: String, lower: Bool = false) -> String {
        s.utf8.map { String(format: lower ? "%%%02x" : "%%%02X", $0) }.joined()
    }
    static func entityDec(_ s: String, zeros: Int = 0, semi: Bool = true) -> String {
        s.unicodeScalars.map { "&#" + String(repeating: "0", count: zeros) + "\($0.value)" + (semi ? ";" : "") }.joined()
    }
    static func entityHex(_ s: String, zeros: Int = 0) -> String {
        s.unicodeScalars.map { "&#x" + String(repeating: "0", count: zeros) + String($0.value, radix: 16, uppercase: true) + ";" }.joined()
    }
    static func jsonU(_ s: String) -> String { s.unicodeScalars.map { String(format: "\\u%04x", $0.value) }.joined() }
    static func backslashX(_ s: String) -> String { s.utf8.map { String(format: "\\x%02X", $0) }.joined() }

    /// Every single form of `v`, and chained forms of two and three encodings.
    static func forms(_ v: String) -> [(name: String, text: String)] {
        let single: [(String, String)] = [
            ("percent", percentAll(v)), ("percent-lower", percentAll(v, lower: true)), ("entity-dec", entityDec(v)),
            ("entity-dec-nosemi", entityDec(v, semi: false)), ("entity-hex", entityHex(v)),
            ("entity-dec-zeros", entityDec(v, zeros: 12)), ("entity-hex-zeros", entityHex(v, zeros: 9)),
            ("json-u", jsonU(v)), ("backslash-x", backslashX(v)),
            ("half-percent", String(v.prefix(8)) + percentAll(String(v.dropFirst(8)))),
        ]
        let chained: [(String, String)] = [
            ("percent(entity)", percentAll(entityDec(v))),
            ("entity(percent)", entityDec(percentAll(v))),
            ("json(percent)", jsonU(percentAll(v))),
            ("percent(json)", percentAll(jsonU(v))),
            ("entity-amp(entity)", entityDec(v).replacingOccurrences(of: "&", with: "&amp;")),
            ("percent(entity(json))", percentAll(entityDec(jsonU(v)))),
        ]
        return single + chained
    }

    // MARK: Decoder

    @Test func percentIsTolerantOfStrayPercent() {
        #expect(EncodedText.decodedOnce("50% done %73%6B and 100%") == "50% done sk and 100%")
        #expect(EncodedText.decodedOnce("%zz %4") == nil)
        #expect(EncodedText.decodedOnce("%") == nil)
    }

    @Test func referencesWithUnlimitedLeadingZerosAndNames() {
        #expect(EncodedText.decodedOnce("&#" + String(repeating: "0", count: 40) + "65;") == "A")
        #expect(EncodedText.decodedOnce("&#x" + String(repeating: "0", count: 40) + "41;") == "A")
        #expect(EncodedText.decodedOnce("&#65&#x42;&AMP;&lt;&colon;") == "AB&<:")
        // Out of range or a surrogate: kept as written.
        #expect(EncodedText.decodedOnce("&#1114112; &#xD800; &bogus;") == nil)
        #expect(EncodedText.decodedOnce("a & b") == nil)
    }

    @Test func backslashEscapesAndSurrogatePairs() {
        #expect(EncodedText.decodedOnce(#"\u0041\x42\n\"\\"#) == "AB\n\"\\")
        #expect(EncodedText.decodedOnce(#"\ud83d\ude00"#) == "\u{1F600}")
        #expect(EncodedText.decodedOnce(#"\uD83D!"#) == "\u{FFFD}!")
        #expect(EncodedText.decodedOnce(#"C:\Users\q"#) == nil)
    }

    @Test func bracedLongOctalAndPunctuationNames() {
        #expect(EncodedText.decodedOnce(#"\u{73}\u{1F600}\U00000073\163\60x"#) == "s\u{1F600}ss0x")
        #expect(EncodedText.decodedOnce(#"\u{}\u{D800}\u{1234567}\U0011FFFF\8"#) == nil)
        #expect(EncodedText.decodedOnce("&excl;&num;&dollar;&percnt;&lpar;&rpar;&ast;&semi;&quest;&commat;&lsqb;&bsol;&rsqb;&Hat;&grave;&lcub;&verbar;&rcub;")
                == "!#$%()*;?@[\\]^`{|}")
        // Every ASCII punctuation mark HTML names (all but `~`) is read, and no name is shorter than its character.
        for v in (0x21...0x7D).map({ Character(Unicode.Scalar($0)) }) where !v.isLetter && !v.isNumber {
            #expect(EncodedText.namedReferences.values.contains(String(v)), "\(v)")
        }
        for (name, text) in EncodedText.namedReferences { #expect(name.utf8.count + 1 >= text.utf8.count && name == name.lowercased(), "\(name)") }
    }

    /// White space asks for another decode only when it stands inside an escape.
    @Test func whiteSpaceInsideAnEscapeOnly() {
        for s in ["50% done", "100% of 5% x", "AT&T and R&D", "a & b; c", "C:\\Users and \\u x", "a%20b c", "&amp; b"] {
            #expect(!EncodedText.whiteSpaceSplitsEscape(s), "\(s)")
            #expect(GlobalSearch.TextGate.decodedForms(s) == EncodedText.decodedForms(s), "\(s)")
        }
        for s in ["%7 3", "%\n73", "&#11\n5;", "&#x7 3;", "&am\np;", "\\u00\n73", "\\x7 3", "\\1 63"] { #expect(EncodedText.whiteSpaceSplitsEscape(s), "\(s)") }
    }

    @Test func roundsAreBoundedAndChain() {
        let three = Self.percentAll(Self.entityDec(Self.jsonU("A")))
        #expect(EncodedText.decodedForms(three).last == "A")
        #expect(EncodedText.decodedForms(three).count == 3)
        // A fourth layer is past the bound.
        let four = Self.percentAll(three)
        #expect(EncodedText.decodedForms(four).count == EncodedText.maxRounds)
        #expect(EncodedText.decodedForms(four).last != "A")
        #expect(EncodedText.decodedForms("plain text").isEmpty)
    }

    /// No round's output is longer than its input, on every escape kind and on fuzzed text.
    @Test func noRoundGrows() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["%", "%4", "%41", "%E2", "%e2%82", "%FF", "&", "&#", "&#0", "&#x", "&#128512;", "&#x10FFFF", "&nbsp", "&zwj;",
                      "&lrm", "\\", "\\u", "\\ud800", "\\udc00", "\\uD83D\\uDE00", "\\x", "\\xff", "\\n", "\\u{", "\\u{73}", "\\u{1F600}", "\\U", "\\U0001F600", "\\1", "\\377", "\\777", "&excl", "&Tab;", "}", "a", "é", "€", "\u{1F600}"]
        for _ in 0..<3000 {
            let s = (0..<Int.random(in: 1...12, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
            var current = s
            for form in EncodedText.decodedForms(s) {
                #expect(form.utf8.count <= current.utf8.count, Comment(rawValue: s.debugDescription))
                current = form
            }
        }
    }

    /// Decoding is linear: the bytes the decoder looks at (`decodedOnce(_:work:)`, a count, not a time) grow with the text and
    /// no faster, on every kind of escape, on failed ones, and on the longest zero padding; and the number of forms is bounded.
    @Test func megabyteLineStaysLinear() {
        func work(_ s: String) -> Int {
            var work = 0
            for form in [s] + GlobalSearch.TextGate.decodedForms(s) { _ = EncodedText.decodedOnce(form, work: &work) }
            return work
        }
        let units = ["%41&#0000065;\\u0041&amp;% &#x", "&#x0000000", "&#", "&abcdefghijklmnopqrstuvwxyz", "\\u{00", "\\U0001F60", "\\17", "%2525%32",
                     "%7\u{200B}3 ", "&#11 5; "]
        for unit in units {
            func line(_ bytes: Int) -> String { String(repeating: unit, count: bytes / unit.utf8.count) }
            let small = line(1 << 16), large = line(1 << 18)
            let w1 = work(small), w4 = work(large)
            #expect(w1 <= 3 * (1 + 3 * EncodedText.maxRounds) * small.utf8.count, "\(unit): \(w1) for \(small.utf8.count) bytes")
            #expect(w4 <= 4 * w1 + 1000, "\(unit): \(w1) then \(w4)")
            let forms = GlobalSearch.TextGate.decodedForms(large)
            #expect(forms.count <= 3 * EncodedText.maxRounds && forms.allSatisfy { $0.utf8.count <= large.utf8.count }, "\(unit)")
        }
        // Zero padding: one reference with a megabyte of zeros is one forward pass.
        let zeros = "&#" + String(repeating: "0", count: 1 << 20) + "65;"
        var once = 0
        #expect(EncodedText.decodedOnce(zeros, work: &once) == "A")
        #expect(once < 2 * zeros.utf8.count)
    }

    // MARK: Shared gate

    @Test func everyFormAloneAndChainedIsWithheld() {
        for (name, text) in Self.forms(Self.value) {
            #expect(Self.gate.holdsSecret(text), "\(name)")
            #expect(Self.gate.holdsSecret("token=" + text + " ok"), "\(name) in a line")
            #expect(Self.gate.holdsSecretByScan(text), "\(name) (scan)")
        }
    }

    /// A value that itself holds an escape (`p%40ss` in a database address, a `\\n` in a password): written encoded, one
    /// round also decodes the value's own escape, so the decoded text is compared with the value decoded the same way.
    @Test func valuesHoldingEscapesAreWithheld() {
        for v in ["Zq7%40RvK2mWp9Xt", #"Zq7\nRvK2mWp9XtB"#, "Zq7&amp;RvK2mWp9X", "Zq7/%2FRvK2mWp9X"] {
            let gate = GlobalSearch.TextGate(knownValues: [("PAY_TOKEN", v)])
            for (name, text) in Self.forms(v) + [("mixed", Self.entityDec(String(v.prefix(3))) + String(v.dropFirst(3))),
                                                 ("json-slash", v.replacingOccurrences(of: "/", with: "\\/"))] {
                #expect(gate.holdsSecret("x " + text), "\(v) \(name)")
                #expect(gate.holdsSecretByScan("x " + text), "\(v) \(name) (scan)")
            }
        }
    }

    @Test func strayPercentLinesAreWithheld() {
        let p = Self.percentAll(Self.value)
        for line in ["50% done token=\(p)", "100% \(p) 20%", "%\(p)%", "% %4 %zz \(p)"] {
            #expect(Self.gate.holdsSecret(line), "\(line)")
        }
    }

    @Test func invisiblesInsideEscapes() {
        let p = Self.percentAll(Self.value)
        let split = String(p.prefix(4)) + "\u{200B}" + String(p.dropFirst(4))
        #expect(Self.gate.holdsSecret(split))
        let e = Self.entityDec(Self.value)
        #expect(Self.gate.holdsSecret(String(e.prefix(3)) + "\u{FE0F}" + String(e.dropFirst(3))))
    }

    /// Fix round 3: a form-encoded text: `+` for a space, other characters escaped or not.
    @Test func plusForASpace() {
        let gate = GlobalSearch.TextGate(knownValues: [("PASS", "correct horse battery"), ("SYM", "p@ss w0rd!x")])
        for t in ["correct+%68orse+battery", "q=%63orrect+horse+batter%79&x=1", "p@ss+w0rd%21x", "correct&#43;horse&plus;%62attery"] {
            #expect(gate.holdsSecret(t), "\(t)")
            #expect(gate.holdsSecretByScan(t), "\(t) (scan)")
        }
        #expect(!gate.holdsSecret("correct+%68orse+stable"))
    }

    /// Fix round 4: a decoded form as it would be drawn (NFKC, white space collapsed), for values whose slug is too short to
    /// be looked for.
    @Test func decodedTextIsReadAsDrawn() {
        for v in ["a!b@c#d$e%", "x1 [2] \"3\" 4", "!@#$ ^&*() 9"] {
            let gate = GlobalSearch.TextGate(knownValues: [("SYM", v)])
            let wide = String(String.UnicodeScalarView(v.unicodeScalars.map { $0 == " " ? "\u{3000}" : Unicode.Scalar($0.value + 0xFEE0)! }))
            let spaced = v.replacingOccurrences(of: " ", with: " \n\t ")
            for t in [wide, spaced] {
                #expect(gate.holdsSecret("k " + Self.percentAll(t)), "\(v): \(t)")
                #expect(gate.holdsSecret("k " + Self.entityDec(Self.percentAll(t))), "\(v): \(t) chained")
            }
        }
    }

    /// Fix round 5: an invisible character one round decodes, inside an escape of the next.
    @Test func invisiblesProducedBetweenRounds() {
        func split(_ invisible: String, in escaped: String) -> String {   // one after the second character of every escape
            escaped.split(separator: "%").map { "%" + $0.prefix(1) + invisible + $0.dropFirst() }.joined()
        }
        let p = Self.percentAll(Self.value)
        for invisible in ["&#8203;", "&shy;", "&zwj;", #"\u200b"#, #"\u{2060}"#, "&#xFE0F;", "%E2%80%8B", "&#8203;&#32;"] {
            #expect(Self.gate.holdsSecret(split(invisible, in: p)), "\(invisible)")
            #expect(Self.gate.holdsSecretByScan(split(invisible, in: p)), "\(invisible) (scan)")
        }
        #expect(Self.gate.holdsSecret(split("&#8203;", in: Self.percentAll(Self.jsonU(Self.value)))))
        // The value's own spaces stay: only hidden characters are taken out.
        let gate = GlobalSearch.TextGate(knownValues: [("PASS", "a!b #1 %^ c")])
        #expect(gate.holdsSecret("a!b #1 %2\u{200B}5^ %6&#8203;3"))
    }

    @Test func bracedLongAndOctalFormsAreWithheld() {
        let scalars = Self.value.unicodeScalars
        let forms = [scalars.map { "\\u{" + String($0.value, radix: 16) + "}" }.joined(), scalars.map { String(format: "\\U%08X", $0.value) }.joined(),
                     scalars.map { "\\" + String($0.value, radix: 8) }.joined()]
        for form in forms + forms.map({ Self.percentAll($0) }) { #expect(Self.gate.holdsSecret("x " + form), "\(form)") }
        let gate = GlobalSearch.TextGate(knownValues: [("SYM", "a!b@c#d$e%f(g)")])
        #expect(gate.holdsSecret("a&excl;b&commat;c&num;d&dollar;e&percnt;f&lpar;g&rpar;"))
    }

    @Test func ordinaryTextIsNotWithheld() {
        for line in ["50% done", "100%", "a &amp; b &lt;c&gt;", "AT&T", "C:\\Users\\ann\\x", "%20 and %2F", "&#65;&#66;",
                     "\\u0041 \\n", "rate 5%/day", "a%%b", Self.percentAll("hello world, nothing here")] {
            #expect(!Self.gate.holdsSecret(line), "\(line)")
        }
    }

    // MARK: Replay export

    static func scrub(_ raw: String, ctx: ScrubContext? = nil) -> (String, ScrubCounts) {
        var counts = ScrubCounts()
        let ctx = ctx ?? ScrubContext(gate: gate, dataHome: "/Users/ann/Library/Application Support/Brahma",
                                      workspaces: ["/Users/ann/Brahma"], home: "/Users/ann", ownerNames: ["Ann Smith"], keepHosts: [])
        return (ReplayScrub.line(raw, tainted: false, ctx: ctx, counts: &counts), counts)
    }

    @Test func replayExportWithholdsEveryForm() {
        for (name, text) in Self.forms(Self.value) {
            let (out, c) = Self.scrub("ran with " + text)
            #expect(out == ReplayScrub.withheldText && c.withheld == 1, "\(name)")
        }
        #expect(Self.scrub("50% done token=" + Self.percentAll(Self.value)).0 == ReplayScrub.withheldText)
        #expect(Self.scrub("50% done, &amp; then 100%").0 == "50% done, &amp; then 100%")
        // The final check of the written bytes reads the decoded forms too.
        let html = Data("<p>\(Self.entityDec(Self.value, zeros: 9))</p>".utf8)
        guard case .failure = ReplayExport.finalCheck(html, gate: Self.gate) else {
            Issue.record("the final check passed an encoded value"); return
        }
        guard case .success = ReplayExport.finalCheck(Data("<p>50% &amp; 100%</p>".utf8), gate: Self.gate) else {
            Issue.record("the final check refused ordinary text"); return
        }
    }

    @Test func invisiblesInsideEmailsIPsAndNames() {
        #expect(Self.scrub("mail ann\u{200B}smith@b.com today").0 == "mail <email> today")
        #expect(Self.scrub("host 10.0.\u{200B}0.1 up").0 == "host <ip> up")
        #expect(Self.scrub("by Ann\u{2060} Smith").0 == "by owner")
        #expect(Self.scrub("at /Users/a\u{200B}nn/x").0 == "at ~/x")
        // Scrubbed as written already: the hidden character left over is marked, not dropped.
        #expect(Self.scrub("at /Users/ann/\u{200B}x").0 == "at ~/\u{27E6}U+200B\u{27E7}x")
        let (_, c) = Self.scrub("10.0.\u{200B}0.1")
        #expect(c.ips == 1 && c.hidden == 1)
        // Nothing to scrub: the hidden character is marked in place.
        #expect(Self.scrub("evil\u{202E}txt").0 == "evil\u{27E6}U+202E\u{27E7}txt")
    }

    /// Fix round 8: a scrub hit elsewhere on the line does not drop the line's hidden characters without a mark; only a line
    /// whose data the characters hid loses them.
    @Test func hiddenCharactersStayMarkedBesideAScrub() {
        let rlo = "\u{27E6}U+202E\u{27E7}", zwsp = "\u{27E6}U+200B\u{27E7}"
        #expect(Self.scrub("mail ann@b.com about evil\u{202E}txt").0 == "mail <email> about evil\(rlo)txt")
        #expect(Self.scrub("at /Users/ann/x \u{202E}cod.exe 10.0.0.1").0 == "at ~/x \(rlo)cod.exe <ip>")
        let (_, c) = Self.scrub("mail ann@b.com about evil\u{202E}txt")
        #expect(c.emails == 1 && c.hidden == 1)
        // One hidden character hides an address, another does not: the line is the one without them, and nothing comes back.
        #expect(Self.scrub("a\u{200B}nn@b.com evil\u{202E}txt ann@c.com").0 == "<email> eviltxt <email>")
        // Joined to other text without its hidden character, an address the scrub as written took out would come back.
        #expect(Self.scrub("9\u{200B}10.0.0.1").0 == "9\(zwsp)<ip>")
        #expect(Self.scrub("9\u{200B}10.0.0.1 and 10.0.\u{200B}0.2").0 == ReplayScrub.withheldText)
        // Whatever the line, what is written without its marks is the scrub of the line without its hidden characters, or
        // (when that one scrubs nothing) of the line as written, or the line is withheld.
        let pieces = ["ann@b.com", "10.0.0.1", "\u{200B}", "\u{202E}", " ", "Ann", "Smith", "/Users/ann/x", ".", "10.0", "@b.com", "ann", "-", "host.com"]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let raw = (0..<8).map { _ in pieces.randomElement(using: &rng)! }.joined()
            let clean = raw.replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{202E}", with: "")
            let (line, counts) = Self.scrub(raw), (seen, seenCounts) = Self.scrub(clean)
            if line == ReplayScrub.withheldText { #expect(counts.withheld == 1); continue }
            let out = line.replacingOccurrences(of: rlo, with: "").replacingOccurrences(of: zwsp, with: "")
            #expect(out == seen || seenCounts == ScrubCounts(), Comment(rawValue: raw.debugDescription))
        }
    }

    // MARK: git user.name

    @Test func gitConfigOneLineSectionAndIncludes() throws {
        #expect(ScrubContext.gitConfigUserNames("[user] name = Ann Inline\n") == ["Ann Inline"])
        #expect(ScrubContext.gitConfigUserNames("[user]name=\"Q Ann\"\n") == ["Q Ann"])
        let home = try tempDir()
        try FileManager.default.createDirectory(at: home.appending(path: "conf"), withIntermediateDirectories: true)
        func write(_ rel: String, _ text: String) throws { try Data(text.utf8).write(to: home.appending(path: rel)) }
        try write(".gitconfig", "[include]\n\tpath = ~/conf/one\n[includeIf \"gitdir:~/w/\"]\n\tpath = conf/cond\n")
        try write("conf/one", "[include] path = two\n")
        try write("conf/two", "[user]\n\tname = Two Deep\n[include]\n\tpath = three\n")
        try write("conf/three", "[include]\n\tpath = four\n[user]\n\tname = Three Deep\n")
        try write("conf/four", "[user]\n\tname = Too Deep\n")
        try write("conf/cond", "[user] name = Cond Ann\n")
        // A link is not followed.
        try write("conf/real", "[user]\n\tname = Linked Ann\n")
        try FileManager.default.createSymbolicLink(at: home.appending(path: "conf/link"), withDestinationURL: home.appending(path: "conf/real"))
        try write(".config-unused", "")
        let gitconfig = home.appending(path: ".gitconfig")
        try Data(("[include]\n\tpath = ~/conf/one\n[includeIf \"gitdir:~/w/\"]\n\tpath = conf/cond\n[include]\n\tpath = conf/link\n"
                  + "[include]\n\tpath = .gitconfig\n").utf8).write(to: gitconfig)
        let names = ScrubContext.gitUserNames(home: home.path, workspaces: [])
        #expect(names.contains("Two Deep") && names.contains("Three Deep") && names.contains("Cond Ann"), "\(names)")
        #expect(!names.contains("Too Deep") && !names.contains("Linked Ann"), "\(names)")
    }

    /// Fix round 7: one export reads a bounded number of config files, and a config full of includes never keeps another
    /// root's names out.
    @Test func gitIncludesAreCapped() throws {
        let home = try tempDir(), workspace = try tempDir()
        func write(_ root: URL, _ rel: String, _ text: String) throws {
            let url = root.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write(home, ".gitconfig", "[user] name = Root Ann\n" + (0..<100).map { "[include] path = conf/\($0)\n" }.joined())
        for i in 0..<100 { try write(home, "conf/\(i)", "[user] name = Included \(i)\n") }
        try write(workspace, ".git/config", "[user] name = Work Ann\n")
        let names = ScrubContext.gitUserNames(home: home.path, workspaces: [workspace.path])
        #expect(names.contains("Root Ann") && names.contains("Work Ann") && names.contains("Included 0"), "\(names)")
        #expect(names.count <= 32 && names.count > 20, "\(names.count)")
    }
}
