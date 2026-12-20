import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 2: the paths a stored value in an encoded form still got through: dropped files and their mirror, the
/// merge and push scans, the provider probe's cut output, rows stored before the gate, a preview's OpenAPI copy, `kb_write`.
@Suite(.scratch) struct GateRoundTwoPathTests {
    typealias F = EncodedSecretGateTests
    static let value = F.value
    static let known = EncodedReaderPathTests.known
    static let forms = EncodedReaderPathTests.forms
    static func clean(_ s: String) -> Bool { EncodedReaderPathTests.clean(s) }

    // MARK: 1. Dropped files

    @Test func aDroppedFileHoldingAnEncodedValueIsNotMirroredRaw() throws {
        let w = try ResourceStoreTests.W()
        for (n, form) in Self.forms.enumerated() {
            let url = try w.file("notes-\(n).txt", "top 50%\nkey \(form.text) end\nlast\n")
            let plan = try w.plan([url], known: Self.known)
            #expect(plan.hasKnownValueFinding, "\(form.name)")
            #expect(throws: ResourceError.conflict("this drop has secret findings; choose what to do"), "\(form.name)") { try w.add(plan, known: Self.known) }
            #expect(throws: ResourceError.self, "\(form.name)") { try w.add(plan, ResourceDrop(secretChoice: .uploadAnyway), known: Self.known) }
            let r = try #require(try w.add(plan, ResourceDrop(secretChoice: .uploadRedacted), known: Self.known).first)
            let mirrored = String(decoding: try Data(contentsOf: w.mirror.appending(path: "F-\(r.number).txt")), as: UTF8.self)
            #expect(Self.clean(mirrored) && mirrored.hasPrefix("top 50%\nkey [redacted") && mirrored.hasSuffix(" end\nlast\n"), "\(form.name): \(mirrored)")
        }
        // Prose is not a finding, and its bytes are kept.
        let prose = EncodedReaderPathTests.plain + "\n20% faster"
        let plan = try w.plan([try w.file("prose.txt", prose)], known: Self.known)
        #expect(!plan.hasKnownValueFinding)
    }

    @Test func aDroppedBinaryHoldingAnEncodedValueIsAFinding() throws {
        let w = try ResourceStoreTests.W()
        var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF, 0xFE])
        bytes.append(Data(repeating: 0xC3, count: 70_000))
        bytes.append(Data(Data(Self.value.utf8).base64EncodedString().utf8))
        bytes.append(Data([0x00, 0xFF]))
        let url = w.drops.appending(path: "shot.png")
        try bytes.write(to: url)
        #expect(try w.plan([url], known: Self.known).hasKnownValueFinding)
    }

    // MARK: 3. Merge and push scans

    @Test func mergeAndPushScansReadEncodedValues() throws {
        for (name, text) in Self.forms {
            let r = try PrePushScanTests.Repo()
            let head = try r.commit(["src/cfg.txt": "a\nkey \(text)\nb\n"])
            let found = try SecretScan.check(git: r.ws, base: r.base, head: head, knownValues: [("PAY_TOKEN", Self.value)])
            #expect(found.contains { $0.contains("known secret PAY_TOKEN in src/cfg.txt") }, "\(name): \(found)")
            #expect(found.allSatisfy(Self.clean), "\(name): \(found)")
            let push = try PrePushScan.run(target: PrePushScanTests.target, base: r.base, head: head, git: r.ws, blobs: PrePushScanTests.FakeBlobs(),
                                           knownValues: [("PAY_TOKEN", Self.value)])
            guard case .refused(let why) = push else { Issue.record("\(name) was pushed"); continue }
            #expect(Self.clean(why), "\(name): \(why)")
        }
    }

    @Test func mergeScanReadsMessagesNamesAndRunsOfLines() throws {
        let values = [("PAY_TOKEN", Self.value), ("PASS", "correct horse battery")]
        let percent = F.percentAll(Self.value)
        let message = try PrePushScanTests.Repo()
        let one = try message.commit(["a.txt": "a\n"], message: "use \(percent)")
        #expect(try SecretScan.check(git: message.ws, base: message.base, head: one, knownValues: values).contains { $0.contains("PAY_TOKEN") })
        let named = try PrePushScanTests.Repo()
        let two = try named.commit(["d/\(percent).txt": "a\n"])
        let found = try SecretScan.check(git: named.ws, base: named.base, head: two, knownValues: values)
        #expect(!found.isEmpty && found.allSatisfy(Self.clean), "\(found)")
        // Written over two added lines, no single line holds it.
        let lines = try PrePushScanTests.Repo()
        let three = try lines.commit(["p.txt": "x\ncorrect%20h%6Frse\nbattery\ny\n"])
        #expect(try SecretScan.check(git: lines.ws, base: lines.base, head: three, knownValues: values).contains { $0.contains("known secret PASS in p.txt") })
        // Prose passes.
        let prose = try PrePushScanTests.Repo()
        let four = try prose.commit(["p.md": "20% faster\n" + EncodedReaderPathTests.plain + "\n"])
        #expect(try SecretScan.check(git: prose.ws, base: prose.base, head: four, knownValues: values).isEmpty)
    }

    // MARK: 8. The provider probe

    @Test func probeOutputIsGatedBeforeItIsCut() async throws {
        let encoded = F.percentAll(ProviderProbeTests.token)
        var fx = try ProviderProbeTests.Fx()
        fx.fake.exitCode = 7
        // The report keeps the last 400 characters: the cut falls inside the token.
        fx.fake.stderrLine = "boom " + encoded + " " + String(repeating: "z", count: 340)
        let text = try await fx.run().lines.joined(separator: "\n")
        #expect(!text.contains(String(encoded.suffix(30))), "\(text)")
        #expect(text.contains("zzzz") && text.contains("exit 7"))
    }

    @Test func smokeBodiesAreGatedBeforeTheyAreCut() throws {
        let r = EncodedReaderPathTests.redactor()
        let request = SmokeRequest(method: "GET", path: "/")
        let body = String(repeating: "x", count: 4080) + " " + F.percentAll(Self.value).prefix(15)   // cut by the helper, at its limit
        let answer = LoopbackResponse(status: 200, contentType: nil, bodyPrefix: body, millis: 1, error: nil)
        let out = BackendAdapter.result(request, url: URL(string: "http://127.0.0.1:1/")!, answer: .success(answer), redactor: r)
        #expect(body.utf8.count == 4096 && !out.bodyPrefix.contains("%5A%71"), "\(out.bodyPrefix.suffix(40))")
    }

    // MARK: 9. Rows stored before the gate

    /// A message stored raw before its value was a secret, and one stored with the value encoded, as every reader gets them.
    @Test func rowsOlderThanTheGateAreGatedWhenShown() throws {
        let w = try HandbookTests.W()
        let item = w.item(w.eng1)
        for (name, text) in [("raw", Self.value)] + Self.forms {
            _ = try MessageRouter(store: w.store).post(companyId: w.company.id, channel: "general", from: .agent(w.ceo.id), text: "OLD \(name) \(text) row")
        }
        try w.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET description = ?, title = ? WHERE id = ?", arguments: ["see \(F.jsonU(Self.value))", "T \(Self.value)", item.id])
        }
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        let channel = w.call(w.eng1, "read_channel", ["channel": .string("general"), "limit": .number(100)])
        #expect(channel.ok && Self.clean(channel.text) && channel.text.contains("OLD raw [redacted PAY_TOKEN] row"), "\(channel.text)")
        #expect((try? JSONDecoder().decode(JSONValue.self, from: Data(channel.text.utf8))) != nil, "still JSON")
        let shown = w.call(w.eng1, "show_work_item", ["key": .string(item.key)])
        #expect(shown.ok && Self.clean(shown.text) && shown.text.contains("[redacted PAY_TOKEN]"), "\(shown.text)")
        #expect(Self.clean(w.call(w.eng1, "list_work", [:]).text))
        // The owner's canary report; the other commands: `CLIGatedOutputTests`.
        for (name, text) in [("raw", Self.value)] + Self.forms {
            #expect(w.store.redactedForDisplay("a \(text) b") == "a [redacted PAY_TOKEN]\(name == "base64" ? "g==" : "") b", "\(name)")
        }
    }

    @Test func textThatCannotBeCheckedIsNotShownToTheOwner() throws {
        let dir = try tempDir()
        let home = dir.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appending(path: "brahma.db").path
        let vault = MemoryVault()
        do {
            let store = try Store(path: path, migrations: .apply)
            let c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: dir.appending(path: "ws"))
            try store.setSecret(companyId: c.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: vault)
        }
        #expect(try Store(path: path, migrations: .apply).redactedForDisplay("a \(Self.value)") == nil)
    }

    /// The prompt of a turn is gated last, whatever row its text came from.
    @Test func aTurnsPromptIsGated() async throws {
        let vault = MemoryVault()
        let w = try World(vault: vault); let c = try w.company("Acme"); let ceo = try w.hire(c, "ceo")
        try w.dm(c, ceo, "OLD \(F.percentAll(Self.value)) and \(Self.value) row")
        try w.store.setSecret(companyId: c.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: vault)
        try await w.cycle()
        let prompt = try #require(w.fake.requests.first?.prompt.text)
        #expect(Self.clean(prompt) && prompt.contains("OLD [redacted PAY_TOKEN] and [redacted PAY_TOKEN] row"), "\(prompt)")
    }

    // MARK: 10. OpenAPI, kb_write, remember

    @Test func theOpenAPICopyStaysJSON() throws {
        let value = #"pa"ss\word-9{x"#
        let r = EncodedReaderPathTests.redactor([("DB", value), ("NUM", "8812345678")])
        func json(_ v: JSONValue) throws -> Data { try JSONEncoder().encode(v) }
        for shown in [value, F.percentAll(value), F.entityDec(value), F.jsonU(value), F.jsonU(value) + #"\"#] {
            let doc = JSONValue.object(["openapi": .string("3.0.0"), shown: .string("k"), "d": .string("use \(shown) now"), "n": .number(3)])
            guard case .json(let out) = BackendAdapter.redactedJSON(try json(doc), redactor: r) else { Issue.record("\(shown)"); continue }
            let read = try JSONDecoder().decode(JSONValue.self, from: out)
            guard case .object(let o) = read, case .string(let d)? = o["d"] else { Issue.record("not an object"); continue }
            #expect(d.hasPrefix("use [redacted DB]") && d.hasSuffix(" now") && o["openapi"] == .string("3.0.0") && o.count == 4, "\(d)")
        }
        // A value with no string around it can't be taken out: refused, never broken.
        #expect(BackendAdapter.redactedJSON(Data(#"{"a":8812345678}"#.utf8), redactor: r) == .refused)
        let plain = Data("{\"b\": 1,\n \"a\" : \"50%\"}".utf8)
        #expect(BackendAdapter.redactedJSON(plain, redactor: r) == .json(plain))
        #expect(BackendAdapter.redactedJSON(Data("openapi: 3.0.0".utf8), redactor: r) == .notJSON)
        #expect(BackendAdapter.redactedJSON(plain, redactor: nil) == .notLoaded)
        // Not decoded: nested too deep for the decoder's stack, or UTF-16, whose value the scrub of the text would not see.
        for levels in [152, 500, 100_000] {
            for (open, close) in [(#"{"a":"#, "}"), ("[", "]")] {
                let deep = String(repeating: open, count: levels) + "1" + String(repeating: close, count: levels)
                #expect(BackendAdapter.redactedJSON(Data(deep.utf8), redactor: r) == .unreadable)
            }
        }
        #expect(BackendAdapter.redactedJSON(try #require(#"{"a":"8812345678"}"#.data(using: .utf16LittleEndian)), redactor: r) == .unreadable)
    }

    @Test func theCopiedOpenAPIFileIsValid() async throws {
        let value = #"pa"ss\word-9{x"#
        let s = try BackendAdapterTests.setup(openapiPath: "openapi.json", http: FakeHTTPProbe([FakeHTTPProbe.ok()]),
                                              redactor: EncodedReaderPathTests.redactor([("DB", value)]))
        let doc = JSONValue.object(["openapi": .string("3.0.0"), "info": .string("\(value) \(F.jsonU(value))")])
        try JSONEncoder().encode(doc).write(to: s.context.run.appending(path: "openapi.json"))
        #expect(await BackendAdapter.copyOpenAPI(s.context, helper: s.deps.helper) == nil)
        let copy = try Data(contentsOf: s.context.layout.previewOpenAPI(name: "api"))
        #expect(try JSONDecoder().decode(JSONValue.self, from: copy) == .object(["openapi": .string("3.0.0"), "info": .string("[redacted DB] [redacted DB]")]))
    }

    @Test func kbWriteAndRememberSayWhatTheyRefuseOrTakeOut() throws {
        let w = try HandbookTests.W()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        let key = w.item(w.eng1).key
        func write(_ path: String, _ body: String) -> (ok: Bool, text: String) {
            w.call(w.eng1, "kb_write", ["path": .string(path), "body": .string(body), "item": .string(key)])
        }
        for (name, text) in Self.forms {
            let refused = write("Eng/Key", "a\nkey \(text)")
            #expect(!refused.ok && refused.text == "that text contains what looks like a secret (stored secret PAY_TOKEN, line 2); remove it", "\(name): \(refused.text)")
            let fact = w.call(w.eng1, "remember", ["fact": .string("the key is \(text)")])
            #expect(!fact.ok, "\(name)")
            if text.count < 560 { #expect(fact.text.contains("that looks like a secret (stored secret PAY_TOKEN)"), "\(name): \(fact.text)") }
        }
        #expect(write("Eng/Plain", "20% faster\nplain").text.contains("[redacted") == false)
        // Another company's value is taken out (the engine holds it), and the writer is told.
        w.store.redactor.update(w.known + [("OTHER", "other-company-value-77")], version: "both")
        let saved = write("Eng/Other", "use \(F.percentAll("other-company-value-77")) here")
        #expect(saved.ok && saved.text.contains("was saved as [redacted …]"), "\(saved.text)")
        #expect(try w.page("Eng/Other")?.body == "use [redacted OTHER] here")
    }
}
