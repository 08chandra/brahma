import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
import BrahmaSafety

/// Final review F1: the engine's `PATH` is the owner's login shell's, read by the service itself. Real shells (stand-ins and
/// `/bin/sh`) on the real clock, so process tier.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)))
struct LoginPathTests {
    static func paths() throws -> BrahmaPaths {
        let home = try tempDir()
        let paths = BrahmaPaths(home: home, workspaces: try tempDir().appending(path: "workspaces", directoryHint: .isDirectory))
        try DataHomeGuard.lockDown(paths: paths)
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's mode
        return paths
    }

    static let me = LoginPath.Account(user: "owner", shell: nil, home: nil)
    static let launchd = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    /// A stand-in for the login shell: it ignores `-ilc <command>` and does what the test says.
    static func shell(_ body: String) throws -> String { try FakeTools.script("loginshell", body).path }

    @Test func aRealShellAnswersWithItsExportedPath() throws {
        // `/bin/sh -ilc <command>`: the command itself, as the account's shell runs it (a login shell: the system's profile
        // rebuilds the PATH around the entries it was given).
        let answer = LoginPath.ask(shell: "/bin/sh", environment: ["PATH": "/opt/only-login/bin:/usr/bin:/bin", "HOME": "/var/empty"])
        guard case .success(let path) = answer else { Issue.record("\(answer)"); return }
        let entries = path.split(separator: ":").map(String.init)
        #expect(entries.contains("/opt/only-login/bin") && entries.contains("/usr/bin") && entries.contains("/bin"), "\(path)")
        #expect(entries.allSatisfy { $0.hasPrefix("/") })
    }

    @Test func loginEntriesComeFirstAndThePathIsSaved() throws {
        let paths = try Self.paths()
        let shell = try Self.shell("printf '__BRAHMA_PATH__/opt/homebrew/bin:/usr/bin:/Users/o/.nvm/bin__END__'")
        let resolved = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: shell)
        #expect(resolved == LoginPath.Resolved(path: "/opt/homebrew/bin:/usr/bin:/Users/o/.nvm/bin:/bin:/usr/sbin:/sbin", source: .loginShell))
        #expect(resolved.warning == nil)
        let file = paths.runDir.appending(path: LoginPath.fileName)
        #expect(try String(contentsOf: file, encoding: .utf8) == "/opt/homebrew/bin:/usr/bin:/Users/o/.nvm/bin")
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.uint16Value == 0o600)
    }

    /// Only the marked line is read: whatever else a startup file prints (even the marks, earlier) is not the answer; a
    /// relative or empty entry is dropped; a control character or an oversized answer is no answer.
    @Test func onlyTheMarkedLineIsReadAndOnlyAUsablePath() throws {
        func ask(_ body: String) throws -> Result<String, LoginPath.Problem> {
            LoginPath.ask(shell: try Self.shell(body), environment: Self.launchd)
        }
        let noisy = try ask("""
            echo 'Welcome! export PATH=/evil'
            echo '__BRAHMA_PATH__/echoed/earlier__END__'
            head -c 100000 /dev/zero | tr '\\0' 'x'
            printf '__BRAHMA_PATH__'; printf '/opt/a/bin::relative/bin:.:/usr/bin\\n'; printf '__END__'
            """)
        #expect(noisy == .success("/opt/a/bin:/usr/bin"))
        #expect(try ask("echo 'no marks here'") == .failure(LoginPath.Problem("the login shell \(try Self.shell("echo 'no marks here'")) printed no usable PATH")))
        guard case .failure = try ask("printf '__BRAHMA_PATH__/a/bin\\033[31m:/b__END__'") else { Issue.record("a control character passed"); return }
        guard case .failure = try ask("printf '__BRAHMA_PATH__relative:also/relative__END__'") else { Issue.record("no absolute entry passed"); return }
        guard case .failure = try ask("printf '__BRAHMA_PATH__/'; head -c \(LoginPath.maxBytes + 10) /dev/zero | tr '\\0' 'a'; printf '__END__'") else {
            Issue.record("an oversized PATH passed"); return
        }
        // More output than is kept, with no marks inside what is kept: no answer, and no hang.
        guard case .failure = try ask("head -c 2000000 /dev/zero | tr '\\0' 'x'; printf '__BRAHMA_PATH__/late/bin__END__'") else {
            Issue.record("output past the cap was read"); return
        }
    }

    /// A shell that hangs is ended at the bound; one that fails says its status; either way the saved copy is used, and
    /// with none the engine keeps the `PATH` it has and says tools may be missing and why.
    @Test func hangFailureAndGarbageFallBackToTheSavedPathThenToNone() throws {
        let paths = try Self.paths()
        let hang = try Self.shell("sleep 600"), fail = try Self.shell("exit 3"), garbage = try Self.shell("echo garbage")
        let begun = AwakeTime.uptime()
        let none = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: hang, timeout: .milliseconds(300))
        #expect(AwakeTime.uptime() - begun < 20, "bounded")
        #expect(none.source == .unavailable && none.path == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(none.problem == "the login shell \(hang) did not answer within 1 seconds")
        let warning = try #require(none.warning)
        #expect(warning.contains("may be missing") && warning.contains("did not answer") && warning.contains("restart the engine: Settings › Engine › Restart, or brahma engine restart") && !warning.contains("Retry"))
        #expect(!FileManager.default.fileExists(atPath: paths.runDir.appending(path: LoginPath.fileName).path))

        let good = try Self.shell("printf '__BRAHMA_PATH__/opt/homebrew/bin:/usr/bin__END__'")
        #expect(LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: good).source == .loginShell)
        for (shell, why) in [(hang, "did not answer"), (fail, "ended with status 3"), (garbage, "printed no usable PATH")] {
            let kept = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: shell, timeout: .milliseconds(300))
            #expect(kept.source == .saved, "\(why)")
            #expect(kept.path == "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin")
            #expect(kept.problem?.contains(why) == true, "\(kept.problem ?? "")")
            #expect(kept.warning == nil, "the saved PATH is in use: nothing is missing")
            #expect(kept.line.contains("saved from an earlier start") && kept.line.contains(why))
        }
        let missing = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: "/nonexistent/shell")
        #expect(missing.source == .saved && missing.problem == "the login shell /nonexistent/shell is not a program the engine can run")
    }

    /// A shell that printed its answer and then does not end (a startup file's job), or that left a child behind holding its
    /// output, has answered; neither holds the start up past the bound.
    @Test func aShellThatLeavesChildrenBehindDoesNotHoldTheStartUp() throws {
        let paths = try Self.paths()
        let lingering = try Self.shell("printf '__BRAHMA_PATH__/opt/a/bin__END__'; sleep 600")
        var begun = AwakeTime.uptime()
        let first = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: lingering, timeout: .milliseconds(500))
        #expect(first.source == .loginShell && first.path.hasPrefix("/opt/a/bin:"))
        #expect(AwakeTime.uptime() - begun < 20)
        // A child in a session of its own, holding the shell's stdout: outside the group the bound's kill reaches.
        let orphaning = try Self.shell("/usr/bin/perl -e 'use POSIX; exit 0 if fork; POSIX::setsid(); sleep 20' & printf '__BRAHMA_PATH__/opt/b/bin__END__'")
        begun = AwakeTime.uptime()
        let second = LoginPath.resolve(paths: paths, environment: Self.launchd, account: Self.me, shell: orphaning, timeout: .seconds(3))
        #expect(second.source == .loginShell && second.path.hasPrefix("/opt/b/bin:"))
        #expect(AwakeTime.uptime() - begun < 15, "the output is not waited on past the drain")
    }

    /// Review L7: the shell runs in a session of its own, so with no controlling terminal: started from a terminal
    /// (`brahma engine serve` by hand) an interactive shell would otherwise be stopped for the terminal and give nothing.
    @Test func theShellLeadsASessionOfItsOwn() throws {
        // getsid(0), asked by a child of the shell (SYS_getsid is 310 on macOS): the shell's own pid when it leads one.
        let shell = try Self.shell("sid=$(/usr/bin/perl -e 'print syscall(310, 0)'); printf '__BRAHMA_PATH__/sid/%s:/pid/%s__END__' \"$sid\" \"$$\"")
        guard case .success(let path) = LoginPath.ask(shell: shell, environment: Self.launchd) else { Issue.record("no answer"); return }
        let parts = path.split(separator: ":").map { String($0.split(separator: "/").last ?? "") }
        try #require(parts.count == 2)
        #expect(parts[0] == parts[1], "the shell is its session's leader: \(path)")
        #expect(Int32(parts[0]) != getsid(0), "not this process's session")
    }

    /// csh and tcsh refuse `-ilc`: `/bin/zsh` is asked for such an account. And a service told to ask nobody says so.
    @Test func cshAccountsAreAskedThroughZshAndNobodyAskedIsSaid() throws {
        let paths = try Self.paths()
        let roots = [paths.home, paths.workspaces]
        for shell in ["/bin/csh", "/bin/tcsh"] {
            let account = LoginPath.Account(user: "o", shell: shell, home: "/Users/o")
            #expect(LoginPath.shell(account: account, environment: ["SHELL": shell], forbiddenRoots: roots) == "/bin/zsh")
        }
        #expect(LoginPath.shell(account: nil, environment: ["SHELL": "/bin/tcsh"], forbiddenRoots: roots) == "/bin/zsh")
        // Review M4: the status line says which shell answered, and that the account's own could not be asked (what only
        // `.tcshrc` sets is not in this PATH). The real /bin/zsh is asked here, with a home of the test's own.
        let home = try tempDir()
        let asked = LoginPath.resolve(paths: paths, environment: ["PATH": "/usr/bin:/bin", "HOME": home.path],
                                      account: LoginPath.Account(user: "o", shell: "/bin/tcsh", home: home.path), timeout: .seconds(30))
        #expect(asked.source == .loginShell, "\(asked)")
        #expect(asked.instead == LoginPath.Instead(asked: "/bin/zsh", login: "tcsh"))
        #expect(asked.line == "from /bin/zsh (your login shell tcsh can't be asked)")
        #expect(LoginPath.Resolved(path: "/usr/bin", source: .loginShell).line == "from the login shell")
        #expect(LoginPath.cshName("/bin/csh") == "csh" && LoginPath.cshName("/opt/x/tcsh") == "tcsh" && LoginPath.cshName("/bin/zsh") == nil)
        let quiet = LoginPath.notAsked(environment: ["PATH": "/usr/bin:/bin"])
        #expect(quiet == LoginPath.Resolved(path: "/usr/bin:/bin", source: .notAsked))
        #expect(quiet.line == "not asked (BRAHMA_LOGIN_SHELL=none)" && quiet.warning == nil)
    }

    /// Request threads read the environment the process started with: the copy does not follow the live one (which a
    /// start changes under them), and it is what the login `PATH` is merged with and what "not asked" reports.
    @Test func theEnvironmentIsTheOneTheProcessStartedWith() throws {
        let started = ServiceEnvironment.atStart
        let name = "BRAHMA_TEST_LATER_\(getpid())_\(UInt32.random(in: 0...UInt32.max))"
        setenv(name, "1", 1)
        defer { unsetenv(name) }
        #expect(ProcessInfo.processInfo.environment[name] == "1")
        #expect(ServiceEnvironment.atStart[name] == nil && ServiceEnvironment.atStart == started)
        #expect(LoginPath.notAsked().path == started["PATH"] ?? LoginPath.launchdPath)
        let paths = try Self.paths()
        let login = try FakeTools.bin(["node": "exit 0"])
        let shell = try FakeTools.script("loginshell", "printf '__BRAHMA_PATH__\(login.path)__END__'").path
        let resolved = LoginPath.resolve(paths: paths, account: Self.me, shell: shell)
        #expect(resolved.path == ToolEnvironment.mergePath(login: login.path, current: started["PATH"] ?? LoginPath.launchdPath))
    }

    /// The saved copy is honoured only as the engine wrote it: a plain 0600 file of this user with one name, holding a
    /// usable `PATH`.
    @Test func theSavedPathIsReadOnlyFromAPrivatePlainFile() throws {
        let paths = try Self.paths()
        let file = paths.runDir.appending(path: LoginPath.fileName)
        LoginPath.save("/opt/homebrew/bin:/usr/bin", paths: paths)
        #expect(LoginPath.saved(paths: paths) == "/opt/homebrew/bin:/usr/bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)   // exec-bit fixture: a mode others can read
        #expect(LoginPath.saved(paths: paths) == nil)
        try FileManager.default.removeItem(at: file)
        let elsewhere = try tempDir().appending(path: "planted")
        try Data("/planted/bin".utf8).write(to: elsewhere)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: elsewhere.path)   // exec-bit fixture: 0600 like the real one
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        #expect(LoginPath.saved(paths: paths) == nil, "a link is never followed")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.linkItem(at: elsewhere, to: file)
        #expect(LoginPath.saved(paths: paths) == nil, "a file with another name is not the engine's")
        try FileManager.default.removeItem(at: file)
        try Data("relative/bin\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)   // exec-bit fixture: 0600
        #expect(LoginPath.saved(paths: paths) == nil)
        // A save replaces whatever is there.
        LoginPath.save("/opt/x/bin", paths: paths)
        #expect(LoginPath.saved(paths: paths) == "/opt/x/bin")
    }

    /// The shell is the account's (the passwd entry); `SHELL` only when that names none; never one inside the data home or
    /// the workspaces. The shell runs with the account's variables and nothing of Brahma's.
    @Test func theShellIsThePasswdEntrysAndRunsWithTheAccountsVariables() throws {
        let paths = try Self.paths()
        let roots = [paths.home, paths.workspaces]
        let account = try #require(LoginPath.account())
        #expect(account.user == NSUserName())
        #expect(account.shell?.hasPrefix("/") == true)
        let withShell = LoginPath.Account(user: "o", shell: "/bin/bash", home: "/Users/o")
        #expect(LoginPath.shell(account: withShell, environment: ["SHELL": "/bin/sh"], forbiddenRoots: roots) == "/bin/bash")
        let noShell = LoginPath.Account(user: "o", shell: nil, home: "/Users/o")
        #expect(LoginPath.shell(account: noShell, environment: ["SHELL": "/bin/sh"], forbiddenRoots: roots) == "/bin/sh")
        #expect(LoginPath.shell(account: nil, environment: [:], forbiddenRoots: roots) == "/bin/zsh")
        let planted = paths.home.appending(path: "sh")
        try FakeTools.install(at: planted, "exit 0")
        let inHome = LoginPath.Account(user: "o", shell: planted.path, home: nil)
        #expect(LoginPath.shell(account: inHome, environment: ["SHELL": "/bin/sh"], forbiddenRoots: roots) == "/bin/zsh",
                "a shell inside the data home is never run, and SHELL does not stand in for a passwd entry that names one")
        // A shell the environment names is held to the same rule, and nothing stands in for it.
        let refused = LoginPath.resolve(paths: paths, environment: Self.launchd, account: withShell, shell: planted.path)
        #expect(refused.source == .unavailable && refused.problem == "the login shell \(planted.path) is not a program the engine can run")
        let env = LoginPath.shellEnvironment(account: withShell, shell: "/bin/bash",
                                             environment: ["PATH": "/usr/bin:/bin", "TMPDIR": "/tmp/x", "BRAHMA_HOME": "/h", "ANTHROPIC_API_KEY": "k"])
        #expect(env == ["PATH": "/usr/bin:/bin", "SHELL": "/bin/bash", "HOME": "/Users/o", "USER": "o", "LOGNAME": "o", "TMPDIR": "/tmp/x"])
    }
}

/// Final review F1, in a running service: the `PATH` is ready before any tool is resolved and reaches what the engine
/// starts. This suite sets the test process's own `PATH` (as the service sets its process's) and puts it back.
@Suite(.scratch, .processTier, .serialized, .timeLimit(.minutes(3)))
struct ServiceLoginPathTests {
    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T
        init(_ value: T) { stored = value }
        var value: T { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    /// A directory only the login shell's `PATH` has, holding `node`; a `claude` that starts through `env node` (as an npm
    /// install's does); a login shell that answers with that directory first.
    struct Fixture {
        let loginBin: URL, claude: URL, shell: String
        init() throws {
            loginBin = try FakeTools.bin(["node": "echo '2.1.306 (Claude Code)'"])
            // What an npm install's `#!/usr/bin/env node` does: `node` is looked up on the PATH, and without it nothing runs.
            claude = try FakeTools.script("claude", "exec /usr/bin/env node \"$0\" \"$@\"")
            shell = try FakeTools.script("loginshell", "printf '__BRAHMA_PATH__\(loginBin.path):/usr/bin:/bin__END__'").path
        }
    }

    @Test func theLoginPathIsReadyBeforeAnyToolAndReachesTurnsChecksPreviewsAndReleases() async throws {
        let before = ProcessInfo.processInfo.environment
        defer {
            for name in ["PATH", "USER", "LOGNAME", "SHELL"] {
                if let old = before[name] { setenv(name, old, 1) } else { unsetenv(name) }
            }
        }
        let fixture = try Fixture()
        #expect(!(before["PATH"] ?? "").contains(fixture.loginBin.path))
        // Without the login PATH an `env node` claude cannot start at all.
        #expect(await Doctor.cliVersion(claudePath: fixture.claude.path) == nil)

        let h = try ServiceHarness()
        let (company, _) = try ServiceLifecycleTests.seed(h)
        let pathAtTools = Box<String?>(nil), version = Box<String?>(nil), runner = Box<ClaudeProcessRunner?>(nil)
        var deps = h.deps()
        let shell = fixture.shell, claude = fixture.claude.path, home = h.paths
        deps.prepareEnvironment = { LoginPath.prepare(paths: $0, shell: shell) }
        deps.tools = {
            pathAtTools.value = ProcessInfo.processInfo.environment["PATH"]
            return .success(EngineTools(claudePath: claude, mcpExecutable: "/tmp/brahma"))
        }
        deps.startDoctor = { path, _ in
            version.value = await Doctor.cliVersion(claudePath: path)
            return StartDoctor(report: version.value == nil ? failingReport : passingReport, saved: false)
        }
        deps.makeOrchestrator = { store, tools, hold in
            // As `engine serve` builds them: the runner and the engine take this process's environment as it is now.
            let real = ClaudeProcessRunner(claudePath: tools.claudePath)
            runner.value = real
            return Orchestrator(store: store, runner: StubRunner(mode: .hangUntilCancelled), paths: home, mcpExecutable: tools.mcpExecutable,
                                claudePath: tools.claudePath, vault: MemoryVault(), ownerPresence: .present, initialServiceHold: hold)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let login = fixture.loginBin.path
        func entries(_ environment: [String: String]) -> [String] { (environment["PATH"] ?? "").split(separator: ":").map(String.init) }

        #expect(pathAtTools.value?.hasPrefix(login + ":") == true, "ready before the tools were resolved: \(pathAtTools.value ?? "nil")")
        #expect(version.value == "2.1.306", "claude as an env node script starts")
        let core = h.service.core
        let orchestrator = try #require(await core.orchestrator)
        // A turn's environment.
        let turns = try #require(runner.value)
        #expect(entries(ChildEnvironment.make(base: turns.baseEnvironment, purpose: .claude)).contains(login))
        // A check's.
        let checkBase = await orchestrator.checkBaseEnvironment
        #expect(entries(ChildEnvironment.make(base: checkBase, extra: ["BRAHMA_AGENT_ID": "check"], purpose: .check)).contains(login))
        // A preview's.
        let previewBase = await orchestrator.previewRunner.baseEnvironment
        #expect(entries(PreviewContext.environment(base: previewBase, port: 4000)).contains(login))
        // A release step's.
        let releaseBase = await orchestrator.releaseExecutor.environment
        #expect(entries(ChildEnvironment.make(base: releaseBase, extra: ["BRAHMA_AGENT_ID": "release"], purpose: .check)).contains(login))
        // The account's own variables, as a login session has them.
        let account = try #require(LoginPath.account())
        for base in [turns.baseEnvironment, checkBase] {
            #expect(base["USER"] == account.user && base["LOGNAME"] == account.user)
            #expect(base["SHELL"] == account.shell)
        }
        _ = company

        // Status, the log and the saved copy say which PATH is in use.
        let client = h.client()
        var status = try await client.status()
        #expect(status.toolPath == ToolPathLine(source: "loginShell", detail: "from the login shell", warning: nil))
        #expect(try String(contentsOf: home.runDir.appending(path: LoginPath.fileName), encoding: .utf8) == "\(login):/usr/bin:/bin")
        func log() throws -> String { try String(contentsOf: home.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8) }
        #expect(try log().contains("engine PATH from the login shell"))

        // Review L1: a Recheck of the running engine asks the shell again and changes nothing of this process. The same
        // PATH: nothing to say.
        let processPath = ProcessInfo.processInfo.environment["PATH"]
        let turnPath = turns.baseEnvironment["PATH"]
        let looks = Counter()
        await core.setLook { looks.next(); return LoginPath.resolve(paths: $0, shell: shell) }
        /// A Recheck, and the status once the look it makes has been taken in (`settled`).
        func recheck(_ settled: (EngineStatusReport) -> Bool = { _ in true }) async throws -> EngineStatusReport {
            let before = looks.value
            _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
            var last = try await client.status()
            for _ in 0..<600 {
                if looks.value > before, settled(last) { break }
                try await Task.sleep(for: .milliseconds(50))
                last = try await client.status()
            }
            // One more read after the look returned: what it found is in by then.
            try await Task.sleep(for: .milliseconds(200))
            return try await client.status()
        }
        status = try await recheck()
        #expect(status.toolPath == ToolPathLine(source: "loginShell", detail: "from the login shell", warning: nil))

        // A shell that now hangs: the engine keeps what it runs with, and that is logged.
        let hang = try FakeTools.script("loginshell", "sleep 600").path
        await core.setLook { looks.next(); return LoginPath.resolve(paths: $0, shell: hang, timeout: .milliseconds(300)) }
        status = try await recheck { $0.toolPath?.source == "saved" }
        #expect(status.toolPath?.source == "saved" && status.toolPath?.warning == nil, "the saved copy is the PATH it runs with")

        // Another PATH now (a tool installed since): saved for the next start, and said; this process, and what the
        // engine captured from it, stay as they are.
        let newBin = try FakeTools.bin(["gh": "exit 0"])
        let changed = try FakeTools.script("loginshell", "printf '__BRAHMA_PATH__\(newBin.path):\(login):/usr/bin:/bin__END__'").path
        await core.setLook { looks.next(); return LoginPath.resolve(paths: $0, shell: changed) }
        status = try await recheck { $0.toolPath?.source == "found" }
        let line = try #require(status.toolPath)
        #expect(line.source == "found" && line.detail == "found now; restart the engine to use it")
        // Review M3: this engine runs with a login PATH, so the line is all: a login PATH that differs in every shell (fnm's
        // directory of the shell's pid) would warn at each Recheck, and no restart would cure it.
        #expect(line.warning == nil)
        #expect(status.doctor?.warned == 0)
        #expect(ProcessInfo.processInfo.environment["PATH"] == processPath, "no setenv on a running engine")
        #expect(turns.baseEnvironment["PATH"] == turnPath)
        #expect(await orchestrator.checkBaseEnvironment["PATH"] == turnPath)
        #expect(try String(contentsOf: home.runDir.appending(path: LoginPath.fileName), encoding: .utf8) == "\(newBin.path):\(login):/usr/bin:/bin")
        #expect(try log().contains("login shell's PATH differs from the running engine's"))
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// With neither the shell nor a saved copy the engine still starts, on the `PATH` it has, and its status carries the
    /// warning the doctor and the banner show: tools may be missing, why, and what to do.
    @Test func withNeitherTheEngineRunsAndSaysToolsMayBeMissing() async throws {
        let before = ProcessInfo.processInfo.environment
        defer {
            for name in ["PATH", "USER", "LOGNAME", "SHELL"] {
                if let old = before[name] { setenv(name, old, 1) } else { unsetenv(name) }
            }
        }
        let h = try ServiceHarness()
        var deps = h.deps()
        let fail = try FakeTools.script("loginshell", "exit 7").path
        deps.prepareEnvironment = { LoginPath.prepare(paths: $0, shell: fail) }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        #expect(ProcessInfo.processInfo.environment["PATH"] == before["PATH"])
        let client = h.client()
        let status = try await client.status()
        let line = try #require(status.toolPath)
        #expect(line.source == "unavailable")
        let warning = try #require(line.warning)
        #expect(warning.contains("ended with status 7") && warning.contains("may be missing") && warning.contains("restart the engine: Settings › Engine › Restart, or brahma engine restart") && !warning.contains("Retry"))
        #expect(status.doctor?.warned == 1, "counted among the doctor's warnings")
        let log = try String(contentsOf: h.paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
        #expect(log.contains("engine PATH is launchd's only"))

        // Review M3: this engine runs without a login PATH, so one found at a Recheck is worth a warning: a restart takes it.
        let bin = try FakeTools.bin(["gh": "exit 0"])
        let good = try FakeTools.script("loginshell", "printf '__BRAHMA_PATH__\(bin.path):/usr/bin:/bin__END__'").path
        await h.service.core.setLook { LoginPath.resolve(paths: $0, shell: good) }
        _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        var found = try await client.status()
        for _ in 0..<600 where found.toolPath?.source != "found" {
            try await Task.sleep(for: .milliseconds(50))
            found = try await client.status()
        }
        #expect(found.toolPath?.detail == "found now; restart the engine to use it")
        #expect(found.toolPath?.warning?.contains("started without it") == true)
        #expect(found.toolPath?.warning?.contains("Settings › Engine › Restart, or brahma engine restart") == true)
        #expect(found.toolPath?.warning?.contains("Retry") == false)
        #expect(found.doctor?.warned == 1, "counted among the doctor's warnings")
        #expect(ProcessInfo.processInfo.environment["PATH"] == before["PATH"], "no setenv on a running engine")
        await client.close()
        #expect(try await h.stop() == 0)
    }
}

extension ServiceCore {
    /// Tests: another `prepareEnvironment` for the next Recheck.
    func setPrepare(_ prepare: @escaping @Sendable (BrahmaPaths) -> LoginPath.Resolved?) { prepareOverride = prepare }
    /// Tests: another `lookAtEnvironment` for the next Recheck of the running engine.
    func setLook(_ look: @escaping @Sendable (BrahmaPaths) -> LoginPath.Resolved?) { lookOverride = look }
}
