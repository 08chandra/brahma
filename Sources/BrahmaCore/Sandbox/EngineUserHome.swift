import Foundation
import BrahmaSafety

/// Whose home folder the engine protects, plants its canary in and sweeps.
///
/// Foundation's answer (`homeDirectoryForCurrentUser`) follows the variable `CFFIXED_USER_HOME`. An engine on another data home may
/// follow it: the tests start engines with a home of their own, and such an engine records its canary passes only in its own
/// data home's database. With the account's default data home the variable is ignored: the home is the one in the account
/// database (`getpwuid`), so the owner's engine never vouches for an empty home. When the account's home cannot be read
/// nothing is decided (`home(dataHome:)` throws) and the engine does not start.
///
/// It is also the one answer to "is this the default data home?" (`isDefault`): for the unmanaged switch, `--skip-doctor`,
/// `BRAHMA_LOGIN_SHELL`, the file key and secret stores, and the LaunchAgent's label. None of them asks Foundation, so the
/// variable never makes the owner's data home count as another one.
package struct EngineUserHome: Sendable {
    /// The variable Foundation follows.
    package static let variable = "CFFIXED_USER_HOME"
    package static let unreadable = "the home folder of this account could not be read from the account database, so what to protect is not known"

    /// The account's home; nil when the account database has none.
    package var account: URL?
    /// The home Foundation names: the account's, or the variable's.
    package var named: URL

    package init(account: URL?, named: URL) { self.account = account; self.named = named }

    /// This process's.
    package static var live: EngineUserHome {
        EngineUserHome(account: HelperBinary.ownerHome(), named: SandboxEnvironment.current.userHome)
    }

    /// The account's default data home; nil when the account's home is unknown.
    package var defaultDataHome: URL? { account.map(BrahmaPaths.defaultHome(of:)) }

    /// The account's default data home and workspaces root; nil when the account's home is unknown.
    package var defaultPaths: BrahmaPaths? {
        account.map { BrahmaPaths(home: BrahmaPaths.defaultHome(of: $0), workspaces: BrahmaPaths.defaultWorkspaces(of: $0)) }
    }

    /// Whether `dataHome` is the account's default data home, whatever its spelling; nil when the account's home is unknown.
    package func isDefault(dataHome: URL) -> Bool? { Self.isDefault(dataHome: dataHome, defaultHome: defaultDataHome) }

    /// The same for a given `defaultDataHome`. Who refuses something for the default data home refuses it for nil too.
    package static func isDefault(dataHome: URL, defaultHome: URL?) -> Bool? { defaultHome.map { samePlace(dataHome, $0) } }

    /// The home for an engine on `dataHome`.
    package func home(dataHome: URL) throws -> URL {
        guard let account, let isDefault = isDefault(dataHome: dataHome) else { throw DataHomeError(reason: Self.unreadable) }
        return isDefault ? account : named
    }

    /// The other one of the two homes, when they are two places; nil with one home, and while the account's is unknown.
    package func otherHome(dataHome: URL) -> URL? {
        guard let account, let isDefault = isDefault(dataHome: dataHome), !Self.samePlace(account, named) else { return nil }
        return isDefault ? named : account
    }

    /// The owner's sandbox baseline for an engine on `paths`, before the company workspaces are added (`Orchestrator.checkBaseline`).
    /// It protects the places of both homes. With no account home it carries a `problem`, so nothing runs against it.
    package func baseline(paths: BrahmaPaths, backupTargets: [URL] = []) -> SandboxBaseline {
        var b = SandboxBaseline.current(paths: paths, otherWorkspaces: [], backupTargets: backupTargets)
        let homes = [account, named].compactMap { $0 }
        b.protected = SandboxBaseline.dedupe(b.protected + homes.flatMap { ProtectedPaths.defaults(userHome: $0) }
            .flatMap { [$0, $0.resolvedForSandbox] })
        do {
            let home = try home(dataHome: paths.home).resolvedForSandbox
            if home.path != b.userHome.path {
                // The home Foundation named stays unreadable as a whole too.
                b.engineHomes.append(b.userHome)
                b.userHome = home
            }
        } catch {
            b.problem = [b.problem, "\(error)"].compactMap { $0 }.joined(separator: "; ")
        }
        return b
    }

    /// Whether two folders, either of which may not exist yet, are one place as the disk compares them: the same deepest
    /// existing ancestor (device and inode, so links, case and aliases count for nothing) and the same missing rest.
    package static func samePlace(_ a: URL, _ b: URL) -> Bool {
        guard let a = anchor(a), let b = anchor(b) else { return false }
        return a.device == b.device && a.inode == b.inode && a.rest == b.rest
    }

    private static func anchor(_ url: URL) -> (device: UInt64, inode: UInt64, rest: String)? {
        let parts = url.standardizedFileURL.pathComponents
        for count in stride(from: parts.count, to: 0, by: -1) {
            var st = stat()
            guard stat(NSString.path(withComponents: Array(parts[..<count])), &st) == 0 else { continue }
            return (UInt64(bitPattern: Int64(st.st_dev)), UInt64(st.st_ino), parts[count...].map(SandboxPath.key).joined(separator: "/"))
        }
        return nil
    }
}
