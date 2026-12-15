import Testing
import Foundation
import GRDB
import Observation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G2 (spec §6.4): one observed display gate per company, fresh on every value change; no values read withholds all.
@MainActor @Suite(.scratch) struct DisplayGateFreshnessTests {
    static let value = "abcdef" + "123456"

    /// A vault that counts its reads.
    final class CountingVault: SecretVault, @unchecked Sendable {
        let inner = MemoryVault()
        private let lock = NSLock()
        private var count = 0
        var reads: Int { lock.withLock { count } }
        func set(companyId: String, name: String, value: String) throws { try inner.set(companyId: companyId, name: name, value: value) }
        func value(companyId: String, name: String) throws -> String? {
            lock.withLock { count += 1 }
            return try inner.value(companyId: companyId, name: name)
        }
        func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
        func nonInteractive() -> any SecretVault { self }
    }

    static func digest(_ store: Store, _ companyId: String, _ markdown: String) throws {
        try store.writer.write { db in
            try OwnerDigest(id: UUID().uuidString, companyId: companyId, periodStart: Date(timeIntervalSince1970: 0),
                            periodEnd: Date(timeIntervalSince1970: 86_400), markdown: markdown, createdAt: Date()).insert(db)
        }
    }

    @Test func valueStoredLaterWithholdsEverywhere() async throws {
        let w = try await WorkWorld.make()
        let item = try w.item("pay with \(Self.value)")
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/pay", body: "# Pay with \(Self.value)\n\nuse \(Self.value)\n",
                                knownValues: [])
        try Self.digest(w.store, w.company.id, "- pay with \(Self.value)")
        await w.model.selectCompany(w.company.id)
        w.model.select(.handbook)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        await hb.select("ops/pay")
        await w.model.digest.reload()
        await w.refresh()
        let before = w.model.displayGate(for: w.company.id)
        #expect(before.isRead)
        #expect(hb.blocks.contains { $0.markdown.contains(Self.value) }, "not a value yet")
        #expect(w.model.digest.rendered.map { String($0.characters).contains(Self.value) } == true)

        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        let fired = (title: B6Flag(), blocks: B6Flag(), digest: B6Flag())
        withObservationTracking { _ = hb.pageTitle } onChange: { fired.title.set() }
        withObservationTracking { _ = hb.blocks } onChange: { fired.blocks.set() }
        withObservationTracking { _ = w.model.digest.rendered } onChange: { fired.digest.set() }
        await w.refresh()

        let after = w.model.displayGate(for: w.company.id)
        #expect(after.fingerprint != before.fingerprint && after != before)
        #expect(fired.title.isSet && fired.blocks.isSet && fired.digest.isSet)
        #expect(!hb.blocks.contains { $0.markdown.contains(Self.value) || ($0.heading ?? "").contains(Self.value) })
        #expect(String(try #require(w.model.digest.rendered).characters) == DigestModel.withheld)
        #expect(after.line(item.title) == .withheldLine)
        let card = try #require(await w.model.refItemCard(itemId: item.id))
        #expect(card.shown(gate: w.model.displayGate(for: w.company.id), timeZone: .current).row.title.text == RefBodies.withheldLine)
    }

    @Test func unreadableWithholdsAll() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: MemoryVault())
        _ = try store.kbWrite(companyId: company.id, by: .owner, path: "ops/plain", body: "# Plain\n\nwords\n", knownValues: [])
        let model = AppModel(store: store, paths: paths, secretVault: UnreadableVault())
        model.refArchives = { _, _, _ in UnavailableArchiveReader() }
        model.navDefaults = TestDefaults.make("freshness")
        await model.load()
        await model.selectCompany(company.id)
        await model.tick(forceSnapshot: true)
        #expect(model.displayGate(for: company.id) == .unread)
        #expect(model.secretsBanner == AppModel.displayGateUnreadBanner)
        let hb = try #require(model.ensureHandbook())
        await hb.select("ops/plain")
        #expect(hb.pageTitle == RefBodies.withheldText)
        #expect(model.displayGate(for: company.id).show("plain") == .withheld)
    }

    /// A failed read never keeps the previous gate.
    @Test func failedReadDropsTheOldGate() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        let vault = ToggleVault()
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: vault)
        let model = AppModel(store: store, paths: paths, secretVault: vault)
        model.navDefaults = TestDefaults.make("freshness")
        await model.load()
        await model.selectCompany(company.id)
        #expect(model.displayGate(for: company.id).isRead)
        vault.locked = true
        await model.refreshDisplayGates(force: true)
        #expect(model.displayGate(for: company.id) == .unread)
        vault.locked = false
        await model.refreshDisplayGates(force: true)
        #expect(model.displayGate(for: company.id).isRead, "an unread gate is read again (Load secrets; or a poll after the backoff)")
        #expect(model.secretsBanner == nil)
    }

    /// G fix round 1 (minor): while a company's values can't be read, the vault is retried with a backoff, not on every poll;
    /// a forced read (Load secrets) and a value change still read at once.
    @Test func unreadVaultIsRetriedWithBackoff() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        let vault = ToggleVault()
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: vault)
        vault.locked = true
        let clock = BackoffClock()
        let model = AppModel(store: store, paths: paths, secretVault: vault, clock: { clock.now })
        model.navDefaults = TestDefaults.make("freshness-backoff")
        await model.load()
        await model.selectCompany(company.id)
        #expect(model.displayGate(for: company.id) == .unread)
        let tried = vault.tries
        for _ in 0..<5 { await model.tick(forceSnapshot: true) }
        #expect(vault.tries == tried, "no vault read per poll while unread")
        clock.now += AppModel.displayGateRetryMax + 1
        await model.tick(forceSnapshot: true)
        #expect(vault.tries > tried, "retried once the backoff has passed")
        let again = vault.tries
        await model.refreshDisplayGates(force: true)
        #expect(vault.tries > again, "Load secrets reads at once")
        vault.locked = false
        await model.refreshDisplayGates(force: true)
        #expect(model.displayGate(for: company.id).isRead)
    }

    @Test func quietPollReadsNoVault() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        let vault = CountingVault()
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: vault)
        let model = AppModel(store: store, paths: paths, secretVault: vault)
        model.navDefaults = TestDefaults.make("freshness")
        await model.load()
        await model.selectCompany(company.id)
        #expect(model.displayGate(for: company.id).isRead)
        let built = vault.reads
        #expect(built > 0)
        let token = model.displayGate(for: company.id).fingerprint
        for _ in 0..<10 { await model.tick(forceSnapshot: true) }
        #expect(vault.reads == built, "no vault read per quiet poll")
        #expect(model.displayGate(for: company.id).fingerprint == token)
    }

    @Test func companySetChangeRebuilds() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        #expect(w.model.displayGates.keys.sorted() == [w.company.id])
        let other = try w.store.createCompany(name: "Initech", goal: "Build", workspacesRoot: w.paths.workspaces)
        await w.refresh()
        #expect(Set(w.model.displayGates.keys) == [w.company.id, other.id])
        #expect(w.model.displayGate(for: other.id).isRead)
        #expect(w.model.displayGate(for: nil as EntityID?) == .unread && w.model.displayGate(for: "nope") == .unread)
    }

    @Test func handbookHasNoPrivateGate() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["Handbook/HandbookModel.swift", "Owner/DigestModel.swift"] {
            let text = DisplayLint.code(try String(contentsOf: root.appending(path: "Sources/BrahmaAppModel/\(name)"), encoding: .utf8))
            #expect(!text.contains("TextGate(") && !text.contains("knownSecretValues"), Comment(rawValue: name))
        }
    }
}

/// A vault that can be locked (every read throws) and unlocked.
final class ToggleVault: SecretVault, @unchecked Sendable {
    let inner = MemoryVault()
    private let lock = NSLock()
    private var isLocked = false
    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    func set(companyId: String, name: String, value: String) throws { try inner.set(companyId: companyId, name: name, value: value) }
    private var count = 0
    /// Every `value` call, failed or not.
    var tries: Int { lock.withLock { count } }
    func value(companyId: String, name: String) throws -> String? {
        lock.withLock { count += 1 }
        if locked { throw SecretError.vaultUnavailable }
        return try inner.value(companyId: companyId, name: name)
    }
    func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
    func nonInteractive() -> any SecretVault { self }
}

final class BackoffClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date {
        get { lock.withLock { t } }
        set { lock.withLock { t = newValue } }
    }
}
