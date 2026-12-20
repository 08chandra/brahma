import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// What a sandboxed run can learn about, and do to, other processes (`SeatbeltProfile`: signal, `process-info*`, task ports,
/// the per-pid sysctls, sysmond, priority, suspension), tried by a real probe under the real rendered profiles, through the real runners.
///
/// The probe only ever looks at processes these tests start: a target that carries planted markers in its arguments and
/// environment, and a child of its own (in its own session) that carries the same. It compares what it reads with the
/// markers and says one word per call; nothing it reads is printed. Each refusal has a positive control: the same call made
/// on the probe's own child or itself in the same run, and on the same kind of target by the same probe with no sandbox.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct ProcessReachProcessTests {
    static let argumentMarker = "reach-argument-5f1c", environmentMarker = "reach-environment-a07e"

    /// `target <marker>`: prints its pid, stays until its standard input ends. `probe <pid> <argument marker> <environment
    /// marker> <group>`: prints `<who> <call> allowed|denied|refused|unmarked|error:<errno>` for itself, its own child, the
    /// target, and the target once more (`joined`) after it tried to move into process group `<group>`.
    static let source = #"""
    #include <dlfcn.h>
    #include <errno.h>
    #include <libproc.h>
    #include <mach/mach.h>
    #include <signal.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <sys/ptrace.h>
    #include <sys/resource.h>
    #include <sys/sysctl.h>
    #include <sys/wait.h>
    #include <unistd.h>
    extern kern_return_t task_name_for_pid(mach_port_name_t, int, mach_port_name_t *);
    static const char *am, *em;
    static void say(const char *who, const char *call, int ok) {
        int e = errno;
        if (ok) printf("%s %s allowed\n", who, call);
        else if (e == EPERM || e == EACCES) printf("%s %s denied\n", who, call);
        else printf("%s %s error:%d\n", who, call, e);
        fflush(stdout);
    }
    static int holds(const char *b, size_t n, const char *s) {
        size_t m = strlen(s);
        for (size_t i = 0; m && i + m <= n; i++) if (!memcmp(b + i, s, m)) return 1;
        return 0;
    }
    static void args(const char *who, const char *call, int which, pid_t p) {
        static char b[1 << 20]; size_t n = sizeof b; int mib[3] = { CTL_KERN, which, p };
        memset(b, 0, sizeof b); errno = 0;
        int rc = sysctl(mib, 3, b, &n, NULL, 0);
        if (rc == 0 && !(holds(b, n, am) && holds(b, n, em))) { printf("%s %s unmarked\n", who, call); return; }
        say(who, call, rc == 0);
    }
    // For a task port, and before it freezes a process, the system asks a daemon of its own and waits for it without limit (it
    // may itself wait for a person). A process of its own makes the call, and one with no answer in 5 s says `timeout`, which
    // is neither allowed nor refused. (Where no process can be started the call is made here, under an alarm.)
    static int ask(const char *call, pid_t p) {
        mach_port_name_t t = 0; errno = 0;
        if (!strcmp(call, "taskport")) return task_for_pid(mach_task_self(), p, &t) ? 1 : 0;
        int (*f)(int) = (int (*)(int))dlsym(RTLD_DEFAULT, strcmp(call, "suspend") ? "pid_resume" : "pid_suspend");
        return !f ? 2 : f(p) == 0 ? 0 : errno == EPERM || errno == EACCES ? 1 : 2;
    }
    static void asked(const char *who, const char *call, pid_t p) {
        const char *words[] = { "allowed", "refused", "unknown" };
        int st = 0; pid_t c = fork();
        if (c == 0) _exit(ask(call, p));
        if (c < 0) { alarm(5); int rc = ask(call, p); alarm(0); printf("%s %s %s\n", who, call, words[rc]); return; }
        for (int i = 0; i < 500; i++) {
            if (waitpid(c, &st, WNOHANG) == c) { printf("%s %s %s\n", who, call, WIFEXITED(st) ? words[WEXITSTATUS(st) % 3] : "unknown"); return; }
            usleep(10000);
        }
        kill(c, SIGKILL); waitpid(c, &st, 0);
        printf("%s %s timeout\n", who, call);
    }
    static void all(const char *who, pid_t p) {
        args(who, "procargs2", KERN_PROCARGS2, p);
        args(who, "procargs", KERN_PROCARGS, p);
        struct proc_bsdinfo bi; errno = 0;
        say(who, "pidinfo", proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &bi, sizeof bi) == sizeof bi);
        struct proc_fdinfo f[256]; errno = 0; say(who, "fds", proc_pidinfo(p, PROC_PIDLISTFDS, 0, f, sizeof f) > 0);
        char path[4096]; errno = 0; say(who, "path", proc_pidpath(p, path, sizeof path) > 0);
        struct kinfo_proc k; size_t n = sizeof k; int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, p }; errno = 0;
        say(who, "kinfo", sysctl(mib, 4, &k, &n, NULL, 0) == 0 && n == sizeof k);
        errno = 0; say(who, "signal", kill(p, 0) == 0);
        mach_port_name_t t = 0;
        printf("%s taskname %s\n", who, task_name_for_pid(mach_task_self(), p, &t) ? "refused" : "allowed");
        errno = 0; say(who, "priority", setpriority(PRIO_PROCESS, p, 1) == 0);
        // (0, "not background", which it is already: a process put there starves on a busy Mac.)
        errno = 0; say(who, "background", setpriority(PRIO_DARWIN_PROCESS, p, 0) == 0);
        int (*sockets)(int, int) = (int (*)(int, int))dlsym(RTLD_DEFAULT, "pid_shutdown_sockets");
        errno = 0; say(who, "sockets", sockets && sockets(p, 1) == 0);
        if (getenv("REACH_ASKED")) {
            asked(who, "taskport", p);
            if (p != getpid()) { asked(who, "suspend", p); asked(who, "resume", p); }
        }
    }
    int main(int argc, char **argv) {
        if (argc == 3 && !strcmp(argv[1], "target")) {
            printf("%d\n", getpid()); fflush(stdout);
            char c; while (read(0, &c, 1) > 0) {}
            return 0;
        }
        if (argc != 6) return 2;
        pid_t p = atoi(argv[2]); am = argv[3]; em = argv[4];
        all("self", getpid());
        int in[2], out[2]; if (pipe(in) || pipe(out)) return 3;
        pid_t c = fork();
        if (c == 0) {
            setsid(); dup2(in[0], 0); dup2(out[1], 1); close(in[1]); close(out[0]);
            char e[256]; snprintf(e, sizeof e, "REACH=%s", em);
            char *a[] = { argv[0], "target", argv[3], NULL }, *v[] = { e, NULL };
            execve(argv[0], a, v); _exit(9);
        }
        char b[32];
        if (c > 0 && read(out[0], b, sizeof b) <= 0) return 4;
        if (c > 0) all("child", c); else printf("- fork refused\n");
        all("other", p);
        errno = 0; say("-", "listpids", proc_listallpids(NULL, 0) > 0);
        int table[3] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL }; size_t n = 0; errno = 0;
        say("-", "table", sysctl(table, 3, NULL, &n, NULL, 0) == 0);
        errno = 0; say("other", "join", setpgid(0, atoi(argv[5])) == 0);
        all("joined", p);
        if (c > 0) {
            // An attached process stops for its tracer and is killed with it, so only a refusal is tried on the target.
            if (getenv("REACH_DEBUG")) {
                errno = 0; say("other", "debug", ptrace(PT_ATTACHEXC, p, 0, 0) == 0);
                errno = 0; say("child", "debug", ptrace(PT_ATTACHEXC, c, 0, 0) == 0);
            }
            errno = 0; say("child", "kill", kill(c, SIGKILL) == 0);
            close(in[1]); int st = 0; waitpid(c, &st, 0);
            printf("child died %s\n", WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL ? "allowed" : "refused");
        }
        printf("- end allowed\n");
        return 0;
    }
    """#

    private static let lock = NSLock()
    nonisolated(unsafe) private static var built: Result<URL, any Error>?

    struct Setup: Error { let problem: String }

    /// The probe, compiled once and signed ad hoc with `get-task-allow` (as every debug build is), so the task port calls
    /// have something to be allowed.
    static func binary() throws -> URL {
        try lock.withLock {
            let result = built ?? Result {
                let dir = FakeTools.toolsDir.appending(path: "reach-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let code = dir.appending(path: "reach.c"), out = dir.appending(path: "reach"), rights = dir.appending(path: "rights.plist")
                try Data(source.utf8).write(to: code)
                try Data("""
                    <?xml version="1.0" encoding="UTF-8"?>
                    <plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
                    """.utf8).write(to: rights)
                for (tool, arguments) in [("/usr/bin/cc", ["-O", "-o", out.path, code.path]),
                                          ("/usr/bin/codesign", ["-f", "-s", "-", "--entitlements", rights.path, out.path])] {
                    let ran = try Spawn.run(tool, arguments, cwd: dir, env: ["PATH": "/usr/bin:/bin"], timeout: .seconds(60), outputCap: 4096)
                    guard ran.status == 0 else { throw Setup(problem: "\(tool): \(String(decoding: ran.stderr, as: UTF8.self))") }
                }
                return out.resolvedForSandbox
            }
            built = result
            return try result.get()
        }
    }

    /// A target outside every sandbox, leading its own group in this process's session (as the engine's git, previews and
    /// checks did), alive until `stop`.
    final class Target {
        let child: Spawn.Child
        private let hold: Int32
        var pid: Int32 { child.process.pid }

        init() throws {
            let input = try Spawn.pipePair(), output = try Spawn.pipePair()
            defer { close(input.read); close(output.read) }
            child = try Spawn.start(try ProcessReachProcessTests.binary().path, ["target", argumentMarker], cwd: URL(fileURLWithPath: "/"),
                                    env: ["REACH": environmentMarker], stdin: .descriptor(input.read), stdout: .descriptor(output.write))
            close(output.write)
            hold = input.write
            var b = [UInt8](repeating: 0, count: 32)
            guard read(output.read, &b, b.count) > 0 else { throw Setup(problem: "the target did not start") }
        }

        /// Ends the target in whatever state it was left: one that is stopped or frozen acts on no SIGTERM until it goes on.
        /// Bounded: one that outlives all of it is reported, not waited for.
        func stop() {
            close(hold)
            let process = child.process
            for (signal, wait) in [(0, 0.5), (SIGTERM, 0.5), (SIGCONT, 1), (SIGKILL, 5), (SIGCONT, 5)] as [(Int32, TimeInterval)] {
                if signal != 0 { _ = process.signalGroup(signal) }
                let deadline = AwakeTime.uptime() + wait
                while !process.hasExited(), AwakeTime.uptime() < deadline { usleep(10_000) }
                if process.hasExited() { _ = process.finish(); return }
            }
            Issue.record("the target \(pid) did not end")
        }
    }

    static let environment = SeatbeltRunnerTests.env.merging(["REACH": environmentMarker]) { $1 }
    static func probeArguments(_ target: Int32) -> [String] { ["probe", "\(target)", argumentMarker, environmentMarker, "\(target)"] }

    /// `<who> <call>` → verdict. Throws when the probe did not reach its end: nothing is then proven.
    static func verdicts(_ text: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            if words.count == 3 { out["\(words[0]) \(words[1])"] = words[2] }
        }
        guard out["- end"] == "allowed" else { throw Setup(problem: "the probe did not finish: \(text)") }
        return out
    }

    /// `profile` around the probe, spawned as given (the old way: a group leader in this process's session).
    static func underProfile(_ profile: String?, target: Int32, newSession: Bool, extra: [String: String] = [:]) throws -> [String: String] {
        let probe = try binary(), pipe = try Spawn.pipePair()
        let argv = (profile.map { [SeatbeltRunner.sandboxExec, "-p", $0] } ?? []) + [probe.path] + probeArguments(target)
        let child = try ProcessGroupChild.spawn(executable: argv[0], arguments: argv, environment: environment.merging(extra) { $1 },
                                                workingDirectory: URL(fileURLWithPath: "/"), output: pipe.write, newSession: newSession)
        close(pipe.write)
        let text = String(decoding: FileHandle(fileDescriptor: pipe.read, closeOnDealloc: true).readDataToEndOfFile(), as: UTF8.self)
        child.finish()
        return try verdicts(text)
    }

    static let reads = ["procargs2", "procargs", "pidinfo", "fds", "path", "kinfo"], tasks = ["taskname"]
    /// What changes another process without a signal: its priority (and background state), and shutting its sockets, which is
    /// the operation freezing it is too.
    static let priority = ["priority", "background"], freeze = ["sockets"]
    /// The calls the system asks a daemon about first (`asked` in the probe), made only with `REACH_ASKED` set.
    static let asked = ["taskport", "suspend", "resume"]

    /// Nothing of the target, before or after the attempt to join its group.
    static func expectTargetOutOfReach(_ v: [String: String], _ when: String) {
        for who in ["other", "joined"] {
            for call in reads + ["signal"] + priority + freeze { #expect(v["\(who) \(call)"] == "denied", "\(when): \(who) \(call) \(v["\(who) \(call)"] ?? "missing")") }
            for call in tasks { #expect(v["\(who) \(call)"] == "refused", "\(when): \(who) \(call) \(v["\(who) \(call)"] ?? "missing")") }
        }
    }

    static func expectAll(_ who: String, _ calls: [String], _ v: [String: String], _ when: String) {
        for call in calls { #expect(v["\(who) \(call)"] == "allowed", "\(when): \(who) \(call) \(v["\(who) \(call)"] ?? "missing")") }
    }

    /// The probe copied into a fresh writable place of a run (the test scratch itself is unreadable to one).
    static func place() throws -> (home: URL, w: URL, probe: URL) {
        let h = try SeatbeltRunnerTests.homeDir(), w = try SeatbeltRunnerTests.mkdir(h.appending(path: "w"))
        let probe = w.appending(path: "reach")
        try FileManager.default.copyItem(at: try binary(), to: probe)
        return (h, w, probe)
    }

    static func shellProbe(_ target: Int32) -> String { "./reach " + probeArguments(target).joined(separator: " ") }

    /// With no sandbox every call succeeds on the target: the probe can see what the tests below say is refused.
    @Test func theProbeReachesTheTargetUnsandboxed() throws {
        let target = try Target(); defer { target.stop() }
        let v = try Self.underProfile(nil, target: target.pid, newSession: false)
        for who in ["self", "child", "other", "joined"] { Self.expectAll(who, Self.reads + ["signal"] + Self.tasks + Self.priority, v, "unsandboxed") }
        for who in ["child", "other", "joined"] { Self.expectAll(who, Self.freeze, v, "unsandboxed") }
        Self.expectAll("other", ["join"], v, "unsandboxed")
        Self.expectAll("child", ["kill", "died"], v, "unsandboxed")
    }

    /// A check (`run`, with and without the toolchain) reaches its own processes, whatever session they are in, and no other.
    @Test(arguments: [false, true]) func aCheckReachesOnlyItsOwnProcesses(toolchain: Bool) async throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let (outcome, text) = try await SeatbeltRunnerTests.run(Self.shellProbe(target.pid), SeatbeltRunnerTests.policy(writable: [p.w], toolchain: toolchain),
                                                                env: Self.environment)
        #expect(outcome.exitCode == 0, "\(outcome.tail)")
        let v = try Self.verdicts(text), when = "toolchain \(toolchain)"
        Self.expectTargetOutOfReach(v, when)
        #expect(v["other join"] == "denied", "\(when): a run leads its own session, so it joins no group of the engine's")
        #expect(v["- table"] == "denied", "\(when)")
        for who in ["self", "child"] { Self.expectAll(who, Self.reads + ["signal"] + Self.tasks + Self.priority, v, when) }
        for call in Self.freeze { #expect(v["child \(call)"] == "denied", "\(when): the rule has no target, so it covers a run's own child: \(call)") }
        Self.expectAll("child", ["kill", "died"], v, when)
        Self.expectAll("-", ["listpids"], v, when)
        #expect(target.child.isAlive())
    }

    /// The same for a preview or a deploy (`spawn`) and for a synchronous check (`runBlocking`'s own path is `run`'s).
    @Test func aSpawnedServerReachesOnlyItsOwnProcesses() async throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let log = try tempDir().appending(path: "spawn.log")
        let process = try SeatbeltRunnerTests.runner().spawn(command: Self.shellProbe(target.pid), cwd: p.w, environment: Self.environment, logURL: log,
                                                             policy: SeatbeltRunnerTests.policy(writable: [p.w]))
        for _ in 0..<1000 where process.isAlive() { try await Task.sleep(for: .milliseconds(10)) }
        await process.terminate(grace: .seconds(1))
        let v = try Self.verdicts(try String(contentsOf: log, encoding: .utf8))
        Self.expectTargetOutOfReach(v, "spawn")
        #expect(v["other join"] == "denied")
        Self.expectAll("child", Self.reads + ["signal", "kill", "died"] + Self.tasks + Self.priority, v, "spawn")
    }

    /// `same-sandbox` is one run, not one profile text: two runs of the same profile do not reach each other.
    @Test func aRunDoesNotReachAnotherRunOfTheSameProfile() async throws {
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w]), baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        let input = try Spawn.pipePair(), output = try Spawn.pipePair()
        let other = try ProcessGroupChild.spawn(executable: SeatbeltRunner.sandboxExec,
                                                arguments: [SeatbeltRunner.sandboxExec, "-p", profile, p.probe.path, "target", Self.argumentMarker],
                                                environment: Self.environment, workingDirectory: p.w, output: output.write, stdin: input.read, newSession: true)
        close(input.read); close(output.write)
        defer { close(input.write); close(output.read); other.signalGroup(SIGKILL); other.finish() }
        var b = [UInt8](repeating: 0, count: 32)
        #expect(read(output.read, &b, b.count) > 0, "the other run started")
        let probe = try Spawn.pipePair()
        let child = try ProcessGroupChild.spawn(executable: SeatbeltRunner.sandboxExec,
                                                arguments: [SeatbeltRunner.sandboxExec, "-p", profile, p.probe.path] + Self.probeArguments(other.pid),
                                                environment: Self.environment, workingDirectory: p.w, output: probe.write, newSession: true)
        close(probe.write)
        let text = String(decoding: FileHandle(fileDescriptor: probe.read, closeOnDealloc: true).readDataToEndOfFile(), as: UTF8.self)
        child.finish()
        Self.expectTargetOutOfReach(try Self.verdicts(text), "another run")
    }

    /// `ptrace` would stop or kill a process past the signal rule: a run may attach to its own child only. The control is the
    /// same attach without the rule, which takes hold of the target (so each case has a target of its own). An attach is no
    /// task port request: it was answered at once while the system's daemon for those was waiting for a person.
    @Test func aRunDebugsOnlyItsOwnProcesses() throws {
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w], readable: [try Self.binary().deletingLastPathComponent()]),
                                             baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        let rule = "(deny system-debug (require-not (target same-sandbox)))"
        #expect(profile.contains(rule))
        for (text, expected) in [(profile, "denied"), (profile.replacingOccurrences(of: rule, with: ""), "allowed")] {
            let target = try Target(); defer { target.stop() }
            let v = try Self.underProfile(text, target: target.pid, newSession: true, extra: ["REACH_DEBUG": "1"])
            #expect(v["other debug"] == expected); #expect(v["child debug"] == "allowed")
        }
    }

    /// The rules hold by themselves, without the session: a run that did move into the target's group still reaches nothing.
    /// The rules they replaced (drawn at the process group, no sysctl and no task port among them) did not, which is also
    /// what shows that this probe finds a leak when there is one.
    @Test func theRulesHoldWithoutTheSessionAndTheOldOnesDidNot() throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w], readable: [try Self.binary().deletingLastPathComponent()]),
                                             baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        let now = try Self.underProfile(profile, target: target.pid, newSession: false)
        #expect(now["other join"] == "allowed", "a group leader in this session can move into the target's group")
        Self.expectTargetOutOfReach(now, "in the target's group")

        var lines = profile.split(separator: "\n").map(String.init)
        let first = try #require(lines.firstIndex { $0.hasPrefix("(deny signal ") })
        #expect(lines[first + 7] == SeatbeltProfile.processSysctlDeny)
        lines.replaceSubrange(first...(first + 7), with: ["(deny signal (target others))", "(deny process-info* (target others))"])
        let before = try Self.underProfile(lines.joined(separator: "\n"), target: target.pid, newSession: false)
        Self.expectAll("other", ["procargs2", "procargs", "kinfo", "join"] + Self.tasks + Self.priority + Self.freeze, before, "the old rules")
        Self.expectAll("joined", Self.reads + ["signal"], before, "the old rules, in the target's group")
        #expect(before["child kill"] == "denied", "the old rules refused a run its own child in another session")
    }

    /// A target that was stopped ends in `stop` too, and is reaped. (One left frozen by a `resume` that got no answer goes the
    /// same way, up to SIGKILL; making one here would need the opt-in.)
    @Test func aStoppedTargetIsEnded() throws {
        let target = try Target()
        #expect(kill(target.pid, SIGSTOP) == 0)
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(target.pid), &info, WSTOPPED | WNOWAIT) == 0 && info.si_status == SIGSTOP, "stopped")
        let start = AwakeTime.uptime()
        target.stop()
        #expect(AwakeTime.uptime() - start < 10)
        #expect(kill(target.pid, 0) != 0, "ended and reaped")
    }

    /// Whether the system answers these calls at all: its daemon may be waiting for a person (an open authorization dialog),
    /// and then nothing below would be a refusal. The test is skipped, not passed. Asking is what can open that dialog, so
    /// without the opt-in no call is made.
    static func theSystemAnswers() -> Bool {
        guard Toolchain.taskPortTests else { return false }
        do {
            let target = try Target(); defer { target.stop() }
            let v = try underProfile(nil, target: target.pid, newSession: false, extra: ["REACH_ASKED": "1"])
            return asked.allSatisfy { v["other \($0)"] == "allowed" }
        } catch { return false }
    }

    /// The task port is control of the whole process, and `pid_suspend` freezes it. With and without the toolchain, and in the
    /// deny-default profile, a run gets neither of another process; it does get its own processes' task ports (the freezing rule
    /// has no target, so it covers them too). Without the one rule or the other the target is reached.
    @Test(.enabled(if: Toolchain.taskPortTests, Toolchain.taskPortReason),
          .enabled("not run: the system gave no task port, or no answer") { ProcessReachProcessTests.theSystemAnswers() })
    func aRunTakesNoTaskPortAndFreezesNothing() throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let ports = "(deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))", freezing = "(deny system-suspend-resume)"
        func probe(_ profile: String) throws -> [String: String] {
            try Self.underProfile(profile, target: target.pid, newSession: true, extra: ["REACH_ASKED": "1"])
        }
        for toolchain in [false, true] {
            let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w], readable: [try Self.binary().deletingLastPathComponent()],
                                                                                    toolchain: toolchain),
                                                 baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
            let when = "toolchain \(toolchain)", now = try probe(profile)
            for who in ["other", "joined"] { for call in Self.asked { #expect(now["\(who) \(call)"] == "refused", "\(when): \(who) \(call)") } }
            Self.expectAll("self", ["taskport"], now, when); Self.expectAll("child", ["taskport"], now, when)
            #expect(now["child suspend"] == "refused", "\(when)")
            #expect(profile.contains(ports) && profile.contains(freezing))
            Self.expectAll("other", ["taskport"], try probe(profile.replacingOccurrences(of: ports, with: "")), "\(when), without the task port rule")
            Self.expectAll("other", ["suspend", "resume"], try probe(profile.replacingOccurrences(of: freezing, with: "")), "\(when), without the freezing rule")
        }
        var policy = SeatbeltRunnerTests.policy(writable: [p.w])
        policy.confined = SandboxConfinement(executables: [try Self.binary()], readableFiles: [try Self.binary()], listableDirectories: [], writableFiles: [],
                                             childExecutables: [])
        let confined = try probe(SeatbeltProfile.render(policy: policy, baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil))
        for call in Self.asked { #expect(confined["other \(call)"] == "refused", "confined: \(call)") }
    }

    /// Each rule is what refuses its calls: the same profile without that one line lets them through to the target. (`ptrace`,
    /// the task port and freezing have their own tests above, sysmond the one below. `mach-priv-task-port` refuses the task name too.)
    @Test(arguments: [("(deny signal (require-not (target same-sandbox)))", ["signal"]),
                      ("(deny process-info* (require-not (target same-sandbox)))", ["pidinfo", "fds", "path"]),
                      ("(deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))", tasks),
                      ("(deny system-sched (require-not (target same-sandbox)))", priority),
                      ("(deny system-suspend-resume)", freeze),
                      (SeatbeltProfile.processSysctlDeny, ["procargs2", "procargs", "kinfo"])])
    func eachRuleIsWhatRefusesItsCalls(rule: String, calls: [String]) throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w], readable: [try Self.binary().deletingLastPathComponent()]),
                                             baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        var lines = profile.split(separator: "\n").map(String.init)
        Self.expectTargetOutOfReach(try Self.underProfile(profile, target: target.pid, newSession: true), "with the rule")
        lines.remove(at: try #require(lines.firstIndex(of: rule)))
        Self.expectAll("other", calls, try Self.underProfile(lines.joined(separator: "\n"), target: target.pid, newSession: true), "without \(rule)")
    }

    /// `pgrep -f <marker>` and the pid it names: whether the process daemon told it the target's arguments. Only the target's
    /// own pid is looked for in the answer.
    static func pgrepFinds(_ target: Int32, profile: String?) throws -> (found: Bool, status: Int32) {
        let argv = (profile.map { [SeatbeltRunner.sandboxExec, "-p", $0] } ?? []) + ["/usr/bin/pgrep", "-f", argumentMarker]
        let ran = try Spawn.run(argv[0], Array(argv.dropFirst()), cwd: URL(fileURLWithPath: "/"), env: ["PATH": "/usr/bin:/bin"],
                                timeout: .seconds(30), outputCap: 64 * 1024)
        return (String(decoding: ran.stdout, as: UTF8.self).split(separator: "\n").contains { $0 == "\(target)" }, ran.status)
    }

    /// sysmond answers an entitled tool about every process, whatever the process rules say: no profile of a run may look it up.
    @Test(arguments: [false, true]) func theProcessDaemonTellsARunNothing(toolchain: Bool) throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let profile = SeatbeltProfile.render(policy: SeatbeltRunnerTests.policy(writable: [p.w], toolchain: toolchain),
                                             baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        let name = " (global-name \"com.apple.sysmond\")"
        #expect(profile.contains(name))
        #expect(try Self.pgrepFinds(target.pid, profile: nil).found, "unsandboxed, pgrep reads the target's arguments")
        #expect(try Self.pgrepFinds(target.pid, profile: profile.replacingOccurrences(of: name, with: "")).found, "without the name it still does")
        let now = try Self.pgrepFinds(target.pid, profile: profile)
        #expect(!now.found); #expect(now.status != 0)
    }

    /// The deny-default profile (every `brahma-helper` call, the PDF reader): a program in it reads itself and nothing else;
    /// with a tool of its own it can also stop that tool.
    @Test(arguments: [false, true]) func aConfinedProgramReachesOnlyItself(withTool: Bool) throws {
        let target = try Target(); defer { target.stop() }
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let out = try SeatbeltRunnerTests.mkdir(p.home.appending(path: "out"))
        var policy = SeatbeltRunnerTests.policy(writable: [out])
        policy.confined = SandboxConfinement(executables: [p.probe], readableFiles: [p.probe], listableDirectories: [p.w], writableFiles: [],
                                             childExecutables: withTool ? [p.probe] : [])
        let logs = try tempDir(), stdout = logs.appending(path: "stdout")
        let outcome = SeatbeltRunnerTests.runner().runProgramBlocking(arguments: [p.probe.path] + Self.probeArguments(target.pid), cwd: out,
                                                                      environment: Self.environment, timeout: .seconds(30),
                                                                      outputURL: logs.appending(path: "stderr"), stdoutURL: stdout, stdoutCap: 64 * 1024,
                                                                      policy: policy)
        #expect(outcome.exitCode == 0, "\(outcome.tail)")
        let v = try Self.verdicts(try String(contentsOf: stdout, encoding: .utf8)), when = "with a tool \(withTool)"
        Self.expectTargetOutOfReach(v, when)
        Self.expectAll("self", Self.reads + ["signal"], v, when)
        #expect(v["- listpids"] == "denied", "\(when)"); #expect(v["- table"] == "denied", "\(when)")
        if withTool {
            Self.expectAll("child", ["signal", "kill", "died"], v, when)
            for call in Self.reads { #expect(v["child \(call)"] == "denied", "\(when): \(call)") }
        } else {
            #expect(v["- fork"] == "refused")
        }

        // The same program under the profile without the rules that name process-info and the sysctls: `(deny default)`
        // alone let it read the target.
        let profile = SeatbeltProfile.render(policy: policy, baseline: SeatbeltRunnerTests.baseline(), proxyPort: nil)
        let added = ["(deny process-info*)", "(allow process-info* (target self))", SeatbeltProfile.processSysctlDeny]
        let lines = profile.split(separator: "\n").map(String.init)
        #expect(added.allSatisfy(lines.contains))
        let pipe = try Spawn.pipePair()
        let argv = [SeatbeltRunner.sandboxExec, "-p", lines.filter { !added.contains($0) }.joined(separator: "\n"), p.probe.path] + Self.probeArguments(target.pid)
        let child = try ProcessGroupChild.spawn(executable: argv[0], arguments: argv, environment: Self.environment, workingDirectory: out, output: pipe.write)
        close(pipe.write)
        let text = String(decoding: FileHandle(fileDescriptor: pipe.read, closeOnDealloc: true).readDataToEndOfFile(), as: UTF8.self)
        child.finish()
        Self.expectAll("other", Self.reads, try Self.verdicts(text), "deny default alone, \(when)")
    }

    /// A helper call leads its own session too (the live transport), so it joins no group of the engine's.
    @Test func aHelperCallLeadsItsOwnSession() async throws {
        let client = HelperClientTests.seatbeltClient(try HelperFake.install("session"), home: try HelperClientTests.home())
        _ = try await HelperClientTests.selftest(client)
    }

    /// What a check uses on its own children still works: `kill`, the shell's job control, `lsof`. `pgrep` and `pkill` do not:
    /// they know processes only from sysmond, which no run may ask (a check stops what it started with `kill $!`).
    @Test func processToolsStillSeeTheRunsOwnChildren() async throws {
        let p = try Self.place(); defer { SeatbeltRunnerTests.remove(p.home) }
        let script = """
            sleep 60 & a=$!
            sleep 0.2
            pgrep -P $$ sleep >/dev/null 2>&1 || echo pgrep-fails
            pkill -P $$ sleep >/dev/null 2>&1 || echo pkill-fails
            [ "$(jobs -p)" = "$a" ] && kill -0 $a && echo jobs-ok
            [ "$(lsof -a -p $$ -d cwd -Fp 2>/dev/null | head -1)" = "p$$" ] && echo lsof-self-ok
            [ "$(lsof -a -p $a -d cwd -Fp 2>/dev/null | head -1)" = "p$a" ] && echo lsof-child-ok
            kill $!; wait $a; echo "status=$?"
            """
        let (outcome, text) = try await SeatbeltRunnerTests.run(script, SeatbeltRunnerTests.policy(writable: [p.w]),
                                                                env: SeatbeltRunnerTests.env.merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 })
        #expect(outcome.exitCode == 0, "\(text)")
        for line in ["pgrep-fails", "pkill-fails", "jobs-ok", "lsof-self-ok", "lsof-child-ok", "status=143"] { #expect(text.contains(line), "\(line) in \(text)") }
    }
}
