import Foundation
import Observation
import BrahmaCore

/// Company › Settings: PERMISSIONS (the profile and role overrides), NETWORK (Bash egress and WebFetch domains, local
/// binding, toolchain read paths), SECRETS (names and flags; the value goes to the vault only), and NOTIFICATIONS (the owner
/// prefs: banners, quiet hours, digest time and Task 7b's phone alerts). Every store call runs off the main actor; a refused
/// one puts its reason in `error` and changes nothing.
@MainActor @Observable
public final class SettingsModel {
    /// Under the Workspace and Full options of the profile chooser (5L-3).
    /// Plan G12a: engine text, drawn as `Shown`.
    public static let workspaceCaveat: Shown = .engine("Resource scopes and lab privacy are enforced only by Brahma's tools; an agent's shell can read them.")
    /// The switch that closes the whole network (`brahma network <company> close`).
    package static let networkClosedText: Shown = .engine("""
        Closed: sandboxed turns, checks and previews reach nothing on this Mac and no host but one you grant, whatever is listed below. \
        WebFetch and WebSearch are off unless you grant a web domain, and offline shell work does not mark a session
        """)
    /// The local binding switch: Claude Code's sandbox gives the second half with the first.
    public static let localBindingText: Shown = .engine("Agents may listen on this Mac (dev servers, test fixtures) and connect to programs that listen on it")
    /// The confirmation shown before Full is applied.
    public static let fullWarning = "Full lets agents do anything your account can, including installing software and reading your files."

    public private(set) var company: Company?
    /// The role ids of this company (its agents' roles and the pack's), for the role overrides.
    private(set) var roles: [String] = []
    public private(set) var prefs = OwnerPrefs.defaults
    /// Plan O Task O7: "Decide from notifications" (`ownerSettings.notificationActions`), off by default.
    public private(set) var decideFromNotifications = false
    public private(set) var secrets: [SecretMeta] = []
    /// The owner's time zone (every calendar-facing string here).
    public private(set) var timeZone: TimeZone = .current
    /// Full chosen without the confirmation: the view shows `fullWarning`, then calls `setProfile(.full, role:, confirmed: true)`.
    public var pendingFull: PendingFull?
    var error: String?
    /// What the last action did ("Test alert sent").
    var message: String?
    var companyId: String?

    @ObservationIgnored private let store: Store
    /// The owner's interactive vault (secret values and phone-alert credentials); nil when the app could not open one.
    @ObservationIgnored public var vault: (any SecretVault)?
    /// The owner's home, for the sandbox checks of toolchain paths (tests inject a temp home).
    @ObservationIgnored public var userHome: URL?
    /// How `Send test` reaches the push service (tests inject a recorder).
    @ObservationIgnored public var pushTransport: any PushTransport = URLSessionPushTransport()
    /// Runs after a company setting changed (the app model's snapshot refresh: the top bar's FULL ACCESS chip reads it).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    public struct PendingFull: Equatable, Sendable {
        var role: String?
    }

    /// Plan G11 (D1): the error as drawn, through `gate` (the company's, or the app-wide one); withheld when it holds a
    /// stored value or the values can't be read.
    public func shownError(gate: DisplayGate) -> Shown? { error.map { gate.show($0) } }

    /// Plan G11 (D1): the message as drawn, through `gate` (the company's, or the app-wide one); withheld when it holds a
    /// stored value or the values can't be read.
    public func shownMessage(gate: DisplayGate) -> Shown? { message.map { gate.show($0) } }

    /// The owner principal every change here takes (X1-49); nil: each refuses with the generic text before any Store call.
    @ObservationIgnored public var owner: OwnerPrincipal?

    public init(store: Store, owner: OwnerPrincipal?) {
        self.store = store
        self.owner = owner
    }

    // MARK: Reads

    public var profile: PermissionProfile { company?.permissionProfile ?? .sandboxed }
    public var roleProfiles: [String: PermissionProfile] { company?.roleProfiles ?? [:] }
    /// Owner-added Bash egress domains.
    var domains: [String] { company?.allowedDomains ?? [] }
    /// Owner-added WebFetch domains.
    var webDomains: [String] { company?.webDomains ?? [] }
    public var localBinding: Bool { company?.allowLocalBinding ?? true }
    /// Whether the owner closed the company's network: the lists and the local switch then wait until it is opened.
    package var networkClosed: Bool { company?.networkClosed ?? false }
    var toolchainPaths: [String] { company?.toolchainReadPaths ?? [] }
    /// The built-in Bash egress domains (registries), which cannot be removed.
    var defaultDomains: [String] { CompanyNetwork.defaultRegistries.sorted() }
    /// The built-in WebFetch domains (registries and docs).
    var defaultWebDomains: [String] { (CompanyNetwork.defaultRegistries + CompanyNetwork.defaultDocs).sorted() }

    /// The privacy caveat the Workspace and Full options carry; nil for Sandboxed.
    public static func caveat(for profile: PermissionProfile) -> Shown? { profile == .sandboxed ? nil : workspaceCaveat }
    public static func needsConfirmation(_ profile: PermissionProfile) -> Bool { profile == .full }

    /// The chooser's order: the default first, the widest last.
    public static let profileOrder: [PermissionProfile] = [.sandboxed, .workspace, .full]

    public static func profileTitle(_ profile: PermissionProfile) -> Shown {
        switch profile {
        case .sandboxed: .engine("Sandboxed")
        case .workspace: .engine("Workspace")
        case .full: .engine("Full")
        }
    }

    public static func profileDetail(_ profile: PermissionProfile) -> Shown {
        switch profile {
        case .sandboxed: .engine("Each turn is confined to its own places in the workspace; the network is the allow-list below. The default.")
        case .workspace: .engine("The agent's shell runs anywhere you can; Brahma's tools keep to the workspace.")
        case .full: .engine("WARNING: the whole Mac.")
        }
    }

    /// Rereads everything shown here; a good read clears the last refusal.
    public func reload() async { await reload(keepingError: false) }

    /// After an action: the action's own refusal (set just before) outlives the reread.
    private func reload(keepingError: Bool) async {
        let store = self.store
        let companyId = self.companyId
        struct Read: Sendable {
            var company: Company?; var roles: [String]; var prefs: OwnerPrefs; var secrets: [SecretMeta]; var zone: TimeZone
            var decide = false
        }
        do {
            let read: Read = try await Task.detached {
                var company: Company?
                var roles: [String] = []
                var secrets: [SecretMeta] = []
                if let companyId {
                    company = try store.company(id: companyId)
                    var set = Set(try store.agents(companyId: companyId).filter { $0.state != .killed }.map(\.role))
                    if let pack = company.flatMap({ store.catalog.pack($0.packId) }) { set.formUnion(pack.roles.map(\.id)) }
                    roles = set.sorted()
                    secrets = try store.secrets(companyId: companyId)
                }
                return Read(company: company, roles: roles, prefs: try store.ownerPrefs(), secrets: secrets, zone: store.ownerTimeZone(),
                            decide: try store.notificationActionsEnabled())
            }.value
            company = read.company
            roles = read.roles
            prefs = read.prefs
            decideFromNotifications = read.decide
            secrets = read.secrets
            timeZone = read.zone
            if !keepingError { error = nil }
        } catch {
            self.error = "\(error)"
        }
    }

    // MARK: Permissions

    /// The company's profile, or (with `role`) that role's override. Full needs `confirmed`; otherwise `pendingFull` is set
    /// for the view's confirmation and nothing changes.
    @discardableResult
    public func setProfile(_ profile: PermissionProfile, role: String? = nil, confirmed: Bool = false) async -> Bool {
        guard let companyId, let company else { return false }
        if Self.needsConfirmation(profile), !confirmed {
            pendingFull = PendingFull(role: role)
            return false
        }
        pendingFull = nil
        if let role, !roles.contains(role) {
            error = SandboxEditError.unknownRole(role).description
            return false
        }
        return await sandbox(companyId, .profile(profile, role: role, company: company))
    }

    /// The Full confirmation's text names its target: "Company <name>: " or "Role <role>: " before the brief's sentence.
    /// Plan G11: the confirmation as drawn (it names the company or the role), through the company's gate.
    public func shownFullConfirmation(_ pending: PendingFull, gate: DisplayGate) -> Shown { gate.show(fullConfirmation(pending)) }

    func fullConfirmation(_ pending: PendingFull) -> String {
        let target = pending.role.map { "Role \($0)" } ?? "Company \(company?.name ?? "")"
        return target + ": " + Self.fullWarning
    }

    /// The owner confirmed Full for exactly the target that was presented (the company, or one role).
    @discardableResult
    public func confirmFull(_ pending: PendingFull) async -> Bool {
        await setProfile(.full, role: pending.role, confirmed: true)
    }

    public func clearRoleProfile(_ role: String) async {
        guard let companyId, let company else { return }
        var roles = company.roleProfiles
        roles.removeValue(forKey: role)
        _ = await sandbox(companyId, SandboxPatch(roleProfiles: roles))
    }

    // MARK: Network

    /// Adds a Bash egress domain (or, `web`, a WebFetch domain). `localhost`, IP literals, `*` and public-suffix wildcards
    /// such as `*.github.io` are refused by the sandbox's rules; Anthropic's domains always are.
    @discardableResult
    public func addDomain(_ raw: String, web: Bool) async -> Bool {
        guard let companyId, let company else { return false }
        let domain = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty else { error = "Enter a domain."; return false }
        return await sandbox(companyId, { try SandboxPatch.domains(.add(domain), web: web, company: company) })
    }

    public func removeDomain(_ domain: String, web: Bool) async {
        guard let companyId, let company else { return }
        _ = await sandbox(companyId, { try SandboxPatch.domains(.remove(domain), web: web, company: company) })
    }

    public func setLocalBinding(_ on: Bool) async {
        guard let companyId else { return }
        _ = await sandbox(companyId, SandboxPatch(allowLocalBinding: on))
    }

    package func setNetworkClosed(_ closed: Bool) async {
        guard let companyId else { return }
        _ = await sandbox(companyId, .network(closed: closed))
    }

    /// An extra read-only toolchain path (absolute or `~/…`), checked as a turn's scope would check it: a path overlapping
    /// the data home, the owner's protected paths or another workspace is refused with the sandbox's reason.
    @discardableResult
    public func addToolchainPath(_ raw: String) async -> Bool {
        guard let companyId, let company else { return false }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PathBytes.isAbsolute(path) || path.hasPrefix("~") else { error = "A toolchain path is absolute or starts with ~/."; return false }
        return await sandbox(companyId, { try SandboxPatch.toolchain(.add(path), company: company) })
    }

    public func removeToolchainPath(_ path: String) async {
        guard let companyId, let company else { return }
        _ = await sandbox(companyId, { try SandboxPatch.toolchain(.remove(path), company: company) })
    }

    private func sandbox(_ companyId: String, _ patch: SandboxPatch) async -> Bool {
        await sandbox(companyId, { patch })
    }

    private func sandbox(_ companyId: String, _ make: @escaping @Sendable () throws -> SandboxPatch) async -> Bool {
        let (store, home) = (self.store, userHome)
        let ok = await run("change the sandbox settings") {
            try store.updateSandbox(companyId: companyId, try make(), userHome: home)
        } != nil
        await reload(keepingError: true)
        if ok { await afterChange?() }
        return ok
    }

    // MARK: Secrets

    /// Stores the secret: the value in the vault, the name and flag in the database (`Store.setSecret`).
    @discardableResult
    public func addSecret(_ form: SecretsForm) async -> Bool {
        guard let companyId else { return false }
        if let why = form.validate() { error = why; return false }
        guard let vault else { error = "No secrets vault is available in this app, so nothing was stored."; return false }
        let (store, name, value, isTest, short) = (self.store, form.trimmedName, form.value, form.isTest, form.protectShort && form.isShort)
        let ok = await run("store the secret") {
            try store.setSecret(companyId: companyId, name: name, value: value, isTest: isTest, protectShort: short, vault: vault)
        } != nil
        await reload(keepingError: true)
        if ok { await afterChange?() }   // X1-48: the gated models reread against the new value
        return ok
    }

    public func removeSecret(name: String) async {
        guard let companyId else { return }
        guard let vault else { error = "No secrets vault is available in this app, so nothing was removed."; return }
        let store = self.store
        let ok = await run("remove the secret") { try store.deleteSecret(companyId: companyId, name: name, vault: vault) } != nil
        await reload(keepingError: true)
        if ok { await afterChange?() }
    }

    // MARK: Notifications

    /// Writes the owner prefs (validated by the store: times are `HH:mm`).
    @discardableResult
    public func savePrefs(_ prefs: OwnerPrefs) async -> Bool {
        let store = self.store
        let ok = await run("save the preferences") { try store.updateOwnerPrefs(prefs) } != nil
        await reload(keepingError: true)
        return ok
    }

    /// Plan O Task O7: turns "Decide from notifications" on or off, under the owner's principal.
    @discardableResult
    public func setDecideFromNotifications(_ on: Bool) async -> Bool {
        let store = self.store, owner = self.owner
        let ok = await run("change decide-from-notifications") { () throws -> Bool in
            guard let owner else { throw WorkError.forbidden(OwnerPrincipal.refusal) }
            try store.setNotificationActions(on, owner: owner)
            return true
        } != nil
        await reload(keepingError: true)
        return ok
    }

    /// Phone alerts through ntfy (`PushSettings.setNtfy`): an empty server keeps the current one; a token goes to the vault.
    @discardableResult
    public func setPushNtfy(topic: String, server: String, token: String?) async -> Bool {
        guard let vault else { error = "No vault is available in this app for the push credentials."; return false }
        let store = self.store
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = await run("set up phone alerts") {
            try PushSettings.setNtfy(store: store, vault: vault, topic: topic, server: server.isEmpty ? nil : server,
                                     token: (token?.isEmpty ?? true) ? nil : token)
        } != nil
        await reload(keepingError: true)
        return ok
    }

    @discardableResult
    public func setPushover(appToken: String, userKey: String) async -> Bool {
        guard let vault else { error = "No vault is available in this app for the push credentials."; return false }
        let store = self.store
        let ok = await run("set up phone alerts") {
            try PushSettings.setPushover(store: store, vault: vault, appToken: appToken.trimmingCharacters(in: .whitespacesAndNewlines),
                                         userKey: userKey.trimmingCharacters(in: .whitespacesAndNewlines))
        } != nil
        await reload(keepingError: true)
        return ok
    }

    @discardableResult
    public func turnPushOff() async -> Bool {
        guard let vault else { error = "No vault is available in this app for the push credentials."; return false }
        let store = self.store
        let ok = await run("turn phone alerts off") { try PushSettings.turnOff(store: store, vault: vault) } != nil
        await reload(keepingError: true)
        return ok
    }

    @discardableResult
    public func setPushDetail(_ detail: PushDetail) async -> Bool {
        let store = self.store
        let ok = await run("change the alert detail") { try store.setPushDetail(detail) } != nil
        await reload(keepingError: true)
        return ok
    }

    /// One test alert to the configured service (`PushDispatcher.sendTest`); never rate limited, marks nothing.
    public func sendTestPush() async {
        // T18 re-review minor 6: an owner action like the others (X1-49): no principal, nothing sent.
        guard owner != nil else { error = OwnerPrincipal.refusal; return }
        guard let vault else { error = "No vault is available in this app for the push credentials."; return }
        let (store, transport) = (self.store, pushTransport)
        message = nil
        do {
            if let delegated = vault as? any DelegatedSecretVault {
                try await Task.detached { try delegated.sendTestAlert() }.value
                error = nil
                message = "Test alert sent."
                return
            }
            let result = try await PushDispatcher.sendTest(store: store, vault: vault, transport: transport)
            if result.ok {
                error = nil
                message = "Test alert sent (HTTP \(result.status ?? 0))."
            } else {
                error = "The test alert failed: " + (result.status.map { "HTTP \($0)" } ?? result.error ?? "no answer")
            }
        } catch let e as WorkError {
            error = e.message
        } catch let e as PushError {
            error = e.description
        } catch {
            self.error = "Couldn't send the test alert: \(error)"
        }
    }

    // MARK: Internals

    private func run<T: Sendable>(_ what: String, _ body: @escaping @Sendable () throws -> T) async -> T? {
        guard owner != nil else { error = OwnerPrincipal.refusal; return nil }
        do {
            let value = try await Task.detached { try body() }.value
            error = nil
            return value
        } catch let e as WorkError {
            error = e.message
        } catch let e as SecretError {
            error = e.message
        } catch let e as PushError {
            error = e.description
        } catch let e as SettingsError {
            if case .invalid(let why) = e { error = why } else { error = "\(e)" }
        } catch let e as SandboxEditError {
            error = e.description
        } catch let e as SandboxError {
            error = e.description
        } catch {
            self.error = "Couldn't \(what): \(error)"
        }
        return nil
    }
}
