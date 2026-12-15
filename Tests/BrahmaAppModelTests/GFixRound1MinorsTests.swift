import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// G fix round 1 re-review minors: multi-line value pieces on every path (1), combining marks (2), the version re-check
/// around a vault read (3), every 16-character stretch (5) and config boilerplate (6).
@MainActor @Suite(.scratch) struct GFixRound1MinorsTests {
    static let pem = LineGateTests.pem
    static let body = LineGateTests.pemBody
    static let gate = LineGateTests.pemGate

    /// Minor 1: the stored-value gate itself (what renders, cards, titles, sharing rows and search use) sees a line of a
    /// multi-line value and an unbroken stretch of one; so do the values handed to the engine's gated reads.
    @Test func valuePartsAreInTheStoredValueGate() throws {
        let tg = try #require(Self.gate.textGate)
        #expect(tg.final(Self.body[2], max: 400) == nil)
        #expect(tg.holdsSecret("title " + String(Self.body[3].dropFirst(9).prefix(40)) + " end"))
        #expect(tg.snippet("see " + Self.body[4], around: "see", max: 80) == nil)
        #expect(Self.gate.values?.contains { $0.value == Self.body[1] } == true)
        #expect(!tg.holdsSecret("an ordinary title"))
        // Armor lines are no value parts (the PEM header is still a secret pattern of its own).
        #expect(Self.gate.values?.filter { $0.value.contains("-----") }.map(\.value) == [Self.pem])
    }

    /// Minor 2: invisible combining marks (U+034F, variation selectors) between the characters of a stretch hide nothing.
    @Test func combiningMarksDoNotHidePieces() {
        let stretch = String(Self.body[2].dropFirst(5).prefix(30))
        var marked = ""
        for (i, c) in stretch.enumerated() { marked.append(c); if i % 7 == 6 { marked += "\u{034F}" } ; if i % 11 == 10 { marked += "\u{FE0F}" } }
        #expect(Self.gate.holdsValuePart(marked))
        #expect(Self.gate.show("note: " + marked).isWithheld)
        #expect(Self.gate.line(marked).isWithheld)
    }

    /// Minor 5: any 16 consecutive characters of the compact value, not only the stride-aligned ones.
    @Test func everyStretchOfSixteenIsKnown() {
        let compact = Self.body.joined()
        for offset in [3, 17, 29, 41, 100] {
            let s = String(compact.dropFirst(offset).prefix(16))
            #expect(Self.gate.holdsValuePart("x " + s + " y") || !ValuePieces.valueLike(Substring(s)), Comment(rawValue: s))
        }
    }

    /// Minor 6: boilerplate lines of a multi-line value withhold nothing; its secret lines still do.
    @Test func configBoilerplateIsNoValue() {
        let json = """
        {
          "type": "service_account",
          "private_key_id": "8f14e45fceea167a5a36dedd4bea2543",
          "auth_provider_x509_cert_url": "https://www.googleapis.com/oauth2/v1/certs",
          "client_email": "svc@example.iam.gserviceaccount.com"
        }
        """
        let ini = "[default]\naws_access_key_id = QPX7MZ0TT2LLKD8VR4NB\naws_secret_access_key = q8Zr2LpX0vTn5mWc7yBd3HsKf9GjE1aU"
        let gate = DisplayGate(knownValues: [("SA", json), ("AWS", ini)])
        for text in [#""type": "service_account","#, "[default]", "auth_provider_x509_cert_url", "the client_email field",
                     #"  "client_email": "#] {
            #expect(!gate.holds(text), Comment(rawValue: text))
            #expect(!gate.show("log: " + text).isWithheld, Comment(rawValue: text))
        }
        #expect(gate.holds("id 8f14e45fceea167a5a36dedd4bea2543"))
        #expect(gate.holds("q8Zr2LpX0vTn5mWc7yBd3HsKf9GjE1aU"))
        #expect(gate.holds("aws_secret_access_key = q8Zr2LpX0vTn5mWc7yBd3HsKf9GjE1aU"))
    }

    /// The compaction drops what `SecretGate.isInvisible` drops (mirrored: that function is internal to BrahmaCore).
    @Test func compactionMirrorsTheCoreSkeleton() {
        for v: UInt32 in [0x20, 0x0A, 0x09, 0x0D, 0x200B, 0x200D, 0x2060, 0xFEFF, 0x00AD, 0x2028, 0x2029, 0x202E, 0x85, 0x7F] {
            let s = Unicode.Scalar(v)!
            #expect(ValuePieces.isDropped(s) || !SecretGate.isInvisible(s), Comment(rawValue: String(v, radix: 16)))
            #expect(SecretGate.isInvisible(s) ? ValuePieces.isDropped(s) : true)
        }
        #expect(ValuePieces.isDropped("\u{034F}") && ValuePieces.isDropped("\u{FE0F}") && ValuePieces.isDropped("\u{E0100}"))
        #expect(!ValuePieces.isDropped("a") && !ValuePieces.isDropped("\u{0301}"))
    }

    // MARK: Minor 3: the version is re-read after the values are

    /// A vault whose first read runs `hook` (storing another value meanwhile) and can hold a read until released.
    final class RaceVault: SecretVault, @unchecked Sendable {
        let inner = MemoryVault()
        private let lock = NSLock()
        private var hook: (() -> Void)?
        private var holdNext = false
        private var entered = false
        let release = DispatchSemaphore(value: 0)
        func arm(_ hook: @escaping () -> Void) { lock.withLock { self.hook = hook } }
        func holdNextRead() { lock.withLock { holdNext = true } }
        var isHeld: Bool { lock.withLock { entered } }
        func set(companyId: String, name: String, value: String) throws { try inner.set(companyId: companyId, name: name, value: value) }
        func value(companyId: String, name: String) throws -> String? {
            let (h, hold) = lock.withLock { () -> ((() -> Void)?, Bool) in
                defer { hook = nil; holdNext = false }
                return (hook, holdNext)
            }
            h?()
            if hold {
                lock.withLock { entered = true }
                release.wait()
            }
            return try inner.value(companyId: companyId, name: name)
        }
        func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
        func nonInteractive() -> any SecretVault { self }
    }

    static let first = "abcdef" + "123456"
    static let second = "zyxwvu" + "987654"

    func world() async throws -> (AppModel, Store, String, RaceVault) {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        let vault = RaceVault()
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.first, isTest: false, vault: vault)
        let model = AppModel(store: store, paths: paths, secretVault: vault)
        model.refArchives = { _, _, _ in UnavailableArchiveReader() }
        model.navDefaults = TestDefaults.make("minors")
        await model.load()
        await model.selectCompany(company.id)
        return (model, store, company.id, vault)
    }

    /// A value stored while the values are being read: the read is made again before it is published, so the published
    /// gate already holds it, and its version is the store's.
    @Test func valueStoredDuringTheReadIsReadAgain() async throws {
        let (model, store, companyId, vault) = try await world()
        #expect(model.displayGate(for: companyId).holds(Self.first))
        vault.arm { try? store.setSecret(companyId: companyId, name: "KEY_2", value: Self.second, isTest: false, vault: vault) }
        await model.refreshDisplayGates(force: true)
        #expect(model.displayGate(for: companyId).holds(Self.second))
        #expect(model.displayGateVersion == (try store.secretsVersion()))
    }

    /// An older refresh whose read is overtaken by a newer one that publishes first is dropped: it never replaces the newer
    /// gate, and the gate holds the value stored between them.
    @Test func overtakenReadIsDropped() async throws {
        let (model, store, companyId, vault) = try await world()
        vault.holdNextRead()
        let older = Task { await model.refreshDisplayGates(force: true) }
        while !vault.isHeld { await Task.yield() }
        try store.setSecret(companyId: companyId, name: "KEY_2", value: Self.second, isTest: false, vault: vault.inner)
        await model.refreshDisplayGates(force: true)
        let published = model.displayGate(for: companyId)
        #expect(published.holds(Self.second))
        vault.release.signal()
        await older.value
        #expect(model.displayGate(for: companyId).fingerprint == published.fingerprint)
        #expect(model.displayGate(for: companyId).holds(Self.second))
    }
}
