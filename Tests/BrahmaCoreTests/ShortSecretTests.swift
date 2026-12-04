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
