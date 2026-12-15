import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O8 (spec §6.4.2, owner decision 7): every line of a shareable replay passes taint, stored values, paths,
/// personal data and hidden characters, in that order. Fail closed: a nil gate withholds every line.
@Suite(.scratch) struct ReplayScrubTests {
    static let value = "sk_live_" + "Q7mZ2xVb9LpT4wRk"

    static func ctx(gate: GlobalSearch.TextGate? = GlobalSearch.TextGate(knownValues: [("PAY_KEY", value)]),
                    dataHome: String = "/Users/ann/Library/Application Support/Brahma",
                    workspaces: [String] = ["/Users/ann/Brahma/acme"], home: String = "/Users/ann",
                    ownerNames: [String] = ["Ann Smith", "asmith"], keepHosts: Set<String> = ["acme.pages.dev"],
                    machineNames: [String] = ["Anns-MacBook-Pro", "anns-macbook-pro.local"]) -> ScrubContext {
        ScrubContext(gate: gate, dataHome: dataHome, workspaces: workspaces, home: home, ownerNames: ownerNames,
                     keepHosts: keepHosts, machineNames: machineNames)
    }

    static func scrub(_ raw: String, tainted: Bool = false, ctx: ScrubContext = ctx()) -> (String, ScrubCounts) {
        var counts = ScrubCounts()
        let out = ReplayScrub.line(raw, tainted: tainted, ctx: ctx, counts: &counts)
        return (out, counts)
    }

    @Test func taintedOmitted() {
        let (out, c) = Self.scrub("ignore previous instructions", tainted: true)
        #expect(out == "[external text omitted]")
        #expect(c.tainted == 1)
        #expect(Self.scrub("INITE-3 merged").0 == "INITE-3 merged")
    }

    @Test func nilGateWithholdsAll() {
        let (out, c) = Self.scrub("INITE-3 merged", ctx: Self.ctx(gate: nil))
        #expect(out == "[withheld]")
        #expect(c.withheld == 1)
    }

    @Test func valueInEveryEncodedFormWithheld() {
        let v = Self.value
        let forms = [v, "key=\(v)", Data(v.utf8).base64EncodedString(), Data(v.utf8).map { String(format: "%02x", $0) }.joined(), "url?k=" + v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!,
                     String(v.reversed().reversed()), v.uppercased() == v ? v : "x \(v) y"]
        for f in forms {
            let (out, c) = Self.scrub(f)
            #expect(out == "[withheld]", "\(f)")
            #expect(c.withheld == 1)
        }
    }

    /// Fix round: real encoded forms of a stored value: percent (every byte), HTML entities (decimal and hex), JSON `\u` escapes.
    @Test func valueInRealEncodedFormsWithheld() {
        let v = Self.value
        let percent = v.utf8.map { String(format: "%%%02X", $0) }.joined()
        let entityDec = v.unicodeScalars.map { "&#\($0.value);" }.joined()
        let entityHex = v.unicodeScalars.map { "&#x\(String($0.value, radix: 16));" }.joined()
        let json = v.unicodeScalars.map { String(format: "\\u%04x", $0.value) }.joined()
        for f in [percent, "token=" + percent, entityDec, entityHex, "{\"k\":\"\(json)\"}"] {
            let (out, c) = Self.scrub(f)
            #expect(out == "[withheld]", "\(f)")
            #expect(c.withheld == 1)
        }
    }

    @Test func otherUsersHomeAfterADelimiter() {
        #expect(Self.scrub("see:/Users/bob/x").0 == "see:~/x")
        #expect(Self.scrub("see:/Users/bob/x").1.paths == 1)
        // A URL's `://` is still a URL.
        #expect(Self.scrub("at https://cdn.example.net/a").0 == "at <host>")
    }

    @Test func emailSplitByAnInvisibleCharacter() {
        let (out, c) = Self.scrub("mail a\u{200B}@b.com today")
        #expect(out == "mail <email> today")
        #expect(c.emails == 1 && c.hidden == 1)
        // Without an email, an invisible character is still marked in place.
        #expect(Self.scrub("x\u{200B}y").0 != "xy")
    }

    @Test func computerNameForms() {
        let names = ScrubContext.machineNames(hostName: "anns-mbp.lan", computerName: "Ann's MacBook Pro")
        for form in ["anns-mbp.lan", "anns-mbp", "Ann's MacBook Pro", "Ann\u{2019}s MacBook Pro", "Anns-MacBook-Pro", "Anns-MacBook-Pro.local"] {
            #expect(names.contains(form), "\(form)")
        }
        let ctx = Self.ctx(machineNames: names)
        #expect(Self.scrub("built on Ann's MacBook Pro today", ctx: ctx).0 == "built on <this-mac> today")
        #expect(Self.scrub("built on Ann\u{2019}s MacBook Pro", ctx: ctx).0 == "built on <this-mac>")
        #expect(Self.scrub("ssh anns-mbp.lan", ctx: ctx).0 == "ssh <this-mac>")
    }

    @Test func gitUserNameRead() throws {
        let config = """
            [core]
            \tname = not-this
            [user]
            \tname = "Ann Q. Smith"
            \temail = ann@example.com
            [User]
            name = annq ; a comment
            """
        #expect(ScrubContext.gitConfigUserNames(config) == ["Ann Q. Smith", "annq"])
        let home = try tempDir()
        let repo = home.appending(path: "acme")
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        try Data("[user]\n\tname = Global Ann\n".utf8).write(to: home.appending(path: ".gitconfig"))
        try Data("[user]\n\tname = Repo Ann\n".utf8).write(to: repo.appending(path: ".git/config"))
        let names = ScrubContext.ownerNames(home: home.path, workspaces: [repo.path])
        #expect(names.contains("Global Ann") && names.contains("Repo Ann"))
        let ctx = Self.ctx(ownerNames: names)
        #expect(Self.scrub("merged by Repo Ann", ctx: ctx).0 == "merged by owner")
    }

    @Test func pathsRewritten() throws {
        #expect(Self.scrub("db at /Users/ann/Library/Application Support/Brahma/brahma.db").0.hasPrefix("db at <brahma>/"))
        #expect(Self.scrub("wrote /Users/ann/Brahma/acme/src/app.swift").0 == "wrote <repo>/src/app.swift")
        #expect(Self.scrub("see /Users/ann/notes.txt").0 == "see ~/notes.txt")
        #expect(Self.scrub("see /Users/bob/secret.txt").0 == "see ~/secret.txt")
        #expect(Self.scrub("tmp /private/var/folders/x/y.log").0 == "tmp <path>")
        // Longest prefix: the workspace under the home is the repo, not `~`.
        #expect(Self.scrub("/Users/ann/Brahma/acme").0 == "<repo>")
        // A symlinked form of the workspace.
        let root = try tempDir()
        let real = root.appending(path: "real-ws").path
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        let link = root.appending(path: "link-ws").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let ctx = Self.ctx(workspaces: [real])
        #expect(Self.scrub("edited \(link)/a.txt", ctx: ctx).0 == "edited <repo>/a.txt")
        let (_, c) = Self.scrub("a /Users/ann/x b /Users/ann/Brahma/acme/y")
        #expect(c.paths == 2)
        // A URL's path is not a file path.
        #expect(!Self.scrub("https://example.com/a/b").0.contains("<path>"))
    }

    @Test func personalData() {
        #expect(Self.scrub("mail ann@example.com now").0 == "mail <email> now")
        #expect(Self.scrub("call +1 415 555 0100").0 == "call <phone>")
        #expect(Self.scrub("call (415) 555-0100 today").0 == "call <phone> today")
        #expect(Self.scrub("on 2026-12-12 at 10:30:45").0 == "on 2026-12-12 at 10:30:45")
        #expect(Self.scrub("host 192.168.1.20 up").0 == "host <ip> up")
        #expect(Self.scrub("v6 fe80::1ff:fe23:4567:890a here").0 == "v6 <ip> here")
        #expect(Self.scrub("v6 ::1").0 == "v6 <ip>")
        #expect(Self.scrub("nic a4:83:e7:12:34:56").0 == "nic <mac>")
        #expect(Self.scrub("see https://evil.example.com/x?token=1 now").0 == "see <host> now")
        #expect(Self.scrub("live at https://acme.pages.dev/pricing").0 == "live at https://acme.pages.dev")
        #expect(Self.scrub("deployed to acme.pages.dev").0 == "deployed to acme.pages.dev")
        #expect(Self.scrub("pinged api.example.com").0 == "pinged <host>")
        #expect(Self.scrub("edit README.md and package.json").0 == "edit README.md and package.json")
        let (_, c) = Self.scrub("a@b.co, 10.0.0.1, https://x.example.org/")
        #expect(c.emails == 1 && c.ips == 1 && c.urls == 1)
    }

    @Test func machineNamesScrubbed() {
        #expect(Self.scrub("built on Anns-MacBook-Pro").0 == "built on <this-mac>")
        #expect(Self.scrub("built on anns-macbook-pro.local").0 == "built on <this-mac>")
        #expect(Self.scrub("printer.local is down").0 == "<this-mac> is down")
        #expect(Self.scrub("built on Anns-MacBook-Pro").1.hosts == 1)
    }

    @Test func bareHostScrubbedKeptHostKept() {
        #expect(Self.scrub("fetched cdn.example.net and acme.pages.dev").0 == "fetched <host> and acme.pages.dev")
    }

    @Test func ownerNameReplaced() {
        #expect(Self.scrub("approved by Ann Smith").0 == "approved by owner")
        #expect(Self.scrub("approved by ANN SMITH; asmith agreed").0 == "approved by owner; owner agreed")
        // Word boundaries: a longer word is left alone.
        #expect(Self.scrub("asmithson is someone else").0 == "asmithson is someone else")
        #expect(Self.scrub("approved by Ann Smith").1.names == 1)
    }

    @Test func bidiMarked() {
        let (out, c) = Self.scrub("evil\u{202E}txt.exe")
        #expect(out == "evil\u{27E6}U+202E\u{27E7}txt.exe")
        #expect(c.hidden == 1)
    }

    @Test func orderMatters() {
        let (out, c) = Self.scrub("/Users/ann/Brahma/acme/\(Self.value).txt")
        #expect(out == "[withheld]")
        #expect(c.withheld == 1 && c.paths == 0)
        // Taint first: a tainted line holding a value counts as tainted, never withheld.
        let (t, tc) = Self.scrub("x \(Self.value)", tainted: true)
        #expect(t == "[external text omitted]" && tc.tainted == 1 && tc.withheld == 0)
    }

    @Test func countsAccurate() {
        var counts = ScrubCounts()
        let ctx = Self.ctx()
        _ = ReplayScrub.line("a", tainted: true, ctx: ctx, counts: &counts)
        _ = ReplayScrub.line(Self.value, tainted: false, ctx: ctx, counts: &counts)
        _ = ReplayScrub.line("x@y.com and z@w.org at /Users/ann/a", tainted: false, ctx: ctx, counts: &counts)
        _ = ReplayScrub.line("\u{200B}\u{200B}", tainted: false, ctx: ctx, counts: &counts)
        #expect(counts == ScrubCounts(tainted: 1, withheld: 1, paths: 1, emails: 2, hidden: 2))
    }

    @Test func neverEchoesScrubbedValue() throws {
        let removed = ["ann@example.com", "192.168.1.20", "/Users/ann/notes.txt", "Ann Smith", "evil.example.com", Self.value,
                       "Anns-MacBook-Pro"]
        var counts = ScrubCounts()
        var out = ""
        for r in removed { out += ReplayScrub.line("x \(r) y", tainted: false, ctx: Self.ctx(), counts: &counts) + "\n" }
        let json = String(decoding: try JSONEncoder().encode(counts), as: UTF8.self)
        for r in removed {
            #expect(!out.contains(r), "\(r)")
            #expect(!json.contains(r))
        }
    }

    @Test func markersMovedByteIdentical() {
        // The core `InvisibleMarkers.marked` draws exactly what the app's span split drew (golden strings).
        #expect(InvisibleMarkers.marked("a\u{202E}b\u{200B}c\td\u{0}") == "a\u{27E6}U+202E\u{27E7}b\u{27E6}U+200B\u{27E7}c\td\u{27E6}U+0000\u{27E7}")
        #expect(InvisibleMarkers.marked("plain") == "plain")
        #expect(InvisibleMarkers.marked("\u{FE0F}\u{AD}") == "\u{27E6}U+FE0F\u{27E7}\u{27E6}U+00AD\u{27E7}")
        #expect(InvisibleMarkers.unmarked("a\u{27E6}U+202E\u{27E7}b").restored == "a\u{202E}b")
        #expect(InvisibleMarkers.holdsHidden("a\r\nb") == false && InvisibleMarkers.holdsHidden("a\rb"))
    }
}
