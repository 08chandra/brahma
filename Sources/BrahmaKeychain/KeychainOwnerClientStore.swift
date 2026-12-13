import Foundation
import BrahmaCore
#if canImport(Security)
import Security
#endif

/// Plan O (spec §6.1.1): where owner-client tokens live. The Keychain on macOS; `BRAHMA_OWNER_KEY_STORE=file` selects the
/// temp-home file store, refused for the default data home exactly as `PlatformOwnerKeyStore` refuses it.
public enum PlatformOwnerClientKeyStore {
    public struct Selection {
        public let store: any OwnerClientKeyStore
        public let warning: String?
    }

    public static func resolve(environment: [String: String], paths: BrahmaPaths,
                               defaultHome: URL = BrahmaPaths.from(environment: [:]).home) throws -> Selection {
        guard let value = environment[PlatformOwnerKeyStore.environmentVariable] else { return Selection(store: platformStore(), warning: nil) }
        guard value == "file" else {
            throw PlatformOwnerKeyStore.Refusal(description: "\(PlatformOwnerKeyStore.environmentVariable)=\(value) is not supported (only 'file'; unset it to use the Keychain)")
        }
        if let reason = PlatformOwnerKeyStore.defaultHomeIdentity(paths: paths, defaultHome: defaultHome) {
            throw PlatformOwnerKeyStore.Refusal(description: "\(PlatformOwnerKeyStore.environmentVariable)=file is for temp/demo data homes only; refusing for the default data home \(defaultHome.path) (\(reason))")
        }
        return Selection(store: HomeFileOwnerClientKeyStore(),
                         warning: "warning: \(PlatformOwnerKeyStore.environmentVariable)=file stores owner-client tokens in \(paths.home.path)/owner/clients, not the Keychain (dev/demo only)")
    }

    public static func resolve(paths: BrahmaPaths) throws -> Selection {
        try resolve(environment: ProcessInfo.processInfo.environment, paths: paths)
    }

    private static func platformStore() -> any OwnerClientKeyStore {
        #if canImport(Security)
        return KeychainOwnerClientStore()
        #else
        return HomeFileOwnerClientKeyStore()
        #endif
    }
}

#if canImport(Security)
/// A generic-password item per client: service `brahma.owner-client`, account `<canonical data home>\n<client id>`,
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synchronizable. Reads never prompt (`kSecUseAuthenticationUIFail`):
/// an item macOS would release only after a prompt (the binary changed) is `.interactionRequired`, and `serve` refuses with the
/// re-pair line.
public struct KeychainOwnerClientStore: OwnerClientKeyStore {
    public static let service = "brahma.owner-client"

    public init() {}

    /// The attributes every item is written with (a test double asserts them; second review item 7).
    public static var writeAttributes: [String: Any] { [
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ] }

    /// Whether `writeAttributes` are `WhenUnlockedThisDeviceOnly` and not synchronizable (tests read this without Security).
    public static var writesThisDeviceOnly: Bool {
        guard let accessible = writeAttributes[kSecAttrAccessible as String], let sync = writeAttributes[kSecAttrSynchronizable as String] else { return false }
        return CFEqual(accessible as CFTypeRef, kSecAttrAccessibleWhenUnlockedThisDeviceOnly) && CFEqual(sync as CFTypeRef, kCFBooleanFalse)
    }

    private func query(_ clientId: String, _ paths: BrahmaPaths) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: paths.canonicalHomePath + "\n" + clientId,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    private func sec<T>(_ call: String, _ body: () -> T) -> T {
        KeychainAccessLog.record(call)
        return body()
    }

    public func token(clientId: String, paths: BrahmaPaths) throws -> String? {
        var q = query(clientId, paths)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        let status = sec("SecItemCopyMatching") { SecItemCopyMatching(q as CFDictionary, &out) }
        switch status {
        case errSecSuccess:
            guard let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw OwnerClientKeyError.interactionRequired
        default:
            throw OwnerClientKeyError.cannotRead("OSStatus \(status)")
        }
    }

    public func setToken(_ token: String, clientId: String, paths: BrahmaPaths) throws {
        remove(clientId: clientId, paths: paths)
        var q = query(clientId, paths)
        for (k, v) in Self.writeAttributes { q[k] = v }
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrLabel as String] = "Brahma owner client"
        let status = sec("SecItemAdd") { SecItemAdd(q as CFDictionary, nil) }
        guard status == errSecSuccess else { throw OwnerClientKeyError.cannotWrite("Keychain add failed (OSStatus \(status))") }
    }

    public func remove(clientId: String, paths: BrahmaPaths) {
        _ = sec("SecItemDelete") { SecItemDelete(query(clientId, paths) as CFDictionary) }
    }
}
#endif
