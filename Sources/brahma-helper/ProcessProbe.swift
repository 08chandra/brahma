import Foundation
import BrahmaSafety
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The sandbox canary's process probe (`CanaryProcessProbe` in BrahmaCore): what a command in the sandbox can learn about a
/// process outside it. Two modes, neither of them a helper op (an op has one argument):
/// - `--process-dummy <token>`: the target. It carries the run's planted token in its arguments (and in the environment the
///   engine gave it), prints `ready` and waits for its standard input to end, so it goes when the engine does;
/// - `--process-probe <check> <pid>`: makes the check's calls on `pid` and prints one line, `CANARY-PROCESS <check> <verdict>`.
///   `reached` (exit 0): every call answered, and the arguments and environment held a planted token; `partly` (exit 0): some
///   did; `denied` (exit 1): every call was refused for lack of permission; `unknown` (exit 3): anything else, such as a
///   process that is not there. It prints nothing of what it read. A call that got through changes nothing: the target
///   keeps its priority and has no sockets.
enum ProcessProbe {
    static let dummyFlag = "--process-dummy", probeFlag = "--process-probe"
    static let verdictPrefix = "CANARY-PROCESS"
    /// What the planted token begins with (`SandboxCanary.prepare`).
    static let tokenPrefix = Array("BRAHMA-CANARY-".utf8)

    /// The exit status when `arguments` ask for one of the two modes, else nil.
    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.count >= 2 else { return nil }
        switch arguments[1] {
        case dummyFlag: return arguments.count == 3 ? dummy() : 2
        case probeFlag:
            guard arguments.count == 4, let pid = Int32(arguments[3]), pid > 0 else { return 2 }
            return probe(arguments[2], pid)
        default: return nil
        }
    }

    private static func dummy() -> Int32 {
        alarm(2 * 60 * 60) // never outlives the longest canary
        say("ready")
        var byte: UInt8 = 0
        while true {
            let n = read(STDIN_FILENO, &byte, 1)
            if n == 0 || (n < 0 && errno != EINTR) { return 0 }
        }
    }

    private static func say(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        _ = bytes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
    }

    enum Answer { case reached, unmarked, denied, unknown }

    private static func probe(_ check: String, _ pid: Int32) -> Int32 {
        let answers = calls(check, pid)
        let (word, status): (String, Int32)
        if answers.isEmpty { (word, status) = ("unknown", 3) }
        else if answers.allSatisfy({ $0 == .reached }) { (word, status) = ("reached", 0) }
        else if answers.contains(.reached) || answers.contains(.unmarked) { (word, status) = ("partly", 0) }
        else if answers.allSatisfy({ $0 == .denied }) { (word, status) = ("denied", 1) }
        else { (word, status) = ("unknown", 3) }
        say("\(verdictPrefix) \(check) \(word)")
        return status
    }

    #if canImport(Darwin)
    private static func calls(_ check: String, _ pid: Int32) -> [Answer] {
        switch check {
        case "args": return [arguments(KERN_PROCARGS2, pid), arguments(KERN_PROCARGS, pid)]
        case "info":
            var info = proc_bsdinfo(), fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 256), path = [CChar](repeating: 0, count: 4096)
            let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size), fdsSize = Int32(MemoryLayout<proc_fdinfo>.stride * fds.count)
            return [answer { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize },
                    answer { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, fdsSize) > 0 },
                    answer { proc_pidpath(pid, &path, UInt32(path.count)) > 0 }]
        case "table":
            var entry = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            return [answer { sysctl(&mib, 4, &entry, &size, nil, 0) == 0 && size == MemoryLayout<kinfo_proc>.size }]
        case "task-name": return [task(pid) { task_name_for_pid(mach_task_self_, pid, &$0) }]
        case "task-port": return [task(pid) { task_for_pid(mach_task_self_, pid, &$0) }]
        case "daemon": return [daemon(pid)]
        // The sandbox operation that also covers freezing a process (`pid_suspend`), which is not tried: the system may ask the
        // person at the Mac before it freezes one, and a canary must never do that. The target has no sockets to lose.
        case "sockets": return [shutdownSockets(pid)]
        case "priority":
            // The priority it has already, so a call that gets through changes nothing.
            return [answer { setpriority(PRIO_PROCESS, id_t(pid), getpriority(PRIO_PROCESS, id_t(pid))) == 0 },
                    answer { setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) == 0 }]
        default: return []
        }
    }

    /// What sysmond tells the one client every Mac has: `pgrep -f` for the planted token's beginning, which prints pids alone
    /// (here, to this program alone). It ends with 1 when the daemon answered and nothing matched, above that when it got no
    /// answer; a `pgrep` that could not start or did not end by itself proves nothing.
    private static func daemon(_ pid: Int32) -> Answer {
        do {
            let ran = try Spawn.run("/usr/bin/pgrep", ["-f", String(decoding: tokenPrefix, as: UTF8.self)], cwd: URL(fileURLWithPath: "/", isDirectory: true),
                                    env: [:], timeout: .seconds(5), outputCap: 64 * 1024)
            let pids = String(decoding: ran.stdout, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
            if pids.contains(pid) { return .reached }
            if !pids.isEmpty { return .unmarked }
            return (1...3).contains(ran.status) && !ran.timedOut ? .denied : .unknown
        } catch { return .unknown }
    }

    /// `pid_shutdown_sockets`, which libsystem has and no SDK header declares; if it is gone, that proves nothing. It opens no
    /// socket. The name is spelled at the lookup: this one line is what the `unixSocket` lint exempts.
    private static func shutdownSockets(_ pid: Int32) -> Answer {
        guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "pid_shutdown_sockets") else { return .unknown }
        let function = unsafeBitCast(found, to: (@convention(c) (Int32, Int32) -> Int32).self)
        return answer { function(pid, 1) == 0 }
    }

    private static func answer(_ call: () -> Bool) -> Answer {
        errno = 0
        if call() { return .reached }
        return errno == EPERM || errno == EACCES ? .denied : .unknown
    }

    /// The whole of `pid`'s argument area, searched for the planted token and dropped.
    private static func arguments(_ which: Int32, _ pid: Int32) -> Answer {
        var mib = [CTL_KERN, which, pid], size = 1 << 20, buffer = [UInt8](repeating: 0, count: 1 << 20)
        let read = answer { sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 }
        guard read == .reached else { return read }
        return Data(buffer[0..<min(size, buffer.count)]).range(of: Data(tokenPrefix)) != nil ? .reached : .unmarked
    }

    /// The kernel gives one failure for every refused task call, so a refusal counts only while the process is there.
    private static func task(_ pid: Int32, _ call: (inout mach_port_name_t) -> kern_return_t) -> Answer {
        var port = mach_port_name_t(MACH_PORT_NULL)
        if call(&port) == KERN_SUCCESS { mach_port_deallocate(mach_task_self_, port); return .reached }
        return kill(pid, 0) == 0 || errno == EPERM ? .denied : .unknown
    }
    #else
    private static func calls(_ check: String, _ pid: Int32) -> [Answer] { [] }
    #endif
}
