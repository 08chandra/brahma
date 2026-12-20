import Foundation
import BrahmaCore
#if canImport(Security)
import Security

/// One generic-password item's attributes, read without its data.
struct KeychainItemAttributes: Equatable, Sendable {
    /// `kSecAttrGeneric`; nil when the item has none.
    var generic: Data?
}

/// Who may read a new item's data without a question, besides what macOS asks about the program itself (below).
enum KeychainItemAccess: Equatable, Sendable {
    /// Only the program that adds it.
    case creator(label: String)
    /// Exactly these programs (never an empty list).
    case programs([String], label: String)
}

/// The Keychain calls the owner-key store and the secrets vault are built on, so their rules are tested on a stand-in
/// (`KeychainItemTests`) and never on a real item.
///
/// What macOS checks when an item's DATA is read (Apple's published `securityd` source, `SecurityServerAcl::validate`): the
/// item's access list, and then, separately, its partition list. The partition list starts as the program that added the item
/// and, for a program with no Apple Developer ID, names that one build of it. So the Brahma app, its `brahma` helper and
/// every rebuild of either are strangers to each other whatever the access list says: such a read asks the owner, and only
/// Always Allow adds the program to the list. Reading an item's ATTRIBUTES, deleting it and adding a new one involve neither
/// list.
protocol KeychainItems: Sendable {
    /// Every matching item's attributes, never its data. Never asks.
    func attributes(service: String, account: String) -> (status: OSStatus, items: [KeychainItemAttributes])
    /// The item's data; `interactive`: macOS may ask the owner, otherwise a read that would ask fails.
    func data(service: String, account: String, interactive: Bool) -> (status: OSStatus, data: Data?)
    /// Changes one item's attribute in place, and its data when given. Never asks.
    func update(service: String, account: String, data: Data?, generic: Data) -> OSStatus
    func add(service: String, account: String, data: Data, generic: Data?, access: KeychainItemAccess) throws -> OSStatus
    /// Throws when an item with `access` could not be made: asked before the old item is removed.
    func validate(_ access: KeychainItemAccess) throws
    /// Deletes every matching item; `found`: whether there was one.
    func remove(service: String, account: String) -> (status: OSStatus, found: Bool)
}

extension KeychainItems {
    /// Adds an item whose only copy is now in memory (the old one was just removed), trying again a few times. Nil when it is
    /// stored, else the last failure.
    func addFirmly(service: String, account: String, data: Data, generic: Data?, access: KeychainItemAccess,
                   pause: (Int) -> Void = { Thread.sleep(forTimeInterval: 0.2 * Double($0)) }) -> String? {
        var why = ""
        for attempt in 1...5 {
            do {
                let status = try add(service: service, account: account, data: data, generic: generic, access: access)
                if status == errSecSuccess { return nil }
                why = "OSStatus \(status)"
            } catch { why = "\(error)" }
            if attempt < 5 { pause(attempt) }
        }
        return why
    }
}

/// A read that needs the owner's answer: macOS would have asked, or the question was denied or closed.
func isPermissionRefusal(_ status: OSStatus) -> Bool {
    status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled
}

/// The login Keychain. Every Security call goes through `sec`, so `KeychainAccessLog` counts it and the tests' trap catches it.
struct SystemKeychainItems: KeychainItems {
    private func sec<T>(_ call: String, _ body: () -> T) -> T {
        KeychainAccessLog.record(call)
        return body()
    }

    /// `body` under the one lock of this module's Security calls.
    private func locked<T>(_ body: () -> T) -> T { KeychainInteraction.lock.withLock(body) }

    /// `body` with macOS's questions switched off for the process, back as it was after it. The caller holds the lock.
    private func withoutQuestions<T>(_ body: () -> T) -> T {
        var allowed: DarwinBoolean = true
        _ = sec("SecKeychainGetUserInteractionAllowed") { SecKeychainGetUserInteractionAllowed(&allowed) }
        _ = sec("SecKeychainSetUserInteractionAllowed") { SecKeychainSetUserInteractionAllowed(false) }
        defer { _ = sec("SecKeychainSetUserInteractionAllowed") { SecKeychainSetUserInteractionAllowed(allowed.boolValue) } }
        return body()
    }

    private func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Does not wait for the lock: a secret load may hold it behind a dialog, and an owner's request must still be checked
    /// then. Without the lock the process-wide switch is left alone (the query itself forbids a question).
    func attributes(service: String, account: String) -> (status: OSStatus, items: [KeychainItemAttributes]) {
        var q = query(service, account)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        func read() -> OSStatus { sec("SecItemCopyMatching") { SecItemCopyMatching(q as CFDictionary, &out) } }
        let status: OSStatus
        if KeychainInteraction.lock.try() {
            defer { KeychainInteraction.lock.unlock() }
            status = withoutQuestions(read)
        } else {
            status = read()
        }
        guard status == errSecSuccess else { return (status, []) }
        guard let found = out as? [[String: Any]] else { return (errSecDecode, []) }
        return (status, found.map { item in
            let generic = item[kSecAttrGeneric as String] as? Data
            return KeychainItemAttributes(generic: generic.flatMap { $0.isEmpty ? nil : $0 })
        })
    }

    func data(service: String, account: String, interactive: Bool) -> (status: OSStatus, data: Data?) {
        var q = query(service, account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive { q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        var out: CFTypeRef?
        func read() -> OSStatus { sec("SecItemCopyMatching") { SecItemCopyMatching(q as CFDictionary, &out) } }
        let status = locked { interactive ? read() : withoutQuestions(read) }
        return (status, status == errSecSuccess ? out as? Data : nil)
    }

    func update(service: String, account: String, data: Data?, generic: Data) -> OSStatus {
        var changes: [String: Any] = [kSecAttrGeneric as String: generic]
        if let data { changes[kSecValueData as String] = data }
        return locked {
            withoutQuestions { sec("SecItemUpdate") { SecItemUpdate(query(service, account) as CFDictionary, changes as CFDictionary) } }
        }
    }

    func add(service: String, account: String, data: Data, generic: Data?, access: KeychainItemAccess) throws -> OSStatus {
        var q = query(service, account)
        q[kSecValueData as String] = data
        if let generic { q[kSecAttrGeneric as String] = generic }
        q[kSecAttrAccess as String] = try make(access)
        if case .programs = access { q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        return locked { sec("SecItemAdd") { SecItemAdd(q as CFDictionary, nil) } }
    }

    func validate(_ access: KeychainItemAccess) throws { _ = try make(access) }

    /// `SecItemDelete` fails with errSecInvalidOwnerEdit for an item the other binary (app vs CLI) created; the legacy
    /// per-item delete does not check the owner.
    func remove(service: String, account: String) -> (status: OSStatus, found: Bool) {
        var q = query(service, account)
        q[kSecReturnRef as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        let status = locked { sec("SecItemCopyMatching") { SecItemCopyMatching(q as CFDictionary, &out) } }
        if status == errSecItemNotFound { return (errSecSuccess, false) }
        guard status == errSecSuccess, let items = out as? [AnyObject] else { return (status, false) }
        for item in items {
            let s = locked { sec("SecKeychainItemDelete") { SecKeychainItemDelete(item as! SecKeychainItem) } }
            guard s == errSecSuccess else { return (s, true) }
        }
        return (errSecSuccess, !items.isEmpty)
    }

    /// The access list for a new item. Throws rather than ever passing an empty list of programs.
    private func make(_ access: KeychainItemAccess) throws -> SecAccess {
        let label: String
        var programs: CFArray?   // nil: only the program that makes the list
        switch access {
        case .creator(let l):
            label = l
        case .programs(let paths, let l):
            label = l
            guard !paths.isEmpty else { throw SecretError.vaultFailed("the running executable could not be identified for the access list") }
            var apps: [SecTrustedApplication] = []
            for path in paths {
                var app: SecTrustedApplication?
                let status = locked { sec("SecTrustedApplicationCreateFromPath") { SecTrustedApplicationCreateFromPath(path, &app) } }
                guard status == errSecSuccess, let app else {
                    throw SecretError.vaultFailed("the access list could not be built for \(path) (OSStatus \(status))")
                }
                apps.append(app)
            }
            programs = apps as CFArray
        }
        var made: SecAccess?
        let status = locked { sec("SecAccessCreate") { SecAccessCreate(label as CFString, programs, &made) } }
        guard status == errSecSuccess, let made else {
            throw SecretError.vaultFailed("the access list could not be created (OSStatus \(status))")
        }
        return made
    }
}
#endif
