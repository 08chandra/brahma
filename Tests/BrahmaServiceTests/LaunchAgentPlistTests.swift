import Testing
import Foundation
@testable import BrahmaService
import BrahmaCore

/// Plan R Task 17 (spec §6.4.2, rulings 6 and 23): the LaunchAgent's label and plist. Pure rendering: nothing is written
/// outside the scratch and launchd is never asked. The "default home" is a scratch directory handed in, so the owner's real
/// `~/Library/Application Support/Brahma` is never looked at.
@Suite(.scratch) struct LaunchAgentPlistTests {
    static func paths(_ home: URL) throws -> BrahmaPaths {
        BrahmaPaths(home: home, workspaces: try tempDir().appending(path: "ws", directoryHint: .isDirectory))
    }

    static func dir(_ name: String) throws -> URL {
        let url = try tempDir().appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func defaultHomeLabel() throws {
        let home = try Self.dir("DefaultHome")
        #expect(LaunchAgentPlist.label(paths: try Self.paths(home), defaultHome: home) == "dev.brahma.engine")
        // The disk is case-insensitive: another spelling of the default home is the default home.
        let variant = URL(fileURLWithPath: home.path.uppercased(), isDirectory: true)
        #expect(LaunchAgentPlist.label(paths: try Self.paths(variant), defaultHome: home) == "dev.brahma.engine")
    }

    @Test func otherHomeLabelIsHashed() throws {
        let fallback = try Self.dir("default")
        let a = try Self.dir("a"), b = try Self.dir("b")
        let labelA = LaunchAgentPlist.label(paths: try Self.paths(a), defaultHome: fallback)
        let labelB = LaunchAgentPlist.label(paths: try Self.paths(b), defaultHome: fallback)
        #expect(labelA.wholeMatch(of: /dev\.brahma\.engine\.[0-9a-f]{8}/) != nil, "\(labelA)")
        #expect(labelA != labelB)
        let canonical = BrahmaPaths.ownerCanonical(a).path.lowercased()
        #expect(labelA == "dev.brahma.engine.\(StableHash.fnv1a64(canonical).prefix(8))")
    }

    /// Ruling 23: the hash is taken on the canonical home, so a link to it, a `..` spelling and another case all name the
    /// same job.
    @Test func labelHashUsesCanonicalHome() throws {
        let fallback = try Self.dir("default")
        let real = try Self.dir("real-home")
        let link = try tempDir().appending(path: "link-home")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let dotted = URL(fileURLWithPath: real.path + "/../" + real.lastPathComponent, isDirectory: true)
        let upper = URL(fileURLWithPath: real.deletingLastPathComponent().path + "/REAL-HOME", isDirectory: true)
        let expected = LaunchAgentPlist.label(paths: try Self.paths(real), defaultHome: fallback)
        for spelling in [link, dotted, upper] {
            #expect(LaunchAgentPlist.label(paths: try Self.paths(spelling), defaultHome: fallback) == expected, "\(spelling.path)")
        }
    }

    /// Ruling 6: the plist's top-level keys are exactly the fixed set, and its `EnvironmentVariables` exactly the allowlist,
    /// even when `render` is handed a whole login environment.
    @Test func renderHasExactKeys() throws {
        let fallback = try Self.dir("default")
        let home = try Self.dir("home")
        let paths = try Self.paths(home)
        let program = try FakeTools.script("brahma", "exit 0")
        let given = ["BRAHMA_HOME": home.path, "BRAHMA_WORKSPACES": paths.workspaces.path, "BRAHMA_OWNER_KEY_STORE": "file",
                     "BRAHMA_SECRET_STORE": "file", "BRAHMA_CLAUDE": "/opt/claude/bin/claude", "PATH": "/Users/x/.cargo/bin:/usr/bin",
                     "ANTHROPIC_API_KEY": "sk-not-in-any-plist", "SSH_AUTH_SOCK": "/tmp/agent", "HOME": "/Users/x", "TMPDIR": "/tmp/x",
                     "BRAHMA_ENGINE_UNMANAGED": "1", "BRAHMA_TURN_MARK": "t"]
        let data = try LaunchAgentPlist.render(program: program, paths: paths, environment: given, defaultHome: fallback)
        let plist = try #require(LaunchAgentPlist.decode(data))
        #expect(Set(plist.keys) == LaunchAgentPlist.keys)
        let env = try #require(plist["EnvironmentVariables"] as? [String: String])
        #expect(Set(env.keys) == Set(LaunchAgentPlist.allowedEnvironment), "\(env.keys.sorted())")
        #expect(env["BRAHMA_HOME"] == BrahmaPaths.ownerCanonical(home).path)
        #expect(env["BRAHMA_CLAUDE"] == "/opt/claude/bin/claude")
        #expect(!String(decoding: data, as: UTF8.self).contains("sk-not-in-any-plist"))
        #expect(plist["ProgramArguments"] as? [String] == [program.path, "engine", "serve"])
        #expect(env["BRAHMA_WORKSPACES"] == BrahmaPaths.ownerCanonical(paths.workspaces).path, "canonical, as BRAHMA_HOME (review nit)")
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect((plist["KeepAlive"] as? [String: Bool]) == ["SuccessfulExit": false])
        // SVC-7 review fix 4: the process's output goes to its own file, never the one `ServiceLog` rotates.
        let log = BrahmaPaths.ownerCanonical(home).appending(path: "logs/engine.stderr.log").path
        #expect(plist["StandardOutPath"] as? String == log && plist["StandardErrorPath"] as? String == log)
        #expect(ServiceLog.captureFileName != ServiceLog.fileName)
        #expect(plist["Label"] as? String == LaunchAgentPlist.label(paths: paths, defaultHome: fallback))

        // The default home's plist names no BRAHMA_HOME; unset optional keys are left out, never written empty.
        let bare = try LaunchAgentPlist.render(program: program, paths: try Self.paths(fallback),
                                               environment: ["BRAHMA_OWNER_KEY_STORE": ""], defaultHome: fallback)
        let bareEnv = try #require(LaunchAgentPlist.decode(bare)?["EnvironmentVariables"] as? [String: String])
        #expect(bareEnv.isEmpty, "\(bareEnv)")
    }

    /// The variable that names another user home (`EngineUserHome`) never reaches the plist, whichever the data home; an
    /// unmanaged child gets it only when the data home is not the account's default one, however that is spelled.
    @Test func anotherUserHomeNeverReachesTheOwnersEngine() throws {
        let account = try Self.dir("account"), named = try Self.dir("named")
        let standard = BrahmaPaths.defaultHome(of: account), other = try Self.dir("other")
        let variable = EngineUserHome.variable
        let given = [variable: named.path, "HOME": account.path]
        let program = try FakeTools.script("brahma", "exit 0")
        for home in [standard, other] {
            let data = try LaunchAgentPlist.render(program: program, paths: try Self.paths(home), environment: given, defaultHome: standard)
            #expect(!String(decoding: data, as: UTF8.self).contains(variable), "\(home.path)")
        }
        let decided = EngineUserHome(account: account, named: named)
        func child(_ home: URL, _ decided: EngineUserHome) throws -> String? {
            UnmanagedLauncher.environment(paths: try Self.paths(home), from: given, defaultHome: standard, home: decided)[variable]
        }
        #expect(try child(other, decided) == named.path)
        #expect(try child(standard, decided) == nil)
        #expect(try child(URL(fileURLWithPath: standard.path.uppercased()), decided) == nil, "another spelling is the same place")
        #expect(try child(other, EngineUserHome(account: nil, named: named)) == nil, "an unknown account home passes nothing on")
    }

    /// Ruling 23: the plist pins claude's absolute path; a relative one is never written, and the installer resolves
    /// `claude` on its own PATH (outside the data home and the workspaces) when `BRAHMA_CLAUDE` is not set.
    @Test func claudePathIsAbsolute() throws {
        let fallback = try Self.dir("default")
        let home = try Self.dir("home")
        let paths = try Self.paths(home)
        let program = try FakeTools.script("brahma", "exit 0")
        let relative = try LaunchAgentPlist.render(program: program, paths: paths,
                                                   environment: ["BRAHMA_CLAUDE": "bin/claude"], defaultHome: fallback)
        #expect((LaunchAgentPlist.decode(relative)?["EnvironmentVariables"] as? [String: String])?["BRAHMA_CLAUDE"] == nil)

        let claude = try FakeTools.script("claude", "echo 2.0.0")
        let installer = ServiceInstaller(paths: paths, launchAgents: try Self.dir("LaunchAgents"), launchctl: FakeLaunchctl(),
                                         environment: ["PATH": "relative/bin:" + claude.deletingLastPathComponent().path],
                                         defaultHome: fallback)
        let pinned = try #require(installer.pinnedEnvironment()["BRAHMA_CLAUDE"])
        #expect(PathBytes.isAbsolute(pinned))
        #expect(URL(fileURLWithPath: pinned).standardizedFileURL.path == claude.standardizedFileURL.path
                || URL(fileURLWithPath: pinned).resolvingSymlinksInPath().path == claude.resolvingSymlinksInPath().path)
        // A program that is not an absolute path is refused before anything is rendered.
        let bareName = try #require(URL(string: "brahma"))
        #expect(throws: ServiceInstallerError.self) {
            _ = try LaunchAgentPlist.render(program: bareName, paths: paths,
                                            environment: [:], defaultHome: fallback)
        }
    }
}
