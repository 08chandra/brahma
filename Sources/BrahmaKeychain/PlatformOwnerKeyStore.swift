import Foundation
import BrahmaCore
#if canImport(Security)
import Security
#endif

/// The owner-key hash store for this platform: the Keychain on macOS, a 0600 hash file elsewhere. The environment
/// variable `BRAHMA_OWNER_KEY_STORE=file` selects a 0600 file in the data home instead (dev/demo/test homes only).
public enum PlatformOwnerKeyStore {
    public static let environmentVariable = "BRAHMA_OWNER_KEY_STORE"

    public struct Refusal: Error, CustomStringConvertible {
        public let description: String
    }

    public struct Selection {
        public let store: any OwnerKeyStore
        /// One line for stderr when a non-production store is in use.
        public let warning: String?
    }

    /// The account's default data home (`EngineUserHome`: no variable moves it); nil when the account's home is unknown.
    public static var accountDefaultHome: URL? { EngineUserHome.live.defaultDataHome }

    /// Chooses the store for this process. Unset means the platform store. `file` means `HomeFileOwnerKeyStore`, and
    /// is REFUSED when the canonical data home is the default home, so production can never run on it. Any other
    /// value is refused.
    public static func resolve(environment: [String: String], paths: BrahmaPaths,
                               defaultHome: URL? = PlatformOwnerKeyStore.accountDefaultHome) throws -> Selection {
        guard let value = environment[environmentVariable] else { return Selection(store: platformStore(), warning: nil) }
        guard value == "file" else {
            throw Refusal(description: "\(environmentVariable)=\(value) is not supported (only 'file'; unset it to use the Keychain)")
        }
        if let why = testStoreRefusal("\(environmentVariable)=file", paths: paths, defaultHome: defaultHome) {
            throw Refusal(description: why)
        }
        return Selection(store: HomeFileOwnerKeyStore(),
                         warning: "warning: \(environmentVariable)=file stores the hash in \(paths.home.path)/owner/keyhash, not the Keychain (dev/demo only)")
    }

    /// Why `setting`, a store for temp and demo homes, may not be used with `paths`, or nil: never for the default data home,
    /// nor while it is not known which one that is.
    static func testStoreRefusal(_ setting: String, paths: BrahmaPaths, defaultHome: URL?) -> String? {
        guard let defaultHome else { return "\(setting) is for temp/demo data homes only; refusing: \(EngineUserHome.unreadable)" }
        return defaultHomeIdentity(paths: paths, defaultHome: defaultHome).map {
            "\(setting) is for temp/demo data homes only; refusing for the default data home \(defaultHome.path) (\($0))"
        }
    }

    /// Why `paths` must be treated as the default data home, or nil when it is a different home. A path-string compare
    /// is not enough (realpath does not resolve the APFS firmlink `/System/Volumes/Data/...`, and a hard link gives a
    /// database a second name), so this compares file identity: `(st_dev, st_ino)` of the home directory and of the
    /// database, and refuses any database with more than one link.
    static func defaultHomeIdentity(paths: BrahmaPaths, defaultHome: URL) -> String? {
        let canonical = paths.canonicalHomePath
        let canonicalDefault = BrahmaPaths.canonicalPath(defaultHome.path)
        if canonical == canonicalDefault { return "same path" }
        if EngineUserHome.isDefault(dataHome: paths.home, defaultHome: defaultHome) != false { return "same place" }
        let defaultStat = fileIdentity(defaultHome.path)
        // The default home may not exist yet; macOS volumes are case-insensitive by default, so compare that way.
        if defaultStat == nil, canonical.compare(canonicalDefault, options: .caseInsensitive) == .orderedSame {
            return "same path ignoring case"
        }
        if let defaultStat, let home = fileIdentity(paths.home.path), home.dev == defaultStat.dev, home.ino == defaultStat.ino {
            return "same directory"
        }
        if let db = fileIdentity(paths.database.path) {
            if db.nlink > 1 { return "the database has more than one hard link" }
            let defaultDB = defaultHome.appending(path: "brahma.sqlite")
            if let other = fileIdentity(defaultDB.path), other.dev == db.dev, other.ino == db.ino {
                return "same database file"
            }
        }
        return nil
    }

    private static func fileIdentity(_ path: String) -> (dev: dev_t, ino: ino_t, nlink: nlink_t)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (st.st_dev, st.st_ino, st.st_nlink)
    }

    /// `resolve` against the process environment.
    public static func resolve(paths: BrahmaPaths) throws -> Selection {
        try resolve(environment: ProcessInfo.processInfo.environment, paths: paths)
    }

    private static func platformStore() -> any OwnerKeyStore {
        #if canImport(Security)
        return KeychainOwnerKeyStore()
        #else
        return FileOwnerKeyStore()
        #endif
    }
}

/// Process-wide count of every `SecItem*` / `SecKeychain*` / `SecAccess*` / `SecTrustedApplication*` call this module makes
/// (the owner-key store and the secrets vault) (always 0 where there is no Keychain, so
/// tests compile and pass on every platform). Tests use it to
/// prove they never touch the login Keychain (a rebuilt, ad-hoc-signed binary makes macOS ask for the password on
/// every access). `forbid()` arms a trap: any later call crashes loudly instead of prompting.
public enum KeychainAccessLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    nonisolated(unsafe) private static var forbidden = false

    public static var callCount: Int { lock.withLock { count } }
    public static func forbid() { lock.withLock { forbidden = true } }

    static func record(_ call: String) {
        let trap = lock.withLock { count += 1; return forbidden }
        if trap { fatalError("Keychain access (\(call)) is forbidden in this process; use InMemoryOwnerKeyStore/MemoryVault or BRAHMA_OWNER_KEY_STORE=file/BRAHMA_SECRET_STORE=file") }
    }
}

#if canImport(Security)
/// A generic-password Keychain item: service `dev.brahma.owner`, account = the canonical (realpath) data-home path (so test
/// homes never touch the real owner's item).
///
/// The hash is read from the item's `kSecAttrGeneric` attribute, never from its data: reading data goes by which build of
/// which program asks (`KeychainItems`), so the app, the service and every rebuild would each need the owner's answer.
/// Nothing is given away by that: the hash is the SHA-256 of 32 random bytes, and the owner proof is made with the text of
/// `owner.key`, not with the hash. Nor is anything easier to forge: a process of this user could always delete the item and add its own.
///
/// The data holds the same hash, for a build from before the attribute (it reads nothing else), should the owner go back to
/// one. This build never reads it, but for the one migration of an item such a build wrote.
public struct KeychainOwnerKeyStore: OwnerHashRecords {
    public static let service = "dev.brahma.owner"
    static let label = "Brahma owner key"
    static let oldForm = "its Keychain record was written by an earlier version of Brahma, and macOS gives that to this version only with your permission"
    static let twoRecords = "the Keychain holds more than one record of the Brahma owner key for this data home; delete them in Keychain Access (search for dev.brahma.owner), then replace the owner key from the app"

    private let items: any KeychainItems

    public init() { items = SystemKeychainItems() }
    init(items: any KeychainItems) { self.items = items }

    /// A SHA-256 in lower-case hex (`SHA256.hex`): 64 characters, nothing else.
    static func isHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Exactly one item, with an attribute of exactly the hash's form; an item with no attribute is an earlier build's.
    package func record(for paths: BrahmaPaths) -> OwnerHashReading {
        let found = items.attributes(service: Self.service, account: paths.canonicalHomePath)
        if found.status == errSecItemNotFound { return .missing }
        guard found.status == errSecSuccess else { return .unreadable("the Keychain can't be read now (OSStatus \(found.status))") }
        guard !found.items.isEmpty else { return .missing }
        guard found.items.count == 1 else { return .invalid }
        guard let generic = found.items[0].generic else { return .unreadable(Self.oldForm) }
        guard let text = String(data: generic, encoding: .utf8), Self.isHash(text) else { return .invalid }
        return .hash(text)
    }

    public func hash(for paths: BrahmaPaths) -> String? {
        if case .hash(let hash) = reading(for: paths) { return hash }
        return nil
    }

    /// In place first, so a failure leaves the old hash as it was; an item another build added refuses that, and is replaced
    /// (`replace`). Never asks: the new hash is at hand.
    public func setHash(_ hash: String, for paths: BrahmaPaths) throws {
        guard Self.isHash(hash) else { throw OwnerKeyError.cannotWrite("not a SHA-256") }
        let account = paths.canonicalHomePath
        let found = items.attributes(service: Self.service, account: account)
        if found.items.count > 1 { throw OwnerKeyError.cannotWrite(Self.twoRecords) }
        if found.status == errSecSuccess, !found.items.isEmpty,
           items.update(service: Self.service, account: account, data: Data(hash.utf8), generic: Data(hash.utf8)) == errSecSuccess,
           self.hash(for: paths) == hash { return }
        try replace(with: hash, account: account)
    }

    package func migrateRecord(for paths: BrahmaPaths) throws -> Bool {
        let account = paths.canonicalHomePath
        let found = items.attributes(service: Self.service, account: account)
        guard found.status == errSecSuccess, found.items.count == 1, found.items[0].generic == nil else { return false }
        let old = items.data(service: Self.service, account: account, interactive: true)
        guard old.status == errSecSuccess, let data = old.data else {
            throw OwnerHashUnreadable(isPermissionRefusal(old.status) ? "macOS was not given permission to read it" : "OSStatus \(old.status)")
        }
        guard let hash = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), Self.isHash(hash) else {
            throw OwnerHashUnreadable("it does not hold an owner key's hash")
        }
        // The attribute alone first, in place: the data holds this hash already, and an interruption loses nothing. Between a
        // delete and an add there is no record at all, and only the owner could then replace the key.
        if items.update(service: Self.service, account: account, data: nil, generic: Data(hash.utf8)) == errSecSuccess,
           self.hash(for: paths) == hash { return true }
        try replace(with: hash, account: account)
        return true
    }

    /// Removes the item and adds one with `hash`, trying again a few times: between the two it is only in memory.
    private func replace(with hash: String, account: String) throws {
        do { try items.validate(.creator(label: Self.label)) } catch { throw OwnerKeyError.cannotWrite("\(error)") }
        let removed = items.remove(service: Self.service, account: account)
        guard removed.status == errSecSuccess else { throw OwnerKeyError.cannotWrite("Keychain delete failed (OSStatus \(removed.status))") }
        let data = Data(hash.utf8)
        if let why = items.addFirmly(service: Self.service, account: account, data: data, generic: data, access: .creator(label: Self.label)) {
            throw OwnerKeyError.cannotWrite("Keychain add failed (\(why))"
                                            + (removed.found ? "; the record that was there is gone, so replace the owner key from the app" : ""))
        }
    }

    public func removeHash(for paths: BrahmaPaths) { _ = items.remove(service: Self.service, account: paths.canonicalHomePath) }
}
#endif
