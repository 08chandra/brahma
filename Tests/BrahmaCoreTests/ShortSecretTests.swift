import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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
        try r.install(loaded: ["c:PIN": Redactor.Loaded(name: "PIN", updatedAt: Date(), value: Self.pin, protectShort: true)], failed: [], version: "1:1")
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

    /// Plan O review minor: the refusing loader (`allKnownSecretValues`: the MCP servers, the orchestrator, `brahma results`)
    /// registers the opted-in short values as `knownSecretValues` does, so a fresh process gates them too. The row and the vault
    /// are written directly: `setSecret` would register the value in this process and hide the fault.
    @Test func allKnownSecretValuesProtectsOptedInShortValues() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: try tempDir())
        let vault = MemoryVault()
        let (opted, plain) = ("hw" + "38", "hw" + "39")   // unique to this test
        for (name, value, short) in [("GATE_PIN", opted, true), ("PLAIN_PIN", plain, false)] {
            try vault.set(companyId: company.id, name: name, value: value)
            _ = try store.writer.write { db in
                try store.upsertSecretMeta(db, companyId: company.id, name: name, isTest: false, protectShort: short, now: Date())
            }
        }
        try #require(!Redactor.isProtectedShort(opted))
        let known = try store.allKnownSecretValues(companyId: company.id, vault: vault)
        #expect(Set(known.map(\.value)) == [opted, plain])
        let gate = GlobalSearch.TextGate(knownValues: known)
        #expect(gate.holdsSecret("the pin is \(opted)."))
        #expect(!gate.holdsSecret("the pin is \(plain)."), "only the opted-in value")
    }

    /// The refusing loader still refuses when one value can't be read, and nothing partial is returned.
    @Test func allKnownSecretValuesRefusesAPartialVault() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: try tempDir())
        try store.writer.write { db in
            _ = try store.upsertSecretMeta(db, companyId: company.id, name: "GONE", isTest: false, now: Date())
        }
        #expect(throws: WorkError.self) { try store.allKnownSecretValues(companyId: company.id, vault: MemoryVault()) }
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

    // MARK: Fix round 1 — I-1 (every secret write path preserves protectShort) and I-4 (the restore's redactor)

    /// I-1: a secret the owner protected stays protected when the value is replaced by a path that does not take the flag:
    /// `provideSecret` (an agent's request_secret answered), a dropped file stored as that secret, and the shared upsert the
    /// human-task completion uses. The new short value is protected too; an explicit owner choice still wins.
    @Test func secretWritePathsPreserveProtectShort() throws {
        let cf = try CollabFixture()
        let store = cf.store, cId = cf.c.id
        let vault = MemoryVault()
        // An agent asks for DOOR_KEY first (a request names a secret that does not exist yet); the owner then stores it protected,
        // and answers the request — the provide must keep the protection.
        _ = try CompanyTools(store: store, companyId: cId, agentId: cf.fx.eng1.id).call(name: "request_secret", arguments: [
            "name": .string("DOOR_KEY"), "reason": .string("the door")]).text
        let ask = try #require(try store.asks(companyId: cId).last { $0.title == "Secret DOOR_KEY" })
        // The owner protects the short secret.
        try store.setSecret(companyId: cId, name: "DOOR_KEY", value: "zq51", isTest: false, protectShort: true, vault: vault)
        func flag(_ name: String, in company: String = cId) throws -> Bool? { try store.secrets(companyId: company).first { $0.name == name }?.protectShort }
        #expect(try flag("DOOR_KEY") == true)
        // (a) provideSecret: the flag is kept and the new value protected.
        _ = try store.provideSecret(askId: ask.id, value: "zq53", isTest: false, vault: vault, now: cf.now, owner: .test)
        #expect(try flag("DOOR_KEY") == true && vault.value(companyId: cId, name: "DOOR_KEY") == "zq53")
        #expect(Redactor.isProtectedShort("zq53"))
        // (b) a dropped text file stored as the secret (the drop world's own company and vault): the flag is kept.
        let w = try ResourceStoreTests.W(store: store)
        try store.setSecret(companyId: w.company.id, name: "STAGING_KEY", value: "zq52", isTest: false, protectShort: true, vault: w.vault)
        let dropped = try w.file("staging.key.txt", "zq54")
        _ = try w.add([dropped], ResourceDrop(secretChoice: .storeAsSecret(name: "STAGING_KEY")))
        #expect(try flag("STAGING_KEY", in: w.company.id) == true && Redactor.isProtectedShort("zq54"))
        #expect(try w.vault.value(companyId: w.company.id, name: "STAGING_KEY") == "zq54")
        // (c) the shared upsert without a choice preserves; with a choice it sets (the human-task completion passes no choice).
        try store.writer.write { db in
            let kept = try store.upsertSecretMeta(db, companyId: cId, name: "DOOR_KEY", isTest: true, now: cf.now)
            #expect(kept.protectShort && kept.isTest)
            let cleared = try store.upsertSecretMeta(db, companyId: cId, name: "DOOR_KEY", isTest: true, protectShort: false, now: cf.now)
            #expect(!cleared.protectShort)
            let fresh = try store.upsertSecretMeta(db, companyId: cId, name: "NEW_KEY", isTest: false, now: cf.now)
            #expect(!fresh.protectShort, "a new row without a choice is unprotected")
        }
        let humanTasks = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/BrahmaCore/Store/Store+HumanTasks.swift"), encoding: .utf8)
        #expect(humanTasks.contains("upsertSecretMeta(db, companyId: companyId, name: f.name, isTest: f.kind == .secretTest, now: now)"),
                "completeHumanTask upserts without a protectShort choice, so the flag is preserved")
        // An explicit owner choice through setSecret still wins; without a choice the last choice stands.
        try store.setSecret(companyId: cId, name: "DOOR_KEY", value: "zq55", isTest: false, protectShort: false, vault: vault)
        #expect(try flag("DOOR_KEY") == false)
        try store.setSecret(companyId: cId, name: "DOOR_KEY", value: "zq56", isTest: false, vault: vault)
        #expect(try flag("DOOR_KEY") == false, "no choice: the owner's last choice stands")
    }

    /// I-4: the restore's redactor (`BackupService.purgeRedactor`) names every secret it could not load (by name, never by value)
    /// and honours `protectShort` (a protected short value is redacted as a whole token).
    @Test func purgeRedactorNamesSkippedSecretsAndHonoursProtectShort() throws {
        let root = try tempDir()
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let store = try Store(path: paths.database.path, backupsDir: paths.backupsDir, migrations: .apply)
        let acme = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        let vault = MemoryVault()
        let long = "zq8-plain-" + "token-91"
        try store.setSecret(companyId: acme.id, name: "PAY_TOKEN", value: long, isTest: false, vault: vault)
        try store.setSecret(companyId: acme.id, name: "DOOR_KEY", value: "zq57", isTest: false, protectShort: true, vault: vault)
        try store.setSecret(companyId: acme.id, name: "PLAIN_KEY", value: "zq58", isTest: false, protectShort: false, vault: vault)
        // A secret whose value the vault no longer has (its row remains).
        try store.writer.write { db in
            try SecretMeta(id: "ghost", companyId: acme.id, name: "GHOST_KEY", isTest: false, createdAt: Date(), updatedAt: Date(), lastUsedAt: nil).insert(db)
        }
        try store.close()
        let redactor = try #require(BackupService.purgeRedactor(database: paths.database, vault: vault))
        #expect(redactor.skipped == ["GHOST_KEY (Acme)"], "\(redactor.skipped)")
        #expect(try redactor.redact("see \(long) and zq57 and zq58") == "see [redacted PAY_TOKEN] and [redacted DOOR_KEY] and zq58")
        #expect(try redactor.redact("xzq57y") == "xzq57y", "a whole token only")
        #expect(!redactor.skipped.joined().contains("zq57") && !redactor.skipped.joined().contains(long))
        #expect(BackupService.purgeRedactor(database: paths.database, vault: nil) == nil)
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
        // A machine whose word list can't be read still knows the common ones.
        let fallback = ShortSecretAdvice.words(at: "/nonexistent/words")
        #expect(fallback.count > 500 && fallback.allSatisfy { $0.count < Redactor.minLength && $0 == $0.lowercased() })
        for word in ["the", "secret", "please", "hello", "friday", "staging"] { #expect(ShortSecretAdvice.warning(for: word, words: { fallback }) == "it is a dictionary word" , "\(word)") }
        #expect(ShortSecretAdvice.warning(for: "zq47x", words: { fallback }) == nil)
        #expect(ShortSecretAdvice.note(value: "1234", protected: false).contains("--protect-short"))
        #expect(ShortSecretAdvice.note(value: "long-enough-value", protected: true).isEmpty)
    }
}
