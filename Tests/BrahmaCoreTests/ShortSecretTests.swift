import Testing
import Foundation
import GRDB
@testable import BrahmaCore

/// Final wave B4 item 7 (owner decision 11/22): a stored value shorter than `Redactor.minLength` is not gated unless the owner opted
/// in per secret (`protectShort`); an opted-in value is gated as an exact whole token (not a letter, digit or `_` on either side) on
/// every gate path — the redactor, `ContentScan.redact`, the diff scanner, the display gate — and the opt-in travels with the row
/// through every loader. (The protected set is process-wide and only grows; the values here are unique to this file.)
@Suite(.scratch) struct ShortSecretTests {
    static let pin = "zq47"          // protected below
    static let plain = "yk83"        // never protected

    @Test func unprotectedShortValuesStayUngated() throws {
        let known = [(name: "PLAIN", value: Self.plain)]
        let gate = GlobalSearch.TextGate(knownValues: known)
        #expect(!gate.holdsSecret("pin \(Self.plain) now") && gate.final("pin \(Self.plain)", max: 80) == "pin \(Self.plain)")
        #expect(ContentScan.redact(text: "pin \(Self.plain)", findings: [], knownValues: known) == "pin \(Self.plain)")
        #expect(SecretScan.findings(diff: "+pin \(Self.plain)\n", knownValues: known).isEmpty)
        let r = Redactor()
        r.update(known, version: "1:x")
        #expect(r.apply("pin \(Self.plain)") == "pin \(Self.plain)")
        #expect(!Redactor.gates(Self.plain) && Redactor.gates(String(repeating: "x", count: Redactor.minLength)))
    }

    @Test func protectedShortValueIsGatedAsAWholeToken() throws {
        Redactor.protectShortValues([Self.pin])
        let known = [(name: "PIN", value: Self.pin)]
        let gate = GlobalSearch.TextGate(knownValues: known)
        for text in ["pin \(Self.pin)", "\(Self.pin)", "(\(Self.pin)).", "pin:\(Self.pin);", "say \"\(Self.pin)\" now", "a-\(Self.pin)-b"] {
            #expect(gate.holdsSecret(text) && gate.final(text, max: 80) == nil, Comment(rawValue: text))
            #expect(!ContentScan.redact(text: text, findings: [], knownValues: known).contains(Self.pin), Comment(rawValue: text))
            #expect(!SecretScan.findings(diff: "+\(text)\n", knownValues: known).isEmpty, Comment(rawValue: text))
        }
        // Inside a longer token it is not the value (ordinary text keeps its words).
        for text in ["x\(Self.pin)", "\(Self.pin)y", "a\(Self.pin)b", "\(Self.pin)_x", "9\(Self.pin)", "\(Self.pin)é"] {
            #expect(!gate.holdsSecret(text), Comment(rawValue: text))
            #expect(ContentScan.redact(text: text, findings: [], knownValues: known) == text, Comment(rawValue: text))
            #expect(SecretScan.findings(diff: "+\(text)\n", knownValues: known).isEmpty, Comment(rawValue: text))
        }
        // The redactor (what is stored) does the same.
        let r = Redactor()
        r.install(loaded: ["c:PIN": Redactor.Loaded(name: "PIN", updatedAt: Date(), value: Self.pin, protectShort: true)], failed: [], version: "1:1")
        #expect(r.apply("the pin is \(Self.pin).") == "the pin is [redacted PIN].")
        #expect(r.apply("x\(Self.pin)y stays") == "x\(Self.pin)y stays")
        // Display forms: the search blanks the token; a snippet never shows it.
        #expect(gate.matchText("pin \(Self.pin) now") == "pin   now" || !gate.matchText("pin \(Self.pin) now").contains(Self.pin))
    }

    @Test func optInTravelsWithTheRowThroughEveryLoader() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: try tempDir())
        let eng = try store.hire(companyId: company.id, name: "eng", role: "engineer", model: "sonnet")
        let value = "qv" + "61"       // unique to this test
        let vault = MemoryVault()
        // The ask is filed before the value is a secret: its title holds it raw.
        let ask = try store.propose(companyId: company.id, by: .agent(eng.id), kind: .other, risk: .high, category: "general",
                                    title: "Use code \(value) today", summary: "why", payload: nil, viaOwner: true, quotaExempt: .devHook)
        try store.setSecret(companyId: company.id, name: "DOOR_CODE", value: value, isTest: false, protectShort: true, vault: vault)
        #expect(try store.secrets(companyId: company.id).first?.protectShort == true)
        #expect(Redactor.isProtectedShort(value))
        _ = try store.reloadRedactorIfNeeded(vault: vault)
        let known = try #require(try store.writer.read { db in store.engineKnownValues(db: db, companyId: company.id) })
        #expect(known.map(\.value) == [value])
        #expect(Store.ownerShownTitle(ask, knownValues: known) == FileRequestCard.withheld)
        #expect(try store.redact("code \(value) please") == "code [redacted DOOR_CODE] please")
        // The CLI's and the app's direct vault read registers it too (a fresh process would start from the row).
        let direct = try store.knownSecretValues(companyId: company.id, vault: vault)
        #expect(direct.map(\.value) == [value] && GlobalSearch.TextGate(knownValues: direct).holdsSecret("the \(value)."))
        // A long value is never marked short-protected, whatever was asked.
        try store.setSecret(companyId: company.id, name: "LONG_ONE", value: "long-enough-value-1", isTest: false, protectShort: true, vault: vault)
        #expect(try store.secrets(companyId: company.id).first { $0.name == "LONG_ONE" }?.protectShort == false)
    }

    // MARK: Controller Ruling FW-7b (gate parity, scalar boundaries, overlaps, derived forms)

    /// FW-7b (1, 2): the gate every dropped file, archive member and remembered fact goes through checks a protected short value
    /// too — text, bytes and archive members alike — as a whole token.
    @Test func protectedShortValueIsCaughtByTheGateTheRememberScanAndArchiveMembers() throws {
        Redactor.protectShortValues([Self.pin])
        let known = [(name: "PIN", value: Self.pin)]
        let cf = try CollabFixture()
        try cf.hold()
        func verdict(_ data: Data, ext: String, canonical: String, archives: any ArchiveReader = UnavailableArchiveReader()) -> String {
            do {
                return "\(try SecretGate.check(data, ext: ext, canonical: canonical, archives: archives, knownValues: known, store: cf.store, companyId: cf.c.id))"
            } catch let e as WorkError { return e.message } catch { return "\(error)" }
        }
        let text = verdict(Data("line one\npin \(Self.pin) here\n".utf8), ext: "txt", canonical: "notes.txt")
        #expect(text.contains("contains a stored secret (line 2)") && !text.contains(Self.pin), Comment(rawValue: text))
        #expect(verdict(Data("line one\npin x\(Self.pin)y here\n".utf8), ext: "txt", canonical: "notes2.txt") == "clean")
        let bytes = Data([0x00, 0x01, 0x02, 0x20]) + Data(Self.pin.utf8) + Data([0x20, 0x00, 0x03])
        let binary = verdict(bytes, ext: "bin", canonical: "blob.bin")
        #expect(binary.contains("contains a stored secret"), Comment(rawValue: binary))
        #expect(verdict(Data([0x00, 0x01]) + Data("x\(Self.pin)y".utf8) + Data([0x00]), ext: "bin", canonical: "blob2.bin") == "clean")
        let members: [(name: String, data: Data)] = [("[Content_Types].xml", Data("<Types/>".utf8)),
                                                      ("word/document.xml", Data("<w:t>pin \(Self.pin)</w:t>".utf8))]
        let docx = try SecretGateTests.packed(members, tag: "short-pin")
        let member = verdict(docx, ext: "docx", canonical: "report.docx", archives: StubArchiveReader(members: members))
        #expect(member.contains("contains a stored secret") && !member.contains(Self.pin), Comment(rawValue: member))
        // The remember scan.
        #expect(throws: WorkError.self) {
            try cf.store.remember(companyId: cf.c.id, by: cf.fx.eng1.id, fact: "the door pin is \(Self.pin)", knownValues: known, now: cf.now)
        }
        _ = try cf.store.remember(companyId: cf.c.id, by: cf.fx.eng1.id, fact: "the door code is x\(Self.pin)y", knownValues: known, now: cf.now)
    }

    /// FW-7b (3): the byte matcher reads its neighbours as scalars with the one word rule — a letter before the value (`é`) continues
    /// the token, a symbol (`→`) or an undecodable byte is a boundary (and reports the hit).
    @Test func byteBoundariesAreScalars() {
        let form = Array(Self.pin.utf8)
        func holds(_ before: [UInt8], _ after: [UInt8] = [0x0A]) -> Bool { Redactor.holdsWholeToken(form, in: ArraySlice(before + form + after)) }
        #expect(!holds(Array("é".utf8)) && !holds(Array("x".utf8)) && !holds(Array("9".utf8)) && !holds(Array("_".utf8)))
        #expect(holds(Array("→".utf8)) && holds(Array(" ".utf8)) && holds([]) && holds([0xFF]) && holds(Array("“".utf8)))
        #expect(!holds([0x20], Array("é".utf8)) && holds([0x20], Array("→".utf8)) && holds([0x20], [0xFF]) && holds([0x20], []))
        Redactor.protectShortValues([Self.pin])
        let known = [(name: "PIN", value: Self.pin)]
        #expect(SecretScan.findings(diff: "+é\(Self.pin)\n", knownValues: known).isEmpty)
        #expect(!SecretScan.findings(diff: "+→\(Self.pin)\n", knownValues: known).isEmpty)
    }

    /// FW-7b (4): after a rejected (not-whole) occurrence the search restarts one character on, so an overlapping whole occurrence
    /// is still found.
    @Test func overlappingOccurrencesAreFound() {
        let value = "+-+"
        Redactor.protectShortValues([value])
        #expect(Redactor.holdsWholeToken("x+-+-+", value))
        #expect(Redactor.wholeTokenRanges(of: value, in: "x+-+-+" as NSString).map(\.location) == [3])
        #expect(Redactor.holdsWholeToken(Array(value.utf8), in: ArraySlice(Array("x+-+-+".utf8))))
        #expect(GlobalSearch.TextGate(knownValues: [(name: "K", value: value)]).holdsSecret("x+-+-+"))
        #expect(!Redactor.holdsWholeToken("x+-+-+y", value))
    }

    /// FW-7b (5): the derived forms of a protected short value — the display forms the search gate builds, the encoded forms the
    /// file gate expands — are protected too, decided from the original value.
    @Test func derivedFormsOfAProtectedShortValueStayProtected() {
        let quoted = "k\"7q"
        Redactor.protectShortValues([quoted])
        let gate = GlobalSearch.TextGate(knownValues: [(name: "K", value: quoted)])
        #expect(gate.holdsSecret("say k'7q now") && gate.holdsSecret("say k\"7q now"))
        #expect(!gate.holdsSecret("sayk'7qnow"))
        Redactor.protectShortValues([Self.pin])
        let expanded = EncodedForms.expand([(name: "PIN", value: Self.pin)])
        let hex = Self.pin.utf8.map { String(format: "%02x", $0) }.joined()
        #expect(expanded.map(\.value).contains(hex))
        let short = expanded.map(\.value).filter { $0.count < Redactor.minLength && $0 != Self.pin }
        #expect(!short.isEmpty && short.allSatisfy(Redactor.isProtectedShort), "\(short)")
        for form in short {
            #expect(!ContentScan.redact(text: "see \(form) here", findings: [], knownValues: expanded).contains(form), Comment(rawValue: form))
            #expect(ContentScan.redact(text: "x\(form)y", findings: [], knownValues: expanded) == "x\(form)y", Comment(rawValue: form))
        }
    }

    @Test func commonShortValuesAreWarnedAbout() {
        #expect(ShortSecretAdvice.warning(for: "1234") == "it is a short number")
        #expect(ShortSecretAdvice.warning(for: "2024") == "it is a year")
        #expect(ShortSecretAdvice.warning(for: "zq47x") == nil)
        #expect(ShortSecretAdvice.warning(for: String(repeating: "1", count: Redactor.minLength)) == nil)
        if FileManager.default.isReadableFile(atPath: "/usr/share/dict/words") {
            #expect(ShortSecretAdvice.warning(for: "horse") == "it is a dictionary word")
        }
        #expect(ShortSecretAdvice.note(value: "1234", protected: true).contains("Careful"))
        #expect(ShortSecretAdvice.note(value: "1234", protected: false).contains("--protect-short"))
        #expect(ShortSecretAdvice.note(value: "long-enough-value", protected: true).isEmpty)
    }
}
