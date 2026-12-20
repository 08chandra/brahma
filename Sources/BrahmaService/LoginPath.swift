import Foundation
import BrahmaCore
import BrahmaSafety
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The engine's `PATH` (final review F1). launchd starts the service with `/usr/bin:/bin:/usr/sbin:/sbin`, and so does an
/// unmanaged run; the owner's tools (Homebrew, nvm, mise: `node`, `gh`, `rclone`, a `claude` that is an `env node` script)
/// are on the `PATH` their login shell builds. The app's in-process engine ran with that `PATH` merged in; the service
/// computes it itself, at every start and at a Recheck, before any tool is resolved:
///
/// - the login shell is the account's (the passwd entry; `SHELL` only when that names none), started by the kernel's `Spawn`
///   with no stdin, bounded by `timeout`, its output capped, and only the marked line read. Nothing else it prints or sets
///   is taken over;
/// - the `PATH` it gives is kept in `<home>/run/login-path` (0600 in the 0700 run directory, which no agent can write) and
///   used when the shell later fails or hangs;
/// - with neither, the engine runs on launchd's `PATH` and says so (`Resolved.problem`: the doctor and the banner).
///
/// `USER`, `LOGNAME` and `SHELL` are the passwd entry's, as a login session has them (an unmanaged run carries none).
public enum LoginPath {
    public static let fileName = "login-path"
    public static let timeout: Duration = .seconds(3)
    /// What is kept of the shell's output (a startup file may print anything before the marked line).
    public static let outputCap = 256 * 1024
    /// The longest `PATH` taken from a shell or from the saved file.
    public static let maxBytes = 16 * 1024
    static let startMark = "__BRAHMA_PATH__", endMark = "__END__"
    /// `printenv` and not `"$PATH"`: a shell whose `PATH` is a list (fish) still exports it joined by colons.
    static let command = "printf \(startMark); /usr/bin/printenv PATH; printf \(endMark)"

    /// The account as the system has it.
    public struct Account: Equatable, Sendable {
        public var user: String
        public var shell: String?
        public var home: String?
        public init(user: String, shell: String?, home: String?) {
            self.user = user
            self.shell = shell
            self.home = home
        }
    }

    public enum Source: String, Codable, Equatable, Sendable {
        /// The login shell answered now.
        case loginShell
        /// It did not; the `PATH` an earlier start saved is in use.
        case saved
        /// Neither: the engine runs on the `PATH` it was started with.
        case unavailable
        /// Nobody was asked (`BRAHMA_LOGIN_SHELL=none`, a test's or a script's service): the `PATH` it was started with.
        case notAsked
    }

    /// How the owner restarts the engine (a `PATH` is taken only at a start).
    public static let restartHow = "Settings › Engine › Restart, or brahma engine restart"
    /// `ToolPathLine.source` and its texts when a Recheck of a running engine read a `PATH` other than the one it runs with.
    public static let foundSource = "found"
    public static let foundLine = "found now; restart the engine to use it"
    /// Only for an engine that runs without a login `PATH` (review M3).
    public static let foundWarning = "Your login shell's PATH was read now, and the running engine started without it. "
        + "The engine keeps its own until it restarts: \(restartHow)."

    /// Another shell was asked than the account's (review M4): a csh or tcsh account, which cannot be asked.
    public struct Instead: Equatable, Sendable {
        /// The shell that was asked (`/bin/zsh`).
        public var asked: String
        /// The account's shell by name: `csh` or `tcsh`.
        public var login: String
    }

    public struct Resolved: Equatable, Sendable {
        /// The `PATH` the engine and its children run with: the login entries first, then those it was started with.
        public var path: String
        public var source: Source
        /// Why the login shell gave no `PATH` now (`saved`, `unavailable`).
        public var problem: String?
        /// The shell that answered when it is not the account's own (`loginShell` only).
        public var instead: Instead?
        public init(path: String, source: Source, problem: String? = nil, instead: Instead? = nil) {
            self.path = path
            self.source = source
            self.problem = problem
            self.instead = instead
        }

        /// What the owner reads when tools may be missing (`unavailable`), nil otherwise.
        public var warning: String? {
            guard source == .unavailable else { return nil }
            // The engine runs without the login `PATH`; it is asked again at its next start.
            return "The engine could not read your login shell's PATH (\(problem ?? "no reason given")), and none is saved from an "
                + "earlier start. Tools installed outside /usr/bin and /bin (Homebrew, nvm: node, gh, rclone) may be missing in "
                + "agent turns, checks, previews and deploys. Check that a new Terminal window opens without an error, then restart "
                + "the engine: \(LoginPath.restartHow)."
        }

        /// One line for `brahma engine status` and the doctor.
        public var line: String {
            switch source {
            case .loginShell: instead.map { "from \($0.asked) (your login shell \($0.login) can't be asked)" } ?? "from the login shell"
            case .saved: "saved from an earlier start (\(problem ?? "the login shell gave none now"))"
            case .unavailable: "launchd's only: \(problem ?? "the login shell gave none"); tools installed with Homebrew or nvm may be missing"
            case .notAsked: "not asked (\(LoginPath.environmentKey)=none)"
            }
        }
    }

    /// The passwd entry of `uid` (`getpwuid_r`), nil when there is none.
    public static func account(uid: uid_t = getuid()) -> Account? {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        guard getpwuid_r(uid, &entry, &buffer, buffer.count, &result) == 0, result != nil, let name = entry.pw_name else { return nil }
        let user = String(cString: name)
        guard !user.isEmpty else { return nil }
        let shell = entry.pw_shell.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        let home = entry.pw_dir.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        return Account(user: user, shell: shell, home: home)
    }

    /// The shell to ask: the passwd entry's; `SHELL` only when that names none; `/bin/zsh` last. One that is not an absolute
    /// path to an executable outside the data home and the workspaces (`ToolPaths`' rules) is passed over.
    /// `BRAHMA_LOGIN_SHELL`, a switch for tests and scripts: `none`, and no shell is asked (the engine keeps the `PATH` it
    /// has; every test's environment sets this, so no test runs the owner's own startup files); an absolute path, and that
    /// shell is asked in place of the account's. It counts only with a data home that is not the default one (as
    /// `--skip-doctor` does, `UnmanagedLauncher.skipDoctorRefusal`): the owner's own engine always asks the account's shell,
    /// and no variable makes it run another program at its start. `LaunchAgentPlist.environment` never carries it for the
    /// default home either.
    public static let environmentKey = "BRAHMA_LOGIN_SHELL"

    /// Whom the environment says to ask.
    public enum Asked: Equatable, Sendable {
        case account
        case nobody
        case shell(String)
    }

    public static func asked(environment: [String: String], paths: BrahmaPaths, defaultHome: URL = LaunchAgentPlist.defaultHome) -> Asked {
        guard let value = carried(environment[environmentKey], paths: paths, defaultHome: defaultHome) else { return .account }
        return value == "none" ? .nobody : .shell(value)
    }

    /// The value as it counts and is carried over: `none` or an absolute path, and only for a data home that is not the
    /// default one; anything else is as if not set.
    static func carried(_ value: String?, paths: BrahmaPaths, defaultHome: URL = LaunchAgentPlist.defaultHome) -> String? {
        guard !LaunchAgentPlist.isDefault(home: LaunchAgentPlist.canonicalHome(paths.home), defaultHome: defaultHome) else { return nil }
        return carried(value)
    }

    /// The value as it is carried over: `none` or an absolute path; anything else is not set.
    static func carried(_ value: String?) -> String? {
        guard let value, value == "none" || PathBytes.isAbsolute(value) else { return nil }
        return value
    }

    /// A shell named by the environment, when it may be run: never a program inside the data home or the workspaces.
    static func permitted(_ shell: String, forbiddenRoots: [URL]) -> String? {
        let url = URL(fileURLWithPath: shell)
        return ToolPaths.lookup(url.lastPathComponent, path: url.deletingLastPathComponent().path, forbiddenRoots: forbiddenRoots)
    }

    /// csh and tcsh by the program's name, nil for any other.
    static func cshName(_ shell: String?) -> String? {
        guard let shell else { return nil }
        let name = URL(fileURLWithPath: shell).lastPathComponent
        return name == "csh" || name == "tcsh" ? name : nil
    }
    /// How long the output is still read after the shell itself ended (`runInSession`).
    static let drainAfterExit: Double = 0.3

    static func shell(account: Account?, environment: [String: String], forbiddenRoots: [URL]) -> String? {
        let candidates = [account?.shell, account?.shell == nil ? environment["SHELL"] : nil, "/bin/zsh"].compactMap { $0 }
        return candidates.first { candidate in
            guard PathBytes.isAbsolute(candidate) else { return false }
            let url = URL(fileURLWithPath: candidate)
            // csh and tcsh refuse `-ilc` (`-l` only alone): `/bin/zsh` is asked for such an account, which gives the
            // system's `PATH` (`/etc/paths`, `/etc/paths.d`: Homebrew's installer puts itself there) and not what only
            // `.cshrc`, `.tcshrc` or `.login` set; the status line says so (`Resolved.instead`).
            guard cshName(candidate) == nil else { return false }
            return ToolPaths.lookup(url.lastPathComponent, path: url.deletingLastPathComponent().path, forbiddenRoots: forbiddenRoots) != nil
        }
    }

    /// The `PATH` between the marks, when it is one this engine will use: every entry an absolute path, no control
    /// character, at most `maxBytes`. Relative and empty entries are dropped (they would name a child's working directory).
    static func marked(in output: Data) -> String? {
        let text = String(decoding: output, as: UTF8.self)
        // The last pair: a startup file that echoes the command line cannot stand in for the answer.
        guard let end = text.range(of: endMark, options: .backwards),
              let start = text.range(of: startMark, options: .backwards, range: text.startIndex..<end.lowerBound) else { return nil }
        return usable(String(text[start.upperBound..<end.lowerBound]))
    }

    static func usable(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxBytes,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let path = Spawn.sanitizedPath(trimmed)
        return path.isEmpty ? nil : path
    }

    /// Asks `shell` (a login, interactive shell, as Terminal starts one) for its `PATH`. Blocking, for at most about
    /// `timeout` plus the kill grace and `Spawn.drainAfterExit` (a child the shell left behind holding its output).
    static func ask(shell: String, environment: [String: String], timeout: Duration = LoginPath.timeout) -> Result<String, Problem> {
        let run: SessionRun
        do { run = try runInSession(shell, ["-ilc", command], environment: environment, timeout: timeout) } catch {
            return .failure(Problem("the login shell \(shell) could not be started (\(error))"))
        }
        // A shell that printed its answer and then did not end (a startup file's background job) has answered.
        if let path = marked(in: run.output) { return .success(path) }
        guard let status = run.status else {
            return .failure(Problem("the login shell \(shell) did not answer within \(max(1, Int(timeout.components.seconds))) seconds"))
        }
        if status != 0 { return .failure(Problem("the login shell \(shell) ended with status \(status) and gave no PATH")) }
        return .failure(Problem("the login shell \(shell) printed no usable PATH"))
    }

    /// What a bounded run in a session of its own gave: its output (at most `outputCap` bytes) and its exit status, nil
    /// when it had not ended at the bound.
    struct SessionRun {
        var output: Data
        var status: Int32?
    }

    /// Runs `executable` in a session of its own, so with no controlling terminal: an interactive shell started from a
    /// terminal (`brahma engine serve` by hand) would otherwise take the terminal's job control, be stopped, and give no
    /// `PATH`. No stdin, stderr dropped, stdout read until the output ends or `timeout` passed (to its end, not only to the
    /// marked answer: the last marked pair counts, and a shell's start files may print one of their own first). Then the whole session's group is killed and the leader reaped on a thread of its own: nothing it left behind
    /// (a child holding the output open, one that left the group) is waited for.
    static func runInSession(_ executable: String, _ arguments: [String], environment: [String: String], timeout: Duration) throws -> SessionRun {
        let pipe = try Spawn.pipePair()
        let child: ProcessGroupChild
        do {
            child = try ProcessGroupChild.spawn(executable: executable, arguments: [executable] + arguments, environment: environment,
                                                workingDirectory: URL(fileURLWithPath: "/", isDirectory: true),
                                                output: pipe.write, stderr: -1, newSession: true)
        } catch {
            close(pipe.read); close(pipe.write)
            throw error
        }
        close(pipe.write)
        defer {
            close(pipe.read)
            child.signalGroup(SIGKILL)
            let reaper = Thread { _ = child.finish() }
            reaper.name = "brahma login shell reaper"
            reaper.start()
        }
        _ = fcntl(pipe.read, F_SETFL, fcntl(pipe.read, F_GETFL) | O_NONBLOCK)
        var deadline = AwakeTime.uptime() + Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        var output = Data(), ended = false, leaderGone = false
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while !ended, AwakeTime.uptime() < deadline {
            var waiting = pollfd(fd: pipe.read, events: Int16(POLLIN), revents: 0)
            let left = max(0, deadline - AwakeTime.uptime())
            guard poll(&waiting, 1, Int32(min(left, 0.05) * 1000) + 1) > 0 else {
                // The shell itself ended and something it left behind holds the output open: what it wrote is there within
                // a moment, and nothing more is waited for.
                if !leaderGone, child.hasExited() {
                    leaderGone = true
                    deadline = min(deadline, AwakeTime.uptime() + drainAfterExit)
                }
                continue
            }
            let n = buffer.withUnsafeMutableBytes { Foundation.read(pipe.read, $0.baseAddress, $0.count) }
            if n > 0 {
                // What is past the cap is read and dropped: the shell is never blocked on a full pipe.
                if output.count < outputCap { output.append(contentsOf: buffer[0..<min(n, outputCap - output.count)]) }
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                ended = true
            }
        }
        // The status, once the shell itself has ended (within the bound).
        while !child.hasExited(), AwakeTime.uptime() < deadline { usleep(20_000) }
        return SessionRun(output: output, status: child.hasExited() ? child.waitForExit() : nil)
    }

    public struct Problem: Error, Equatable, CustomStringConvertible, Sendable {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    /// What the login shell runs with: the account's own variables and the `PATH` this process has. Nothing of Brahma's.
    static func shellEnvironment(account: Account?, shell: String, environment: [String: String]) -> [String: String] {
        var env: [String: String] = ["PATH": environment["PATH"] ?? launchdPath, "SHELL": shell]
        if let home = environment["HOME"] ?? account?.home { env["HOME"] = home }
        if let user = account?.user ?? environment["USER"] {
            env["USER"] = user
            env["LOGNAME"] = user
        }
        if let tmp = environment["TMPDIR"], !tmp.isEmpty { env["TMPDIR"] = tmp }
        return env
    }

    static let launchdPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// The login shell's `PATH` now, else the saved one, else none; merged before this process's own (`mergePath`). A
    /// `PATH` the shell gave is saved. `shell` (tests, and `engine serve`'s hidden switch): asked instead of the account's.
    public static func resolve(paths: BrahmaPaths, environment: [String: String] = ServiceEnvironment.atStart,
                               account: Account? = LoginPath.account(), shell override: String? = nil,
                               timeout: Duration = LoginPath.timeout) -> Resolved {
        let current = environment["PATH"] ?? launchdPath
        let asked: Result<String, Problem>
        var instead: Instead?
        let roots = [paths.home, paths.workspaces]
        if let override, permitted(override, forbiddenRoots: roots) == nil {
            asked = .failure(Problem("the login shell \(override) is not a program the engine can run"))
        } else if let shell = override ?? shell(account: account, environment: environment, forbiddenRoots: roots) {
            asked = ask(shell: shell, environment: shellEnvironment(account: account, shell: shell, environment: environment), timeout: timeout)
            if override == nil, let login = cshName(account?.shell ?? environment["SHELL"]) { instead = Instead(asked: shell, login: login) }
        } else {
            asked = .failure(Problem("no login shell was found for this account"))
        }
        switch asked {
        case .success(let login):
            save(login, paths: paths)
            return Resolved(path: ToolEnvironment.mergePath(login: login, current: current), source: .loginShell, instead: instead)
        case .failure(let problem):
            if let kept = saved(paths: paths) {
                return Resolved(path: ToolEnvironment.mergePath(login: kept, current: current), source: .saved, problem: problem.description)
            }
            return Resolved(path: current, source: .unavailable, problem: problem.description)
        }
    }

    /// `resolve`, then this process's environment set from it: `PATH`, and the account's `USER`, `LOGNAME` and `SHELL`.
    /// Everything the engine starts after this (and every lookup of a tool) sees them, as under the app's in-process engine.
    /// `environment`: the one the process started with, so a second start (a Recheck after a failed one) merges with the
    /// same `PATH` as the first and reads nothing of the live block.
    public static func prepare(paths: BrahmaPaths, environment: [String: String] = ServiceEnvironment.atStart,
                               shell override: String? = nil, timeout: Duration = LoginPath.timeout) -> Resolved {
        let account = LoginPath.account()
        let resolved = resolve(paths: paths, environment: environment, account: account, shell: override, timeout: timeout)
        apply(resolved, account: account)
        return resolved
    }

    /// Only before the engine runs (`EngineService.startEngine`): never on a running engine, whose environments are captured
    /// already and whose threads read this one. A variable that already has the value is left alone.
    static func apply(_ resolved: Resolved, account: Account?) {
        func set(_ name: String, _ value: String) {
            // One variable is read (`getenv`), never the whole block.
            if getenv(name).map({ String(cString: $0) }) != value { setenv(name, value, 1) }
        }
        if resolved.source == .loginShell || resolved.source == .saved { set("PATH", resolved.path) }
        guard let account else { return }
        set("USER", account.user)
        set("LOGNAME", account.user)
        if let shell = account.shell { set("SHELL", shell) }
    }

    /// Nobody is asked (`Asked.nobody`): the `PATH` this process has, and its environment as it is.
    public static func notAsked(environment: [String: String] = ServiceEnvironment.atStart) -> Resolved {
        Resolved(path: environment["PATH"] ?? launchdPath, source: .notAsked)
    }

    // MARK: The saved copy

    /// Best effort: a `PATH` that cannot be saved is only not there for a later fallback.
    static func save(_ path: String, paths: BrahmaPaths) {
        do {
            let run = try EngineFiles.openAnchored(paths.runDir)
            try EngineFiles.replaceFile(in: run, relative: fileName, data: Data(path.utf8), mode: 0o600)
        } catch {
            FileHandle.standardError.write(Data("brahma engine: the login shell's PATH could not be saved for a later start\n".utf8))
        }
    }

    /// The saved `PATH`: honoured only from a plain file of this user, mode 0600, with one name, in the run directory opened
    /// without following a link, at most `maxBytes`, and holding a `PATH` this engine would take from a shell.
    static func saved(paths: BrahmaPaths) -> String? {
        let opened: (fd: Int32, st: stat)
        do { opened = try EngineFiles.openAnchored(paths.runDir).openEntry(fileName) } catch { return nil }
        defer { close(opened.fd) }
        let st = opened.st
        guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o7777 == 0o600, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= maxBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
        var got = 0
        while got < bytes.count {
            let n = bytes.withUnsafeMutableBytes { read(opened.fd, $0.baseAddress! + got, $0.count - got) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; return nil }
            if n == 0 { break }
            got += n
        }
        return usable(String(decoding: bytes[0..<got], as: UTF8.self))
    }
}
