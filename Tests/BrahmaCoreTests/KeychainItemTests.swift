#if canImport(Security)
import Foundation
import Security
import Testing
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaKeychain

/// A stand-in for the login Keychain with the rules of Apple's published source (`KeychainItems`): an item's data is given
/// without a question only to the build that added it; attributes, deletion and adding are open to every program of the user.
final class FakeKeychain: @unchecked Sendable {
    struct Item { var account: String, data: Data, generic: Data?, builds: Set<String>, access: KeychainItemAccess? }
    private let lock = NSLock()
    private var _items: [Item] = []
    private var _questions: [String] = []
    private var _failAdds = 0
    private var _allow = true
    private var _attributeStatus = errSecSuccess

    var items: [Item] { get { lock.withLock { _items } } set { lock.withLock { _items = newValue } } }
    /// The accounts macOS asked the owner about, in order.
    var questions: [String] { lock.withLock { _questions } }
    /// How many of the next adds fail.
    var failAdds: Int { get { lock.withLock { _failAdds } } set { lock.withLock { _failAdds = newValue } } }
    /// The owner's answer: Allow (this one read), or Deny.
    var allow: Bool { get { lock.withLock { _allow } } set { lock.withLock { _allow = newValue } } }
    /// What reading attributes answers when not a success (a locked Keychain).
    var attributeStatus: OSStatus { get { lock.withLock { _attributeStatus } } set { lock.withLock { _attributeStatus = newValue } } }

    func program(_ build: String) -> any KeychainItems { Program(keychain: self, build: build) }

    private struct Program: KeychainItems {
        let keychain: FakeKeychain, build: String

        func attributes(service: String, account: String) -> (status: OSStatus, items: [KeychainItemAttributes]) {
            guard keychain.attributeStatus == errSecSuccess else { return (keychain.attributeStatus, []) }
            let found = keychain.items.filter { $0.account == account }
            return (found.isEmpty ? errSecItemNotFound : errSecSuccess, found.map { KeychainItemAttributes(generic: $0.generic) })
        }

        func data(service: String, account: String, interactive: Bool) -> (status: OSStatus, data: Data?) {
            guard let item = keychain.items.first(where: { $0.account == account }) else { return (errSecItemNotFound, nil) }
            if item.builds.contains(build) { return (errSecSuccess, item.data) }
            guard interactive else { return (errSecInteractionNotAllowed, nil) }
            keychain.lock.withLock { keychain._questions.append(account) }
            return keychain.allow ? (errSecSuccess, item.data) : (errSecUserCanceled, nil)
        }

        func update(service: String, account: String, data: Data, generic: Data) -> OSStatus {
            keychain.lock.withLock {
                guard let i = keychain._items.firstIndex(where: { $0.account == account }) else { return errSecItemNotFound }
                guard keychain._items[i].builds.contains(build) else { return errSecInteractionNotAllowed }
                keychain._items[i].data = data
                keychain._items[i].generic = generic
                return errSecSuccess
            }
        }

        func add(service: String, account: String, data: Data, generic: Data?, access: KeychainItemAccess) throws -> OSStatus {
            keychain.lock.withLock {
                if keychain._failAdds > 0 { keychain._failAdds -= 1; return errSecNotAvailable }
                guard !keychain._items.contains(where: { $0.account == account }) else { return errSecDuplicateItem }
                keychain._items.append(Item(account: account, data: data, generic: generic, builds: [build], access: access))
                return errSecSuccess
            }
        }

        func validate(_ access: KeychainItemAccess) throws {
            if case .programs(let paths, _) = access, paths.isEmpty { throw SecretError.vaultUnavailable }
        }

        func remove(service: String, account: String) -> (status: OSStatus, found: Bool) {
            keychain.lock.withLock {
                let n = keychain._items.count
                keychain._items.removeAll { $0.account == account }
                return (errSecSuccess, keychain._items.count < n)
            }
        }
    }
}

/// Final review A item 1: the owner key's hash, read from an attribute.
@Suite(.scratch) struct KeychainOwnerItemTests {
    private func home() throws -> BrahmaPaths {
        let d = try tempDir()
        return BrahmaPaths(home: d.appending(path: "home"), workspaces: d.appending(path: "ws"))
    }

    /// The app makes the key; the service, and every rebuild of either, verifies it, and nothing ever asks.
    @Test func everyBuildVerifiesWithoutAQuestion() throws {
        let p = try home(), keychain = FakeKeychain()
        try OwnerKey.create(paths: p, store: KeychainOwnerKeyStore(items: keychain.program("app 1")))
        for build in ["app 1", "brahma 1", "app 2", "brahma 2"] {
            #expect(OwnerKey.check(paths: p, store: KeychainOwnerKeyStore(items: keychain.program(build))) == .valid, "\(build)")
        }
        // A rebuilt app replaces the key: still one item, which every build reads.
        let first = keychain.items[0].generic
        try OwnerKey.create(paths: p, store: KeychainOwnerKeyStore(items: keychain.program("app 2")), rotate: true)
        #expect(keychain.items.count == 1); #expect(keychain.items[0].generic != first)
        #expect(keychain.items[0].data == keychain.items[0].generic, "the data too, for a build from before the attribute")
        #expect(OwnerKey.verify(paths: p, store: KeychainOwnerKeyStore(items: keychain.program("brahma 2"))))
        #expect(keychain.questions.isEmpty)
    }

    /// An item an earlier build wrote (its hash in the data only).
    private func oldItem(_ p: BrahmaPaths, _ hash: String) -> FakeKeychain.Item {
        .init(account: p.canonicalHomePath, data: Data(hash.utf8), generic: nil, builds: ["old app"], access: nil)
    }

    /// An old item reads as unreadable, without a question; the owner's action reads it once and stores THAT hash, so a
    /// replaced `owner.key` is not blessed.
    @Test func oldItemIsMigratedOnceWithItsOwnHash() throws {
        let p = try home(), keychain = FakeKeychain()
        let store = KeychainOwnerKeyStore(items: keychain.program("app 1"))
        try OwnerKey.create(paths: p, store: store)
        let hash = try #require(store.hash(for: p))
        keychain.items = [oldItem(p, hash)]
        #expect(OwnerKey.check(paths: p, store: store) == .unreadable(KeychainOwnerKeyStore.oldForm))
        #expect(store.hash(for: p) == nil)
        #expect(keychain.questions.isEmpty, "no read outside the owner's action asks")
        // Someone replaced the file meanwhile.
        let real = try Data(contentsOf: OwnerKey.url(paths: p))
        try Data((String(repeating: "ab", count: 32) + "\n").utf8).write(to: OwnerKey.url(paths: p))
        #expect(try store.migrateAsOwner(for: p))
        #expect(keychain.questions.count == 1)
        #expect(store.reading(for: p) == .hash(hash), "the hash that was stored")
        #expect(OwnerKey.check(paths: p, store: store) == .invalid, "the replaced file does not verify")
        try real.write(to: OwnerKey.url(paths: p))
        #expect(OwnerKey.verify(paths: p, store: KeychainOwnerKeyStore(items: keychain.program("brahma 2"))))
        #expect(try store.migrateAsOwner(for: p) == false); #expect(keychain.questions.count == 1)
    }

    @Test func refusedOrFailedMigrationLosesNothingItCanKeep() throws {
        let p = try home(), keychain = FakeKeychain(), hash = String(repeating: "c", count: 64)
        let store = KeychainOwnerKeyStore(items: keychain.program("app 1"))
        keychain.items = [oldItem(p, hash)]
        keychain.allow = false
        #expect(throws: OwnerKeyError.self) { try store.migrateAsOwner(for: p) }
        #expect(keychain.items.count == 1); #expect(keychain.items[0].generic == nil, "left as it was")
        keychain.allow = true
        keychain.failAdds = 2   // the add is tried again
        #expect(try store.migrateAsOwner(for: p))
        #expect(store.hash(for: p) == hash)
    }

    /// Exactly one item, and an attribute of exactly a hash's form: everything else is a mismatch, not "can't be read".
    @Test func anythingButOneWellFormedHashIsAMismatch() throws {
        let p = try home(), keychain = FakeKeychain(), hash = String(repeating: "d", count: 64)
        let store = KeychainOwnerKeyStore(items: keychain.program("app 1"))
        #expect(store.reading(for: p) == .missing)
        func item(_ generic: String) -> FakeKeychain.Item {
            .init(account: p.canonicalHomePath, data: Data(hash.utf8), generic: Data(generic.utf8), builds: ["app 1"], access: nil)
        }
        keychain.items = [item(hash)]
        #expect(store.reading(for: p) == .hash(hash))
        for bad in [String(hash.dropLast()), hash + "d", hash.uppercased(), hash + "\n", String(repeating: "g", count: 64), "x"] {
            keychain.items = [item(bad)]
            #expect(store.reading(for: p) == .invalid, "\(bad)")
        }
        keychain.items = [item(hash), item(hash)]
        #expect(store.reading(for: p) == .invalid, "two items, even alike")
        #expect(throws: OwnerKeyError.cannotWrite(KeychainOwnerKeyStore.twoRecords)) { try store.setHash(hash, for: p) }
        #expect(try store.migrateAsOwner(for: p) == false)
        keychain.attributeStatus = errSecInteractionNotAllowed
        guard case .unreadable = store.reading(for: p) else { Issue.record("a locked Keychain says nothing about the key"); return }
        #expect(keychain.questions.isEmpty)
    }

    /// `brahma owner init` never makes a new key over a record it can't read or that does not fit.
    @Test func initNeedsProofOverARecordItCannotUse() throws {
        let p = try home(), keychain = FakeKeychain()
        let store = KeychainOwnerKeyStore(items: keychain.program("brahma 1"))
        keychain.items = [oldItem(p, String(repeating: "e", count: 64))]
        #expect(throws: OwnerKeyError.proofRequired) { try OwnerKey.initForCLI(paths: p, store: store, rotate: false) }
        keychain.items[0].generic = Data("junk".utf8)
        #expect(throws: OwnerKeyError.proofRequired) { try OwnerKey.initForCLI(paths: p, store: store, rotate: false) }
        #expect(!OwnerKey.exists(paths: p))
    }
}
#endif
