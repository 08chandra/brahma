import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round: the paths that redact without the shared gate (`Store.redact`, `Redactor`, `ContentScan.redact`)
/// withhold a line that still holds a stored value in an encoded form, wherever the text reaches an agent, a client, the owner,
/// a file or an export; text holding none is unchanged, byte for byte; and what the engine parses itself stays whole.
@Suite(.scratch) struct EncodedReaderPathTests {
    static let value = EncodedSecretGateTests.value
    static let known = [(name: "PAY_TOKEN", value: value)]
    static var forms: [(name: String, text: String)] {
        EncodedSecretGateTests.forms(value) + [("base64", Data(value.utf8).base64EncodedString()), ("hex", value.utf8.map { String(format: "%02x", $0) }.joined())]
    }
    static let plain = "50% done &amp; a%20b \\u0041 C:\\new \"x\"\r\n\n\tcaf\u{e9} \u{1F468}\u{200D}\u{1F469} [redacted OLD] sk-"

    static func redactor(_ values: [(name: String, value: String)] = known) -> Redactor {
        let r = Redactor()
        r.update(values, version: "1")
        return r
    }

    /// `text` holds the value neither as written nor decoded.
    static func clean(_ text: String) -> Bool { !EncodedSecretGateTests.gate.holdsSecret(text) }

    // MARK: Behaviour on the paths (no new API)

    @Test func storedTextIsWithheldByLine() throws {
        let w = try HandbookTests.W()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        for (name, text) in Self.forms {
            let out = try w.store.redact("before\nkey " + text + "\nafter 50%")
            #expect(Self.clean(out) && out.hasPrefix("before\n") && out.hasSuffix("\nafter 50%"), "\(name): \(out)")
            let shown = try #require(w.store.redactedForDisplay("one line " + text))
            #expect(Self.clean(shown), "\(name)")
        }
        #expect(try w.store.redact(Self.plain) == Self.plain)
    }

    /// A page stored before the value was written encoded could be seen: `kb_read` and the owner's read withhold its line.
    @Test func handbookReadsWithholdTheLine() throws {
        let w = try HandbookTests.W()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        try w.write(nil, "Company/Keys", "# Keys\npublic words\nSLOT\nlast words")
        for (name, text) in Self.forms {
            try w.store.writer.write { db in
                let body = "# Keys\npublic words\nkey \(text)\nlast words"
                try db.execute(sql: "UPDATE kbPage SET body = ? WHERE path = 'Company/Keys'", arguments: [body])
                try db.execute(sql: "UPDATE kbRevision SET body = ? WHERE pageId = (SELECT id FROM kbPage WHERE path = 'Company/Keys')", arguments: [body])
            }
            let mcp = w.call(w.eng1, "kb_read", ["path": .string("Company/Keys")])
            #expect(mcp.ok && Self.clean(mcp.text) && mcp.text.contains("public words") && mcp.text.contains("last words"), "\(name): \(mcp.text)")
            let view = try #require(try w.read(nil, "Company/Keys"))
            #expect(Self.clean(view.text) && view.text.contains("last words") && !view.text.contains("SLOT"), "\(name)")
        }
    }

    @Test func memoryToolsWithhold() throws {
        let w = try HandbookTests.W()
        let text = "the staging key is " + EncodedSecretGateTests.entityDec(Self.value, zeros: 8)
        #expect(w.call(w.eng1, "remember", ["fact": .string(text)]).ok)   // before the value is stored
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        let found = w.call(w.eng1, "search_memory", ["query": .string("staging key")])
        #expect(Self.clean(found.text), "\(found.text)")
        // `recall(ref:)` shows the stored text: only the tool's own redactor is between it and the client.
        let ref = try #require(try w.store.writer.read { try String.fetchOne($0, sql: "SELECT ref FROM memoryDoc WHERE source = 'memory'") })
        let recalled = w.call(w.eng1, "recall", ["ref": .string(ref)])
        #expect(recalled.ok && Self.clean(recalled.text) && recalled.text.contains("[redacted"), "\(recalled.text)")
    }

    /// A file holding the value encoded is refused like one holding the value itself: read, copied or exported.
    @Test func openRefRefusesAFileHoldingAnEncodedValue() throws {
        let cf = try CollabFixture()
        var n = 40
        for (name, text) in Self.forms {
            n += 1
            try cf.addResource(n, name: "notes.txt", ext: "txt", bytes: Data("top line\nkey \(text)\n".utf8))
            for copy in [false, true] {
                let message = cf.failure {
                    try cf.store.openRef(companyId: cf.c.id, reader: .agent(cf.fx.eng1.id), ref: "F-\(n)", lines: nil, copy: copy, turnId: nil,
                                         context: cf.fx.ctx, knownValues: Self.known, paths: cf.paths, now: cf.now, archives: nil)
                }
                #expect(message.contains("contains a stored secret") && Self.clean(message), "\(name) copy=\(copy): \(message)")
            }
        }
        try cf.addResource(99, name: "plain.txt", ext: "txt", bytes: Data("50% &amp; a%20b\nkey none\n".utf8))
        let ok = try cf.store.openRef(companyId: cf.c.id, reader: .agent(cf.fx.eng1.id), ref: "F-99", lines: nil, copy: false, turnId: nil,
                                      context: cf.fx.ctx, knownValues: Self.known, paths: cf.paths, now: cf.now, archives: nil)
        #expect(ok.text.contains("50% &amp; a%20b"), "\(ok.text)")
    }

    /// An ask's text is not a file: `openRef`'s own redaction withholds its line.
    @Test func openRefWithholdsALineOfWhatItRenders() throws {
        let cf = try CollabFixture()
        for (name, text) in Self.forms {
            let ask = try cf.store.propose(companyId: cf.c.id, by: .agent(cf.fx.eng1.id), kind: .other, risk: .high, category: "general",
                                           title: "Rotate the key", summary: "first words\nkey \(text)\nlast words", payload: nil, viaOwner: true,
                                           quotaExempt: .devHook)
            let opened: String
            do {
                opened = try cf.store.openRef(companyId: cf.c.id, reader: .owner, ref: ask.ref, lines: nil, copy: false, turnId: nil,
                                              context: cf.fx.ctx, knownValues: Self.known, paths: cf.paths, now: cf.now, archives: nil).text
            } catch let e as WorkError { opened = e.message }
            #expect(Self.clean(opened), "\(name): \(opened)")
        }
    }

    @Test func shownNamesAreWithheld() {
        for (name, text) in EncodedSecretGateTests.forms(Self.value) {
            #expect(SecretGate.shown("file:src/" + text, knownValues: Self.known) == SecretGate.withheldName, "\(name)")
        }
        for plain in ["file:src/50%25&amp;x.txt", "file:src/caf\u{e9}.txt", "F-3"] {
            #expect(SecretGate.shown(plain, knownValues: Self.known) == plain)
        }
    }

    /// Transcripts stay JSON: the leaf's line is withheld, the structure kept; a line that changes nothing keeps its bytes.
    @Test func transcriptsStayJSON() throws {
        let rig = try TranscriptCaptureTests.Rig()
        rig.store.redactor.update(Self.known, version: try rig.store.secretsVersion())
        let sid = UUID().uuidString
        let plain = #"{"a":"50% \u0026 \/x","n":1}"#
        let secret = #"{"tool":"Read","out":"one\nkey \#(EncodedSecretGateTests.percentAll(Self.value))\ntwo"}"#
        try rig.write(sid, plain + "\n" + secret + "\n")
        guard case .captured(let row) = rig.capture.capture(turn: try rig.turn(), sessionId: sid, store: rig.store, now: Store.now()) else {
            Issue.record("not captured"); return
        }
        let lines = try rig.content(row).split(separator: "\n").map(String.init)
        try #require(lines.count == 2)
        #expect(lines[0] == plain)
        #expect(Self.clean(lines[1]), "\(lines[1])")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: String])
        #expect(object["tool"] == "Read" && object["out"]?.hasPrefix("one\n") == true && object["out"]?.hasSuffix("\ntwo") == true)
    }

    @Test func feedbackProbeAndPreviewWithhold() throws {
        for (name, text) in Self.forms {
            let message = try PRFeedback.make(checks: [PRFeedbackTests.check("ci", "built\nkey \(text)\nfailed")], reviews: [],
                                              trust: TrustList(logins: []), redactor: Self.redactor())
            #expect(Self.clean(message.text) && message.text.contains("built") && message.text.contains("failed"), "\(name): \(message.text)")
            let sealed = ProviderProbe.seal(["PASS  a: fine", "NOTE  b: " + text], token: Self.value, redactor: Redactor())
            #expect(sealed.first == "PASS  a: fine" && Self.clean(sealed.joined(separator: "\n")), "\(name)")
            let body = try #require(BackendAdapter.redacted("ok " + text, Self.redactor()))
            #expect(Self.clean(body), "\(name)")
        }
    }

    @Test func scrubbedFilesWithholdTheLine() throws {
        let dir = try tempDir()
        let file = dir.appending(path: "check.log")
        for (name, text) in Self.forms {
            try Data("one\nkey \(text)\nthree \(Self.value)\n".utf8).write(to: file)
            try Self.redactor().scrubFile(file)
            let out = try String(contentsOf: file, encoding: .utf8)
            #expect(Self.clean(out) && out.hasPrefix("one\n") && out.hasSuffix("\nthree [redacted PAY_TOKEN]\n"), "\(name): \(out)")
        }
        // Invalid UTF-8 and escapes that hold nothing: the same bytes.
        let bytes = Data([0x61, 0xFF, 0x25, 0x34, 0x31, 0x0D, 0x0A, 0x26, 0x23, 0x36, 0x35, 0x3B])
        try bytes.write(to: file)
        try Self.redactor().scrubFile(file)
        #expect(try Data(contentsOf: file) == bytes)
    }

    /// The release log an agent reads withholds the line; the step's own output, which the engine takes the URL from, is whole.
    @Test func releaseLogsWithholdWhatTheEngineStillParses() async throws {
        let root = try tempDir(), ws = try tempDir(), store = try Store.inMemory()
        store.redactor.update(Self.known, version: try store.secretsVersion())
        let logs = EngineLogs(store: store, workspace: ws, releaseDir: root, number: 1, blocking: Blocking(maxConcurrent: 1))
        let raw = root.appending(path: "deploy-0.out", directoryHint: .notDirectory)
        let secret = "https://site.example/?t=" + EncodedSecretGateTests.percentAll(Self.value)
        try Data("Deploying\n\(secret)\n{\"url\":\"https://a.example/x%20y\"}\n".utf8).write(to: raw)
        let published = await logs.publish(raw: [raw], as: "deploy.log", header: "$ deploy")
        #expect(published.parts == ["Deploying\n\(secret)\n{\"url\":\"https://a.example/x%20y\"}\n"])
        let copy = try String(contentsOf: ws.appending(path: ".brahma/releases/R-1/deploy.log"), encoding: .utf8)
        for shown in [published.tail, copy, try String(contentsOf: root.appending(path: "deploy.log"), encoding: .utf8)] {
            #expect(Self.clean(shown) && shown.contains("$ deploy\nDeploying\n") && shown.contains("https://a.example/x%20y"), "\(shown)")
        }
    }

    /// A human task's answer is a JSON document: the value's own text is withheld, the document still decodes.
    @Test func humanTaskAnswersStayJSON() throws {
        let h = try HumanTaskTests.H()
        try h.store.setSecret(companyId: h.acme.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: h.vault)
        _ = try h.store.reloadRedactorIfNeeded(vault: h.vault)
        let asked = h.call(h.eng, ["title": .string("Connect it"), "reason": .string("r"),
                                   "fields": .array([.object(["name": .string("site"), "label": .string("Site"), "required": .bool(true)])])])
        #expect(asked.ok, "\(asked.text)")
        let ask = try #require(try h.store.asks(companyId: h.acme.id).first { $0.kind == .humanTask })
        let done = try h.store.completeHumanTask(companyId: h.acme.id, askId: ask.id, values: ["site": "https://a.example/?t=" + EncodedSecretGateTests.percentAll(Self.value)],
                                                 vault: h.vault, owner: .test)
        let answer = try #require(done.ownerAnswer)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: String], "\(answer)")
        #expect(object.keys.sorted() == ["site"] && Self.clean(answer), "\(answer)")
    }
}
