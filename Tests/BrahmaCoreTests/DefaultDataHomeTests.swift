import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaCore
@testable import BrahmaKeychain
@testable import BrahmaFoundation
import BrahmaSafety

/// Which data home is "the default one" has one answer, the account's (`EngineUserHome.isDefault`): a variable that names
/// another user home moves nothing. Every switch that is refused for the default home, and what the LaunchAgent is given, is
/// asked with the account's default home (as it is, and behind a link), with the one the variable would name, and with an
/// account whose home cannot be read.
@Suite(.scratch) struct DefaultDataHomeTests {
    struct Homes {
        let account: EngineUserHome, unknown: EngineUserHome
        /// The account's default data home, another spelling of it, and the default one of the home the variable names.
        let own: BrahmaPaths, linked: BrahmaPaths, moved: BrahmaPaths

        init() throws {
            let home = try tempDir(), named = try tempDir(), elsewhere = try tempDir()
            account = EngineUserHome(account: home, named: named)
            unknown = EngineUserHome(account: nil, named: named)
            let workspaces = elsewhere.appending(path: "ws", directoryHint: .isDirectory), link = elsewhere.appending(path: "link")
            own = BrahmaPaths(home: BrahmaPaths.defaultHome(of: home), workspaces: workspaces)
            moved = BrahmaPaths(home: BrahmaPaths.defaultHome(of: named), workspaces: workspaces)
            linked = BrahmaPaths(home: link, workspaces: workspaces)
            for dir in [own.home, moved.home] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: own.home)
        }

        /// `refused` holds for the account's own default home, however spelled, and while the account's home is unknown; not for
        /// the home the variable names.
        func check(_ what: String, _ refused: (BrahmaPaths, EngineUserHome) throws -> Bool) throws {
            #expect(try refused(own, account), "\(what): the account's default data home")
            #expect(try refused(linked, account), "\(what): another spelling of it")
            #expect(try !refused(moved, account), "\(what): the home the variable names is another one")
            #expect(try refused(moved, unknown), "\(what): the account's home is unknown")
        }
    }

    @Test func skipDoctor() throws {
        try Homes().check("--skip-doctor") { UnmanagedLauncher.skipDoctorRefusal(paths: $0, defaultHome: $1.defaultDataHome) != nil }
    }

    @Test func theUnmanagedSwitch() throws {
        let homes = try Homes()
        try homes.check("the switch") { UnmanagedLauncher.switchRefusal(paths: $0, defaultPaths: $1.defaultPaths) != nil }
        // The workspaces root too: the account's `~/Brahma`, not the one of the home the variable names.
        let account = try #require(homes.account.account)
        for (user, refused) in [(account, true), (homes.account.named, false)] {
            let paths = BrahmaPaths(home: homes.moved.home, workspaces: BrahmaPaths.defaultWorkspaces(of: user))
            #expect((UnmanagedLauncher.switchRefusal(paths: paths, defaultPaths: homes.account.defaultPaths) != nil) == refused)
        }
    }

    @Test func theLoginShellSwitch() throws {
        let given = [LoginPath.environmentKey: "/bin/sh"]
        try Homes().check("BRAHMA_LOGIN_SHELL") {
            LoginPath.asked(environment: given, paths: $0, defaultHome: $1.defaultDataHome) == .account
                && LaunchAgentPlist.environment(paths: $0, from: given, defaultHome: $1.defaultDataHome)[LoginPath.environmentKey] == nil
        }
    }

    @Test(arguments: ["file", "memory"]) func theSecretStore(_ value: String) throws {
        try Homes().check("BRAHMA_SECRET_STORE=\(value)") { paths, home in
            Self.refuses { _ = try PlatformSecretVault.resolve(environment: [PlatformSecretVault.environmentVariable: value], paths: paths, defaultHome: home.defaultDataHome) }
        }
    }

    @Test func theOwnerKeyStores() throws {
        let file = [PlatformOwnerKeyStore.environmentVariable: "file"]
        try Homes().check("the owner key's store") { paths, home in
            Self.refuses { _ = try PlatformOwnerKeyStore.resolve(environment: file, paths: paths, defaultHome: home.defaultDataHome) }
        }
        try Homes().check("the owner clients' store") { paths, home in
            Self.refuses { _ = try PlatformOwnerClientKeyStore.resolve(environment: file, paths: paths, defaultHome: home.defaultDataHome) }
        }
    }

    /// The LaunchAgent has the plain label, and no `BRAHMA_HOME`, for the account's default home only: launchd passes no
    /// variable on, so a job for any other home has to name it.
    @Test func theLaunchAgent() throws {
        let homes = try Homes()
        func job(_ paths: BrahmaPaths, _ home: EngineUserHome) -> (label: String, home: String?) {
            (LaunchAgentPlist.label(paths: paths, defaultHome: home.defaultDataHome),
             LaunchAgentPlist.environment(paths: paths, from: [:], defaultHome: home.defaultDataHome)["BRAHMA_HOME"])
        }
        for paths in [homes.own, homes.linked] {
            #expect(job(paths, homes.account) == (LaunchAgentPlist.defaultLabel, nil))
        }
        for home in [homes.account, homes.unknown] {
            let moved = job(homes.moved, home)
            #expect(moved.label != LaunchAgentPlist.defaultLabel && moved.home == LaunchAgentPlist.canonicalHome(homes.moved.home))
        }
    }

    /// Nothing handed in: each of them goes by this account's home, as the account database has it. (Only compared: nothing
    /// is opened or made there.)
    @Test func unaskedTheyGoByTheAccount() throws {
        let account = try #require(HelperBinary.ownerHome())
        let own = BrahmaPaths(home: BrahmaPaths.defaultHome(of: account), workspaces: try tempDir())
        #expect(LaunchAgentPlist.defaultHome == own.home && PlatformOwnerKeyStore.accountDefaultHome == own.home)
        #expect(UnmanagedLauncher.skipDoctorRefusal(paths: own) != nil && UnmanagedLauncher.switchRefusal(paths: own) != nil)
        #expect(LoginPath.asked(environment: [LoginPath.environmentKey: "none"], paths: own) == .account)
        #expect(LaunchAgentPlist.label(paths: own) == LaunchAgentPlist.defaultLabel)
        #expect(Self.refuses { _ = try PlatformSecretVault.resolve(environment: [PlatformSecretVault.environmentVariable: "file"], paths: own) })
        let file = [PlatformOwnerKeyStore.environmentVariable: "file"]
        #expect(Self.refuses { _ = try PlatformOwnerKeyStore.resolve(environment: file, paths: own) })
        #expect(Self.refuses { _ = try PlatformOwnerClientKeyStore.resolve(environment: file, paths: own) })
    }

    /// No source takes Foundation's answer for the default home (here both are the same, so no other test would notice).
    @Test func noSourceAsksTheVariable() throws {
        let asking = try EngineGitGuardTests.sources(under: "Sources").filter { EngineGitGuardTests.code($0.1).contains("BrahmaPaths.from(environment: [:])") }
        #expect(asking.map(\.0) == [])
    }

    private static func refuses(_ body: () throws -> Void) -> Bool {
        do { try body(); return false } catch { return "\(error)".contains("for temp/demo data homes only; refusing") }
    }
}
