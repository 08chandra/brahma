import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Plan R Task 17: the installer's test that starts a real process (`UnmanagedLauncher.spawn` of a fake `brahma`), in the
/// process tier; its unit siblings are `ServiceInstallerTests`.
@Suite(.scratch, .processTier) struct ServiceInstallerProcessTests {
    /// Ruling 6: the unmanaged child's environment is exactly the plist's allowlist, plus launchd's own `PATH` and the
    /// session's `HOME`/`TMPDIR` (what launchd gives a job); on a data home of its own also the user home it was given. The fake program records what it was given.
    @Test func unmanagedSpawnCarriesEnv() async throws {
        let s = try ServiceInstallerTests.setup()
        let out = try tempDir().appending(path: "env.txt")
        // `/usr/bin/env` straight from the script's exec: the shell adds `PWD`, `SHLVL` and `_` of its own, dropped below.
        let program = try FakeTools.script("brahma", "exec /usr/bin/env > '\(out.path)'")
        let given = ["BRAHMA_HOME": s.paths.home.path, "BRAHMA_WORKSPACES": s.paths.workspaces.path, "BRAHMA_OWNER_KEY_STORE": "file",
                     "BRAHMA_SECRET_STORE": "file", "BRAHMA_CLAUDE": "/opt/claude/bin/claude", "PATH": "/Users/x/.cargo/bin:/usr/bin",
                     "ANTHROPIC_API_KEY": "sk-never-passed", "SSH_AUTH_SOCK": "/tmp/agent", "HOME": "/Users/x", "TMPDIR": "/tmp/x/",
                     "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib", "BRAHMA_TURN_MARK": "t", "CFFIXED_USER_HOME": "/Users/x/given"]
        let pid = try UnmanagedLauncher.spawn(program: program, paths: s.paths, environment: given, defaultHome: s.fallback)
        #expect(pid > 0)
        let written = await eventually(within: .seconds(20)) {
            ((try? String(contentsOf: out, encoding: .utf8)) ?? "").hasSuffix("\n")
        }
        try #require(written, "the fake program never ran")
        var env: [String: String] = [:]
        for line in try String(contentsOf: out, encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { env[String(parts[0])] = String(parts[1]) }
        }
        for shell in ["PWD", "SHLVL", "_", "OLDPWD"] { env[shell] = nil }
        #expect(env == ["BRAHMA_HOME": BrahmaPaths.ownerCanonical(s.paths.home).path, "BRAHMA_WORKSPACES": BrahmaPaths.ownerCanonical(s.paths.workspaces).path,
                        "BRAHMA_OWNER_KEY_STORE": "file", "BRAHMA_SECRET_STORE": "file", "BRAHMA_CLAUDE": "/opt/claude/bin/claude",
                        "PATH": UnmanagedLauncher.launchdPath, "HOME": "/Users/x", "TMPDIR": "/tmp/x/",
                        "CFFIXED_USER_HOME": "/Users/x/given"], "\(env)")
        #expect(ProcessTable.entry(pid).map { $0.pgid == pid } ?? true, "the child leads a session of its own")
    }
}

/// Polls `condition` every 50 ms until it holds or `limit` passed (awake time); whether it held.
private func eventually(within limit: Duration, _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = AwakeTime.uptime() + Double(limit.components.seconds)
    while !condition() {
        if AwakeTime.uptime() >= deadline { return false }
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return condition() }
    }
    return true
}
