import Foundation
import BrahmaCore
#if canImport(Security)
import Security
#endif

/// The secrets vault for this process, chosen in ONE place. Unset `BRAHMA_SECRET_STORE` means the platform vault (the
/// Keychain on macOS, `UnavailableVault` elsewhere). `file` (`FileVault`, a 0600 file in the data home) and `memory`
/// (`MemoryVault`, this process only) are for temp/demo data homes and are REFUSED for the default data home, so production
/// can never run on them; any other value is refused. Only the `brahma` CLI's production paths and the app call this;
/// library code and tests get a vault passed in (`MemoryVault`, `FileVault`, `UnavailableVault`).
public enum PlatformSecretVault {
    public static let environmentVariable = SecretStore.environmentVariable

    public enum Kind: Equatable, Sendable { case keychain, file, memory, unavailable }

    public struct Refusal: Error, CustomStringConvertible {
        public let description: String
    }

    public struct Selection: Sendable {
        public let vault: any SecretVault
        public let kind: Kind
        /// One line for stderr (and the app's banner) when a non-production store is in use.
        public let warning: String?
        /// Whether the vault may ask the owner (a Keychain prompt). Only explicit owner actions resolve an interactive one:
        /// `brahma secret set|rm|load` and the app's Load secrets. Background reads (the engine, `brahma mcp`, other CLI
        /// commands' lazy load, app boot) never prompt: a read that would is a per-secret failure.
        public var interactive: Bool = false
    }

    public static func resolve(environment: [String: String], paths: BrahmaPaths,
                               defaultHome: URL = BrahmaPaths.from(environment: [:]).home, interactive: Bool = false) throws -> Selection {
        guard let value = environment[environmentVariable] else { return platform(interactive: interactive) }
        guard value == "file" || value == "memory" else {
            throw Refusal(description: "\(environmentVariable)=\(value) is not supported (only 'file' or 'memory', for temp/demo data homes; unset it to use the Keychain)")
        }
        if let reason = PlatformOwnerKeyStore.defaultHomeIdentity(paths: paths, defaultHome: defaultHome) {
            throw Refusal(description: "\(environmentVariable)=\(value) is for temp/demo data homes only; refusing for the default data home \(defaultHome.path) (\(reason))")
        }
        if value == "file" {
            return Selection(vault: FileVault(home: paths.home), kind: .file,
                             warning: "using a file-backed secret store (dev/demo home only)", interactive: interactive)
        }
        return Selection(vault: MemoryVault(), kind: .memory,
                         warning: "using an in-memory secret store (dev/demo home only; values last only as long as this process)",
                         interactive: interactive)
    }

    /// `resolve` against the process environment.
    public static func resolve(paths: BrahmaPaths, interactive: Bool = false) throws -> Selection {
        try resolve(environment: ProcessInfo.processInfo.environment, paths: paths, interactive: interactive)
    }

    /// The refusal the production entry points (the CLI, `brahma mcp`, the app) give for `memory`: its values would vanish
    /// with the process (later processes would be held), and a child `brahma mcp` cannot share it.
    public static func refuseMemory(_ selection: Selection) throws {
        guard selection.kind == .memory else { return }
        throw Refusal(description: "\(environmentVariable)=memory is for in-process tests only; use 'file' for a temp/demo data home")
    }

    private static func platform(interactive: Bool) -> Selection {
        #if canImport(Security)
        return Selection(vault: KeychainVault(interactive: interactive), kind: .keychain, warning: nil, interactive: interactive)
        #else
        return Selection(vault: UnavailableVault(), kind: .unavailable, warning: nil, interactive: interactive)
        #endif
    }
}

/// T18 re-review minor 1: a background read turns the process-wide `SecKeychainSetUserInteractionAllowed` off for its one
/// call and back after it. Every Security framework call of this module (secret values, the owner key) runs under this one
/// lock, and the read holds it from the flip to the restore, so an owner action's `set` or owner-key call never runs while
/// interaction is off for another thread. Recursive: the read's block makes its own `sec` calls under it.
enum KeychainInteraction {
    static let lock = NSRecursiveLock()
}

/// The applications a secret's Keychain item trusts: ONLY the running Brahma binary (the real path of the current
/// executable: the `brahma` CLI or the Brahma app's executable) and its sibling when it exists, found by the app-bundle
/// conventions `make-app.sh` and `ToolLocator.mcpHelper` use:
/// - the bundled CLI `<X>.app/Contents/Helpers/brahma` trusts `<X>.app/Contents/MacOS/Brahma`;
/// - an app executable `<X>.app/Contents/MacOS/<exe>` trusts `<X>.app/Contents/Helpers/brahma`, else a `brahma` beside it;
/// - a standalone `brahma` trusts `BrahmaApp` beside it, and a standalone `BrahmaApp` trusts `brahma` beside it.
/// Never `/usr/bin/security`, never nil, never an empty list (the vault refuses to write without at least one entry).
public enum KeychainTrust {
    static let neverTrusted: Set<String> = ["/usr/bin/security"]

    /// The real (symlink-free) path of the running executable.
    public static func currentExecutablePath() -> String? {
        #if canImport(Darwin)
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return realPath(String(cString: buffer))
        #else
        return realPath("/proc/self/exe")
        #endif
    }

    public static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The trusted list for this process.
    public static func trustedApplicationPaths() -> [String] {
        guard let executable = currentExecutablePath() else { return [] }
        return trustedApplicationPaths(executable: executable)
    }

    /// The trusted list for `executable` (an absolute, already-resolved path): it first, then its sibling if `isExecutable`
    /// finds one. Each entry is resolved to its real path when it exists.
    public static func trustedApplicationPaths(executable: String,
                                               isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                                               resolve: (String) -> String = { realPath($0) ?? $0 }) -> [String] {
        guard PathBytes.isAbsolute(executable), !neverTrusted.contains(executable) else { return [] }
        var out: [String] = []
        func add(_ path: String) {
            let real = resolve(path)
            guard PathBytes.isAbsolute(real), !neverTrusted.contains(real), !neverTrusted.contains(path), !out.contains(real) else { return }
            out.append(real)
        }
        add(executable)
        guard !out.isEmpty else { return [] }
        let exe = executable as NSString
        let dir = exe.deletingLastPathComponent as NSString
        let name = exe.lastPathComponent
        let contents = dir.deletingLastPathComponent as NSString
        let inBundle = contents.lastPathComponent == "Contents" && (contents.deletingLastPathComponent as NSString).pathExtension == "app"
        var candidates: [String] = []
        if inBundle && dir.lastPathComponent == "Helpers" && name == "brahma" {
            candidates = [contents.appendingPathComponent("MacOS/Brahma")]
        } else if inBundle && dir.lastPathComponent == "MacOS" {
            candidates = [contents.appendingPathComponent("Helpers/brahma"), dir.appendingPathComponent("brahma")]
        } else if name == "brahma" {
            candidates = [dir.appendingPathComponent("BrahmaApp")]
        } else if name == "BrahmaApp" {
            candidates = [dir.appendingPathComponent("brahma")]
        }
        // Only the first sibling found, exactly as the app's own lookup picks one.
        if let sibling = candidates.first(where: { $0 != executable && isExecutable($0) }) { add(sibling) }
        return out
    }
}

#if canImport(Security)
/// A generic-password Keychain item per secret: service `dev.brahma.secrets`, account `<companyId>:<name>`,
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
///
/// Access control: each item is created with an EXPLICIT list of programs holding only the running Brahma binary and its
/// sibling (`KeychainTrust`), and macOS also ties it to the build that added it (`KeychainItems`). So the build of `brahma`
/// that stored a secret (the CLI, the engine and the per-turn `brahma mcp` are one binary) reads it without a question, and
/// every other program (`/usr/bin/security`, an agent's own tools), the Brahma app and a rebuilt `brahma` gets the system
/// prompt instead of the value. A build signed with an Apple Developer ID would be known by its team instead of by each
/// build, which should end the questions after an update; not yet tried.
///
/// Reads are NON-interactive unless the vault was made `interactive` (explicit owner actions only): a read that would prompt
/// fails with errSecInteractionNotAllowed, a per-secret failure the redactor retries with backoff. No background read can
/// raise a dialog or block on one.
///
/// Replacing a value deletes the old item and adds a new one with the current trusted list, never an in-place update: that
/// also replaces an item written by older code whose access list trusted any application, and changing an existing
/// item's access list in place needs its change-ACL right, which prompts. The add is tried several times; one that fails for
/// good after the delete leaves no value (the redactor then fails closed until it is set again) and says so.
public struct KeychainVault: OwnedSecretVault {
    public static let service = "dev.brahma.secrets"

    private let trustedPaths: @Sendable () -> [String]
    private let items: any KeychainItems
    public let interactive: Bool

    public init(interactive: Bool = false) {
        self.init(interactive: interactive, items: SystemKeychainItems()) { KeychainTrust.trustedApplicationPaths() }
    }

    init(interactive: Bool, items: any KeychainItems, trustedPaths: @escaping @Sendable () -> [String]) {
        self.interactive = interactive
        self.items = items
        self.trustedPaths = trustedPaths
    }

    /// Background readers (the push dispatcher) hold this: the same items, read without ever prompting.
    public func nonInteractive() -> any SecretVault {
        interactive ? KeychainVault(interactive: false, items: items, trustedPaths: trustedPaths) : self
    }

    private func account(_ companyId: String, _ name: String) -> String { "\(companyId):\(name)" }
    private func access(_ name: String) -> KeychainItemAccess { .programs(trustedPaths(), label: "Brahma secret \(name)") }

    public func value(companyId: String, name: String) throws -> String? {
        try read(companyId, name, interactive: interactive)
    }

    private func read(_ companyId: String, _ name: String, interactive: Bool) throws -> String? {
        let found = items.data(service: Self.service, account: account(companyId, name), interactive: interactive)
        if found.status == errSecItemNotFound { return nil }
        // A read that would have prompted (background), a denied prompt, or a cancelled one (`errSecUserCanceled`, -128): the
        // owner's permission is what is missing, so the hold text points at `brahma secret load` / Load secrets.
        if isPermissionRefusal(found.status) { throw SecretError.needsPermission }
        guard found.status == errSecSuccess, let data = found.data else { throw SecretError.vaultFailed("read failed (OSStatus \(found.status))") }
        return try SecretValue.decode(data)
    }

    /// A quiet read first: one that works needs nothing more. Otherwise the owner is asked, and the item is stored again as
    /// this build's own. Between the delete and the add the value is in memory only, so the add is tried several times.
    package func takeOver(companyId: String, name: String) throws -> OwnerSecretRead? {
        do { return try read(companyId, name, interactive: false).map { OwnerSecretRead(value: $0) } } catch SecretError.needsPermission where interactive {}
        guard let value = try read(companyId, name, interactive: true) else { return nil }
        do { try items.validate(access(name)) } catch {
            return OwnerSecretRead(value: value, problem: "it was read, but Brahma could not store it as its own (\(error)), so macOS will ask again")
        }
        let removed = items.remove(service: Self.service, account: account(companyId, name))
        guard removed.status == errSecSuccess else {
            return OwnerSecretRead(value: value, problem: "it was read, but macOS kept the old Keychain item (OSStatus \(removed.status)), so it will ask again")
        }
        if let why = store(companyId, name, value) {
            return OwnerSecretRead(value: value, problem: "macOS did not store \(name) again after it was read (\(why)), so IT IS NO LONGER IN THE "
                                       + "KEYCHAIN: set it again with brahma secret set")
        }
        return OwnerSecretRead(value: value)
    }

    public func set(companyId: String, name: String, value: String) throws {
        // The access list first: if it cannot be built, the old item is left alone.
        try items.validate(access(name))
        let hadOld = try removeItems(companyId: companyId, name: name)
        if let why = store(companyId, name, value) {
            throw SecretError.vaultFailed("add failed (\(why))" + (hadOld ? "; the previous value was removed, set it again" : ""))
        }
    }

    /// Adds the item (`addFirmly`). Nil when the value is stored, also when another process of this build stored the same one
    /// meanwhile (two loads at once: the second add finds an item there), which one quiet read tells.
    private func store(_ companyId: String, _ name: String, _ value: String) -> String? {
        guard let why = items.addFirmly(service: Self.service, account: account(companyId, name), data: Data(value.utf8), generic: nil,
                                        access: access(name)) else { return nil }
        let now = items.data(service: Self.service, account: account(companyId, name), interactive: false)
        return now.status == errSecSuccess && now.data == Data(value.utf8) ? nil : why
    }

    public func delete(companyId: String, name: String) throws {
        _ = try removeItems(companyId: companyId, name: name)
    }

    /// Deletes every item for the secret. Returns whether there was one.
    private func removeItems(companyId: String, name: String) throws -> Bool {
        let removed = items.remove(service: Self.service, account: account(companyId, name))
        guard removed.status == errSecSuccess else { throw SecretError.vaultFailed("delete failed (OSStatus \(removed.status))") }
        return removed.found
    }
}
#endif
