#if canImport(Security)
import Foundation
import Security
import Testing
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaKeychain
@testable import BrahmaModel
import BrahmaService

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
    private var _attributeUpdates = false
    private var _beforeAdd: (@Sendable () -> Void)?

    var items: [Item] { get { lock.withLock { _items } } set { lock.withLock { _items = newValue } } }
    /// The accounts macOS asked the owner about, in order.
    var questions: [String] { lock.withLock { _questions } }
    /// How many of the next adds fail.
    var failAdds: Int { get { lock.withLock { _failAdds } } set { lock.withLock { _failAdds = newValue } } }
    /// The owner's answer: Allow (this one read), or Deny.
    var allow: Bool { get { lock.withLock { _allow } } set { lock.withLock { _allow = newValue } } }
    /// What reading attributes answers when not a success (a locked Keychain).
    var attributeStatus: OSStatus { get { lock.withLock { _attributeStatus } } set { lock.withLock { _attributeStatus = newValue } } }

    /// Whether an update of the attribute alone works for a build that did not add the item (Apple's source does not settle it).
    var attributeUpdates: Bool { get { lock.withLock { _attributeUpdates } } set { lock.withLock { _attributeUpdates = newValue } } }
    /// Runs once, when the next add begins: another process at work at the same time.
    var beforeAdd: (@Sendable () -> Void)? { get { lock.withLock { _beforeAdd } } set { lock.withLock { _beforeAdd = newValue } } }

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

        func update(service: String, account: String, data: Data?, generic: Data) -> OSStatus {
            keychain.lock.withLock {
                guard let i = keychain._items.firstIndex(where: { $0.account == account }) else { return errSecItemNotFound }
                guard keychain._items[i].builds.contains(build) || (data == nil && keychain._attributeUpdates) else { return errSecInteractionNotAllowed }
                if let data { keychain._items[i].data = data }
                keychain._items[i].generic = generic
                return errSecSuccess
            }
        }

        func add(service: String, account: String, data: Data, generic: Data?, access: KeychainItemAccess) throws -> OSStatus {
            if let other = keychain.beforeAdd { keychain.beforeAdd = nil; other() }
            return keychain.lock.withLock {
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
        #expect(throws: OwnerHashUnreadable.self) { try store.migrateAsOwner(for: p) }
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

/// The record's migration and two processes at once (final review A, its second reading).
@Suite(.scratch) struct KeychainInterruptionTests {
    /// Where macOS takes a change of the attribute alone, the item is never deleted: nothing can be lost half-way.
    @Test(arguments: [true, false]) func migratingPrefersAChangeInPlace(inPlace: Bool) throws {
        let d = try tempDir(), p = BrahmaPaths(home: d.appending(path: "home"), workspaces: d.appending(path: "ws"))
        let keychain = FakeKeychain(), hash = String(repeating: "e", count: 64)
        let store = KeychainOwnerKeyStore(items: keychain.program("app 1"))
        keychain.items = [.init(account: p.canonicalHomePath, data: Data(hash.utf8), generic: nil, builds: ["old app"], access: nil)]
        keychain.attributeUpdates = inPlace
        if inPlace { keychain.failAdds = 100 }   // an add would fail
        #expect(try store.migrateAsOwner(for: p))
        #expect(keychain.items.count == 1 && keychain.items[0].builds == [inPlace ? "old app" : "app 1"])
        #expect(keychain.items[0].data == Data(hash.utf8), "for a build from before the attribute")
        #expect(KeychainOwnerKeyStore(items: keychain.program("brahma 1")).hash(for: p) == hash); #expect(keychain.questions.count == 1)
    }

    /// Two loads at once: the other process has stored the same value when this one's add finds an item there.
    @Test func anEqualValueStoredMeanwhileIsNoLoss() throws {
        let keychain = FakeKeychain()
        @Sendable func vault(_ build: String) -> KeychainVault { KeychainVault(interactive: true, items: keychain.program(build)) { ["/x/\(build)"] } }
        for (other, loses) in [("a-value-1234567", false), ("another-value-1", true)] {
            keychain.items = []
            try vault("brahma 1").set(companyId: "c", name: "A_KEY", value: "a-value-1234567")
            keychain.beforeAdd = { try! vault("brahma 2").set(companyId: "c", name: "A_KEY", value: other) }
            let read = try #require(try vault("brahma 2").valueAsOwner(companyId: "c", name: "A_KEY"))
            #expect((read.problem != nil) == loses, "\(other): \(read.problem ?? "none")"); #expect(read.value == "a-value-1234567")
        }
    }

    /// The vault the engine and the command line get is one whose items are stored again after an Allow (`valueAsOwner`): a wrapper
    /// around it would turn that off without a word.
    @Test func theRealVaultStoresItsItemsAgain() throws {
        let d = try tempDir(), paths = BrahmaPaths(home: d.appending(path: "home"), workspaces: d.appending(path: "ws"))
        for interactive in [true, false] {
            let selection = try PlatformSecretVault.resolve(environment: [:], paths: paths, interactive: interactive)
            #expect(selection.kind == .keychain && selection.vault is any OwnedSecretVault)
        }
        // The one place `brahma` takes it from hands it on as it is.
        let cli = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/brahma/CLISupport.swift"), encoding: .utf8)
        let start = try #require(cli.range(of: "\nfunc resolvedSecretVault(")).lowerBound
        let body = cli[start..<(try #require(cli.range(of: "\n}\n", range: start..<cli.endIndex)).upperBound)]
        #expect(body.contains("throws -> any SecretVault {") && body.contains("let selection = try PlatformSecretVault.resolve("))
        #expect(body.hasSuffix("    return selection.vault\n}\n") && body.components(separatedBy: "return ").count == 2)
    }
}

/// Final review A item 2: one Allow is enough for every later read by the same build of `brahma`.
@Suite(.scratch) struct KeychainSecretItemTests {
    private struct World {
        let keychain = FakeKeychain(), path: String, company: Company

        init() throws {
            path = try tempDir().appending(path: "brahma.sqlite").path
            company = try Store(path: path, migrations: .apply).createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        }

        func vault(_ build: String, interactive: Bool = false) -> KeychainVault {
            KeychainVault(interactive: interactive, items: keychain.program(build)) { ["/x/\(build)"] }
        }

        /// A new process of `build`.
        func process() throws -> Store { try Store(path: path, migrations: .apply) }
    }

    @Test func oneAllowIsEnoughForTheBuild() throws {
        let w = try World()
        try w.process().setSecret(companyId: w.company.id, name: "A_KEY", value: "a-value-1234567", isTest: false, vault: w.vault("brahma 1"))
        let engine = try w.process()
        _ = try engine.reloadRedactorIfNeeded(vault: w.vault("brahma 2"), logFailures: false)
        #expect(engine.secretsHeld, "a rebuild is a stranger"); #expect(w.keychain.questions.isEmpty)
        // The owner presses Load secrets and answers Allow, once.
        #expect(try engine.ownerLoadSecrets(vault: w.vault("brahma 2", interactive: true)).failed.isEmpty)
        #expect(w.keychain.questions.count == 1)
        #expect(w.keychain.items.count == 1); #expect(w.keychain.items[0].access == .programs(["/x/brahma 2"], label: "Brahma secret A_KEY"))
        // A turn's `brahma mcp`, and the engine after a restart: no question, nothing held.
        for _ in 0..<2 {
            let fresh = try w.process()
            _ = try fresh.reloadRedactorIfNeeded(vault: w.vault("brahma 2"), logFailures: false)
            #expect(!fresh.secretsHeld); #expect(fresh.redactor.apply("a-value-1234567") == "[redacted A_KEY]")
        }
        // Pressed again: nothing to ask, and nothing stamped, so nothing reads again.
        let version = try engine.secretsVersion()
        #expect(try engine.ownerLoadSecrets(vault: w.vault("brahma 2", interactive: true)).failed.isEmpty)
        #expect(try engine.secretsVersion() == version); #expect(w.keychain.questions.count == 1)
    }

    /// An item this build reads already is left as it is.
    @Test func ownItemIsNotStoredAgain() throws {
        let w = try World(), vault = w.vault("brahma 1", interactive: true)
        try vault.set(companyId: w.company.id, name: "A_KEY", value: "a-value-1234567")
        w.keychain.failAdds = 100   // an add would fail
        let read = try #require(try vault.valueAsOwner(companyId: w.company.id, name: "A_KEY"))
        #expect(read.value == "a-value-1234567"); #expect(read.problem == nil); #expect(w.keychain.questions.isEmpty)
        #expect(try vault.valueAsOwner(companyId: w.company.id, name: "B_KEY") == nil)
    }

    /// The app's own read stores nothing again and stamps nothing: the engine keeps its item and is not put on hold.
    @Test func theAppsReadChangesNothingForTheEngine() throws {
        let w = try World()
        let engine = try w.process()
        try engine.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-value-1234567", isTest: false, vault: w.vault("brahma 1"))
        _ = try engine.reloadRedactorIfNeeded(vault: w.vault("brahma 1"), logFailures: false)
        let app = try w.process()
        #expect(try app.loadSecretsForDisplay(vault: w.vault("app 1", interactive: true)).failed.isEmpty)
        #expect(w.keychain.questions.count == 1); #expect(!app.secretsHeld)
        #expect(try engine.secretsReloadNeeded() == false, "the engine has nothing to read again")
        #expect(w.keychain.items[0].builds == ["brahma 1"], "still brahma's item")
        // Refused: the app withholds, as before, and the engine is not touched either.
        let denied = try w.process()
        w.keychain.allow = false
        #expect(try denied.loadSecretsForDisplay(vault: w.vault("app 1", interactive: true)).failed.map(\.name) == ["A_KEY"])
        #expect(denied.secretsHeld)
        #expect(throws: SecretError.secretsNotLoaded) { try denied.redactForEngine("a-value-1234567") }
        #expect(try engine.secretsReloadNeeded() == false)
    }

    /// The add is tried again; when it fails for good the value stays redacted in this process and the owner is told, by name,
    /// that it is gone from the Keychain.
    @Test func aFailedAddIsRetriedThenSaidLoudly() throws {
        let w = try World()
        try w.process().setSecret(companyId: w.company.id, name: "A_KEY", value: "a-value-1234567", isTest: false, vault: w.vault("brahma 1"))
        let engine = try w.process(), vault = w.vault("brahma 2", interactive: true)
        w.keychain.failAdds = 2
        #expect(try engine.ownerLoadSecrets(vault: vault).failed.isEmpty)
        #expect(w.keychain.items.count == 1)

        let next = try w.process()
        w.keychain.failAdds = 100
        let failed = try next.ownerLoadSecrets(vault: w.vault("brahma 3", interactive: true)).failed
        #expect(failed.map(\.name) == ["A_KEY"])
        #expect(failed[0].reason.contains("A_KEY") && failed[0].reason.contains("NO LONGER IN THE KEYCHAIN"), "\(failed[0].reason)")
        #expect(!failed[0].reason.contains("a-value-1234567"))
        #expect(next.secretsHeld)
        #expect(next.redactor.apply("a-value-1234567") == "[redacted A_KEY]", "still redacted here")
    }
}

/// The app saves through the bundled `brahma` (`HelperSecretVault`): what it stores is the engine's item from the start.
@Suite(.scratch) struct AppSavedSecretTests {
    /// The app and the engine on one database and one Keychain. The helper is `SecretHandoff` as the program `brahma 1`, the one
    /// the engine runs.
    private final class World: @unchecked Sendable {
        let keychain = FakeKeychain(), path: String, company: Company, paths: BrahmaPaths
        private let lock = NSLock()
        private var _launches: [OwnerHelper.Launch] = []
        private var _refusal: String?
        private var _before: (@Sendable () -> Void)?
        var launches: [OwnerHelper.Launch] { lock.withLock { _launches } }
        /// What the helper fails with, if it does.
        var refusal: String? { get { lock.withLock { _refusal } } set { lock.withLock { _refusal = newValue } } }
        /// Runs when the helper starts.
        var before: (@Sendable () -> Void)? { get { lock.withLock { _before } } set { lock.withLock { _before = newValue } } }

        /// `body` runs while the helper does, the `nth` time from now.
        func during(_ nth: Int = 1, _ body: @escaping @Sendable () throws -> Void) {
            let at = launches.count + nth
            before = { [self] in
                guard launches.count == at else { return }
                do { try body() } catch { Issue.record("\(error)") }
            }
        }

        init() throws {
            let root = try tempDir()
            path = root.appending(path: "brahma.sqlite").path
            paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
            company = try Store(path: path, migrations: .apply).createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        }

        func vault(_ build: String, interactive: Bool = false) -> KeychainVault {
            KeychainVault(interactive: interactive, items: keychain.program(build)) { ["/x/\(build)"] }
        }

        func appVault(interactive: Bool = false, environment: [String: String] = ["HOME": "/h", "USER": "u", "MY_TOKEN": "t"]) -> HelperSecretVault {
            HelperSecretVault(reading: vault("app 1", interactive: interactive),
                              helper: OwnerHelper(program: URL(fileURLWithPath: "/usr/bin/true"), paths: paths, environment: environment) { [self] launch in
                lock.withLock { _launches.append(launch) }
                before?()
                if let refusal { return refusal }
                do {
                    let input = Pipe()
                    try input.fileHandleForWriting.write(contentsOf: launch.input)
                    try input.fileHandleForWriting.close()
                    try SecretHandoff.read(from: input.fileHandleForReading).perform(vault: vault("brahma 1", interactive: true))
                    return nil
                } catch { return "\(error)" }
            })
        }

        func process() throws -> Store { try Store(path: path, migrations: .apply) }

        /// The engine's process, its secrets read in the background.
        func engine() throws -> Store {
            let store = try process()
            _ = try store.reloadRedactorIfNeeded(vault: vault("brahma 1"), logFailures: false)
            return store
        }
    }

    private static let value = "a-value-1234567"

    @Test func aSecretSavedInTheAppIsTheEnginesWithoutAQuestion() throws {
        let w = try World(), app = try w.process(), vault = w.appVault(interactive: true)
        // An item an earlier app stored itself is replaced by the next save.
        try w.vault("app 0").set(companyId: w.company.id, name: "A_KEY", value: "the-older-value")
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: Self.value, isTest: false, vault: vault)
        #expect(w.keychain.items.count == 1 && w.keychain.items[0].builds == ["brahma 1"])
        let engine = try w.engine()
        #expect(!engine.secretsHeld); #expect(engine.redactor.apply(Self.value) == "[redacted A_KEY]")

        // The app hides it too, in what it stores and in what it shows, though it can't read the item.
        #expect(app.redactor.apply(Self.value) == "[redacted A_KEY]", "at once")
        _ = try app.reloadRedactorIfNeeded(vault: w.appVault(), logFailures: false)
        #expect(!app.secretsHeld); #expect(try app.redact("x \(Self.value)") == "x [redacted A_KEY]")
        #expect(try app.knownSecretValues(companyId: w.company.id, vault: w.appVault()).map(\.value) == [Self.value])
        #expect(throws: SecretError.needsPermission) { try w.appVault().value(companyId: w.company.id, name: "A_KEY") }

        // Replaced and removed the same way.
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-second-value-12", isTest: false, vault: vault)
        _ = try app.reloadRedactorIfNeeded(vault: w.appVault(), logFailures: false)
        #expect(app.redactor.apply("a-second-value-12") == "[redacted A_KEY]" && !app.secretsHeld)
        #expect(try w.vault("brahma 1").value(companyId: w.company.id, name: "A_KEY") == "a-second-value-12")
        try app.deleteSecret(companyId: w.company.id, name: "A_KEY", vault: vault)
        #expect(w.keychain.items.isEmpty); #expect(try app.secrets(companyId: w.company.id).isEmpty)
        #expect(w.keychain.questions.isEmpty)
    }

    @Test func pushCredentialsSavedInTheAppAreTheEnginesWithoutAQuestion() throws {
        let w = try World(), app = try w.process(), vault = w.appVault(interactive: true)
        try w.vault("app 0").set(companyId: OwnerCredential.scope, name: OwnerCredential.ntfyToken, value: "older")
        try PushSettings.setNtfy(store: app, vault: vault, topic: "alerts", server: nil, token: "tk_abcdef123")
        let engine = try w.process()
        #expect(try PushChannels.make(prefs: engine.ownerPrefs(), vault: w.vault("brahma 1")) != nil)
        #expect(try OwnerCredential.readOwnerCredential(w.vault("brahma 1"), OwnerCredential.ntfyToken)?.hasSuffix("tk_abcdef123") == true)
        try PushSettings.setPushover(store: app, vault: vault, appToken: "app-token-1", userKey: "user-key-1")
        #expect(try PushChannels.make(prefs: engine.ownerPrefs(), vault: w.vault("brahma 1")) != nil)
        #expect(w.keychain.items.count == 2 && w.keychain.items.allSatisfy { $0.builds == ["brahma 1"] })
        try PushSettings.turnOff(store: app, vault: vault)
        #expect(w.keychain.items.isEmpty); #expect(w.keychain.questions.isEmpty)
    }

    /// The value is in the helper's standard input and nowhere else, and the helper gets the engine's small environment.
    @Test func theValueIsOnlyOnStandardInput() throws {
        let w = try World(), app = try w.process()
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: Self.value, isTest: false, vault: w.appVault())
        let launch = try #require(w.launches.first)
        #expect(w.launches.count == 1 && launch.arguments == ["secret", "handoff"] && launch.program == "/usr/bin/true")
        #expect(Set(launch.environment.keys) == ["PATH", "HOME", "BRAHMA_HOME"], "\(launch.environment.keys)")
        #expect(!launch.environment.values.contains { $0.contains(Self.value) })
        #expect(String(decoding: launch.input, as: UTF8.self).contains(Self.value))
        #expect(launch.timeout <= 60)
    }

    /// Nothing is lost when the helper fails: the old item, the row and the settings stay, and the reason is said.
    @Test func aFailedHelperChangesNothing() throws {
        let w = try World(), app = try w.process(), vault = w.appVault(interactive: true)
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: Self.value, isTest: false, vault: vault)
        try PushSettings.setNtfy(store: app, vault: vault, topic: "alerts", server: nil, token: "tk_abcdef123")
        let (row, prefs) = (try #require(try app.secrets(companyId: w.company.id).first), try app.ownerPrefs())
        w.refusal = "owner key missing"
        for attempt in [{ try app.setSecret(companyId: w.company.id, name: "A_KEY", value: "another-value-1", isTest: true, vault: vault) },
                        { try app.setSecret(companyId: w.company.id, name: "B_KEY", value: "another-value-1", isTest: false, vault: vault) },
                        { try app.deleteSecret(companyId: w.company.id, name: "A_KEY", vault: vault) },
                        { try PushSettings.setNtfy(store: app, vault: vault, topic: "other", server: nil, token: "tk_other") },
                        { try PushSettings.setPushover(store: app, vault: vault, appToken: "a", userKey: "u") }] {
            #expect(throws: SecretError.vaultFailed("owner key missing")) { try attempt() }
        }
        #expect(try app.secrets(companyId: w.company.id).map(\.updatedAt) == [row.updatedAt]); #expect(try app.ownerPrefs() == prefs)
        #expect(try w.vault("brahma 1").value(companyId: w.company.id, name: "A_KEY") == Self.value)
        #expect(w.keychain.items.count == 2); #expect(w.keychain.questions.isEmpty)
        #expect(app.redactor.apply(Self.value) == "[redacted A_KEY]")

        // A program the installer would refuse, or none, is not started at all.
        let started = w.launches.count
        for program in [nil, w.paths.workspaces.appending(path: "brahma")] {
            let helper = OwnerHelper(program: program, paths: w.paths, environment: [:]) { _ in Issue.record("started"); return nil }
            #expect(throws: SecretError.self) { try HelperSecretVault(reading: MemoryVault(), helper: helper).set(companyId: "c", name: "A_KEY", value: "v") }
        }
        #expect(w.launches.count == started)
    }

    /// A secret an agent asked for, saved over an item the app can't read: no question, and a lost decision undoes it.
    @Test func providingOverAnItemOfTheEnginesAsksNothing() throws {
        let w = try World(), app = try w.process(), vault = w.appVault(interactive: true)
        try w.vault("brahma 1").set(companyId: w.company.id, name: "A_KEY", value: "left-by-the-engine")
        let ceo = try w.process().hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        let ask = try w.engine().requestSecret(companyId: w.company.id, agentId: ceo.id, name: "A_KEY", reason: "r", test: false).ask
        w.refusal = "no"
        #expect(throws: SecretError.self) { try app.provideSecret(askId: ask.id, value: Self.value, isTest: false, vault: vault, owner: .test) }
        #expect(try app.ask(id: ask.id)?.status.isPending == true)
        w.refusal = nil
        #expect(try app.provideSecret(askId: ask.id, value: Self.value, isTest: false, vault: vault, owner: .test).status == .approved)
        #expect(w.keychain.questions.isEmpty); #expect(app.redactor.apply(Self.value) == "[redacted A_KEY]")
        _ = try app.reloadRedactorIfNeeded(vault: w.appVault(), logFailures: false)
        #expect(!app.secretsHeld); #expect(try !w.engine().secretsHeld)
    }

    /// The helper runs with no transaction open, so another process writes meanwhile; a request that is gone when it returns is
    /// said, and what was stored is removed again, or, over a secret that was there, stays and is read by everyone.
    @Test(arguments: [false, true]) func theHelperHoldsNoWriteAndALostRequestIsSaid(existed: Bool) throws {
        let w = try World(), app = try w.process(), other = try w.process(), vault = w.appVault()
        let ceo = try other.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        let ask = try w.engine().requestSecret(companyId: w.company.id, agentId: ceo.id, name: "A_KEY", reason: "r", test: false).ask
        if existed { try other.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-first-value-12", isTest: false, vault: w.vault("brahma 1")) }
        let engine = try w.engine()
        // The write that must go through while the helper runs is the one that takes the request away.
        w.during { _ = try other.ownerDecide(askId: ask.id, approve: false, owner: .test) }
        let lost = #expect(throws: WorkError.self) { try app.provideSecret(askId: ask.id, value: Self.value, isTest: true, vault: vault, owner: .test) }
        #expect(lost?.message == "\(ask.ref) is already rejected. " + (existed ? "The secret A_KEY was replaced by the value you entered"
                                                                             : "The value you entered for A_KEY was removed again"))
        #expect(try w.vault("brahma 1").value(companyId: w.company.id, name: "A_KEY") == (existed ? Self.value : nil))
        #expect(try app.secrets(companyId: w.company.id).map(\.isTest) == (existed ? [false] : []))
        guard existed else { return }
        #expect(app.redactor.apply(Self.value) == "[redacted A_KEY]")
        #expect(try engine.secretsReloadNeeded(), "the engine reads the new value")
        _ = try engine.reloadRedactorIfNeeded(vault: w.vault("brahma 1"), logFailures: false)
        #expect(engine.redactor.apply(Self.value) == "[redacted A_KEY]"); #expect(w.keychain.questions.isEmpty)
    }

    /// A secret of that name stored by someone else while the helper ran: the vault holds one of the two, so nobody is told a
    /// value, the request stays open, and the app reads the secret again.
    @Test func aSecretStoredMeanwhileIsNotClaimed() throws {
        let w = try World(), app = try w.process(), other = try w.process()
        let ceo = try other.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        let ask = try w.engine().requestSecret(companyId: w.company.id, agentId: ceo.id, name: "A_KEY", reason: "r", test: false).ask
        w.during { [w] in try other.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-first-value-12", isTest: false, vault: w.vault("brahma 1")) }
        let lost = #expect(throws: WorkError.self) { try app.provideSecret(askId: ask.id, value: Self.value, isTest: false, vault: w.appVault(), owner: .test) }
        #expect(lost?.message.contains("A_KEY was also stored by someone else meanwhile: set it again") == true, "\(lost?.message ?? "")")
        #expect(try app.ask(id: ask.id)?.status.isPending == true); #expect(try app.secretsReloadNeeded())
        #expect(app.redactor.cachedValues().isEmpty)
    }

    /// A human task's secrets go the same way: all of them are stored before the write, and all are removed when it is lost.
    @Test func aHumanTaskHoldsNoWriteEither() throws {
        let w = try World(), app = try w.process(), other = try w.process(), vault = w.appVault()
        let ceo = try other.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        func task() throws -> Ask { try other.requestHumanTask(companyId: w.company.id, by: ceo.id, template: .stripeTestKeys, reason: "r").ask }
        let first = try task()
        w.during(2) { [w] in _ = try other.declineHumanTask(companyId: w.company.id, askId: first.id, note: "no", owner: .test) }
        let lost = #expect(throws: WorkError.self) {
            try app.completeHumanTask(companyId: w.company.id, askId: first.id, values: HumanTaskTests.stripeValues, vault: vault, owner: .test)
        }
        #expect(lost?.message.hasPrefix("\(first.ref) is already rejected. The value you entered for STRIPE_TEST_") == true, "\(lost?.message ?? "")")
        #expect(w.keychain.items.isEmpty); #expect(try app.secrets(companyId: w.company.id).isEmpty)
        w.during { _ = try other.createCompany(name: "Other", goal: "g", workspacesRoot: try tempDir()) }
        let done = try app.completeHumanTask(companyId: w.company.id, askId: try task().id, values: HumanTaskTests.stripeValues, vault: vault, owner: .test)
        #expect(done.status == .answered); #expect(try app.secrets(companyId: w.company.id).count == 2); #expect(w.keychain.items.count == 2)
        #expect(app.redactor.apply(HumanTaskTests.stripeValues.values.joined(separator: " ")).contains("_test_51") == false)
    }

    /// An answer that can't be written puts back the value this store holds for the secret as it is now, and never an older
    /// one: what the command line set since stays replaced, and the owner is told.
    @Test(arguments: [false, true]) func anUndoneSavePutsNoOlderValueBack(changedSince: Bool) throws {
        let w = try World(), app = try w.process(), other = try w.process(), vault = w.appVault(), first = "a-first-value-12"
        let ceo = try other.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        let ask = try w.engine().requestSecret(companyId: w.company.id, agentId: ceo.id, name: "A_KEY", reason: "r", test: false).ask
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: first, isTest: false, vault: vault)
        if changedSince { try other.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-second-value-1", isTest: false, vault: w.vault("brahma 1")) }
        try other.writer.write { db in try db.execute(sql: "CREATE TRIGGER noAnswer BEFORE UPDATE ON ask BEGIN SELECT RAISE(ABORT, 'no answer today'); END") }
        let failed = #expect(throws: (any Error).self) { try app.provideSecret(askId: ask.id, value: Self.value, isTest: false, vault: vault, owner: .test) }
        let said = "\(try #require(failed))"
        #expect(said.contains("no answer today"), "\(said)")
        #expect(said.contains("The secret A_KEY was replaced by the value you entered") == changedSince, "\(said)")
        #expect(try w.vault("brahma 1").value(companyId: w.company.id, name: "A_KEY") == (changedSince ? Self.value : first))
        #expect(w.keychain.questions.isEmpty)
    }

    enum Undoing: CaseIterable { case lostRequest, newSecret, replacedSecret }

    /// `brahma secret set` of the same name while the helper removes or puts back what the app stored: its value is gone and
    /// its row stays, so the owner is told to set the secret again, never that all is as it was.
    @Test(arguments: Undoing.allCases) func aSecretStoredDuringTheUndoIsSaid(_ undoing: Undoing) throws {
        let w = try World(), app = try w.process(), other = try w.process(), vault = w.appVault()
        let ceo = try other.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "haiku")
        let ask = try w.engine().requestSecret(companyId: w.company.id, agentId: ceo.id, name: "A_KEY", reason: "r", test: false).ask
        if undoing == .replacedSecret { try app.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-first-value-12", isTest: false, vault: vault) }
        if undoing != .lostRequest {
            try other.writer.write { db in try db.execute(sql: "CREATE TRIGGER noAnswer BEFORE UPDATE ON ask BEGIN SELECT RAISE(ABORT, 'no answer today'); END") }
        }
        let started = w.launches.count
        w.before = { [w] in
            do {
                switch w.launches.count - started {
                case 1 where undoing == .lostRequest: _ = try other.ownerDecide(askId: ask.id, approve: false, owner: .test)
                case 2: try other.setSecret(companyId: w.company.id, name: "A_KEY", value: "a-second-value-1", isTest: false, vault: w.vault("brahma 1"))
                default: break
                }
            } catch { Issue.record("\(error)") }
        }
        let failed = #expect(throws: WorkError.self) { try app.provideSecret(askId: ask.id, value: Self.value, isTest: false, vault: vault, owner: .test) }
        #expect(w.launches.count == started + 2)
        let said = failed?.message ?? ""
        #expect(said.contains(undoing == .lostRequest ? "is already rejected" : "no answer today"), "\(said)")
        #expect(said.hasSuffix("The secret A_KEY was also stored by someone else meanwhile: set it again to be sure of its value"), "\(said)")
        #expect(!said.contains("removed again"), "\(said)")
        #expect(try app.secrets(companyId: w.company.id).count == 1); #expect(app.redactor.cachedValues().isEmpty)
    }

    /// A load that began before the save, and installs what it started from, does not lose the saved value.
    @Test func aLoadUnderWayKeepsTheSavedValue() throws {
        let w = try World(), app = try w.process()
        let ticket = app.redactor.beginLoad()
        try app.setSecret(companyId: w.company.id, name: "A_KEY", value: Self.value, isTest: false, vault: w.appVault())
        let other = Redactor.Loaded(name: "B_KEY", updatedAt: .distantPast, value: "another-value-1")
        _ = try app.redactor.install(loaded: ["\(w.company.id):B_KEY": other], failed: [], version: "0:", ticket: ticket)
        #expect(app.redactor.apply("\(Self.value) another-value-1") == "[redacted A_KEY] [redacted B_KEY]", "at once, before any other load")
        _ = try app.reloadRedactorIfNeeded(vault: w.appVault(), logFailures: false)
        #expect(!app.secretsHeld); #expect(app.redactor.apply(Self.value) == "[redacted A_KEY]")
        // Once loaded it is an ordinary value: a removal drops it.
        try app.deleteSecret(companyId: w.company.id, name: "A_KEY", vault: w.appVault())
        _ = try app.reloadRedactorIfNeeded(vault: w.appVault(), logFailures: false)
        #expect(app.redactor.apply(Self.value) == Self.value)
    }

    /// After the owner allows the app's own read, the app's gates use it: the item itself stays closed to the app.
    @Test func anAllowedReadOpensTheAppsDisplay() throws {
        let w = try World(), app = try w.process()
        try w.process().setSecret(companyId: w.company.id, name: "A_KEY", value: Self.value, isTest: false, vault: w.vault("brahma 1"))
        #expect(throws: SecretError.needsPermission) { try app.knownSecretValues(companyId: w.company.id, vault: w.appVault()) }
        #expect(try app.loadSecretsForDisplay(vault: w.appVault(interactive: true)).failed.isEmpty)
        #expect(w.keychain.questions.count == 1)
        #expect(try app.knownSecretValues(companyId: w.company.id, vault: w.appVault()).map(\.value) == [Self.value])
        #expect(try app.allKnownSecretValues(companyId: w.company.id, vault: w.appVault().nonInteractive()).map(\.value) == [Self.value])
        #expect(w.keychain.questions.count == 1)
        // Changed elsewhere since: what the app holds is not the value any more.
        try w.engine().setSecret(companyId: w.company.id, name: "A_KEY", value: "a-second-value-12", isTest: false, vault: w.vault("brahma 1"))
        #expect(throws: SecretError.needsPermission) { try app.knownSecretValues(companyId: w.company.id, vault: w.appVault()) }
    }

    /// Load secrets covers the phone alerts' credentials: one Allow, then they are `brahma`'s.
    @Test func loadSecretsTakesOverPushCredentials() throws {
        let w = try World(), engine = try w.engine()
        try PushSettings.setNtfy(store: engine, vault: w.vault("app 0"), topic: "alerts", server: nil, token: "tk_abcdef123")
        #expect(throws: PushError.credentialUnavailable(OwnerCredential.ntfyToken)) {
            try PushChannels.make(prefs: engine.ownerPrefs(), vault: w.vault("brahma 1"))
        }
        w.keychain.allow = false
        let denied = try engine.ownerLoadSecrets(vault: w.vault("brahma 1", interactive: true))
        #expect(denied.failed.map(\.name) == [OwnerCredential.ntfyToken]); #expect(!engine.secretsHeld, "no agent waits for it")
        #expect(try engine.unreadAlertCredentials(vault: w.vault("brahma 1", interactive: true)) == [OwnerCredential.ntfyToken], "never asks")
        w.keychain.allow = true
        for _ in 0..<2 { #expect(try engine.ownerLoadSecrets(vault: w.vault("brahma 1", interactive: true)).failed.isEmpty) }
        #expect(w.keychain.questions.count == 2, "one Deny, one Allow, and none after it")
        #expect(try engine.unreadAlertCredentials(vault: w.vault("brahma 1")).isEmpty)
        #expect(try PushChannels.make(prefs: engine.ownerPrefs(), vault: w.vault("brahma 1")) != nil)
    }

    /// What the helper stores at all: a company's secret, or one of the phone alerts' credentials.
    @Test func theHandoffTakesOnlyWhatTheCommandLineWould() throws {
        let vault = MemoryVault()
        for (scope, name, value) in [("owner", "A_KEY", "v"), ("a:b", "A_KEY", "v"), ("", "A_KEY", "v"), ("c1", "a key", "v"),
                                     ("c1", "PATH", "v"), ("c1", "A_KEY", "")] {
            #expect(throws: SecretError.self, "\(scope) \(name)") { try SecretHandoff(.set, scope: scope, name: name, value: value).perform(vault: vault) }
        }
        for (scope, name) in [("c1", "A_KEY"), ("c1", Provider.anthropicKeyName), ("owner", OwnerCredential.ntfyToken)] {
            try SecretHandoff(.set, scope: scope, name: name, value: "v").perform(vault: vault)
            #expect(try vault.value(companyId: scope, name: name) == "v")
        }
        #expect(throws: SecretError.self) { try SecretHandoff(.set, scope: "c1", name: "A_KEY", value: String(repeating: "v", count: 1 << 20)).encoded() }
    }
}
#endif
