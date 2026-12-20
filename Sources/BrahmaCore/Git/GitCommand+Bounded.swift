import Foundation

/// What `GitCommand.runBounded` got: at most `maxOutput` bytes of stdout, and why git stopped early if it did.
struct BoundedGitOutput: Sendable {
    var status: Int32
    var stdout: Data
    /// Git wrote more than `maxOutput` bytes: it was killed once the cap was passed; `stdout` holds the first `maxOutput`.
    var cut: Bool
    /// Git ran past its time and was killed.
    var timedOut: Bool
    /// The first 16 KiB of git's stderr (the rest is read and dropped).
    var stderr: String = ""
    var text: String { String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension GitCommand {
    /// X6a fix round 1, should-fix 5: one git call whose output is capped at the source. Stdout is a pipe read in this
    /// thread under `poll`: the bytes past `maxOutput` are never stored (git is killed as soon as the cap is passed, so a
    /// huge diff costs neither disk nor memory), and git is killed at `timeout`. Same repository checks, command line and
    /// environment as `run` (`commandLine`); stderr is kept to 16 KiB. `stdin`, when given, is written from a thread of its own.
    /// No `index.lock` retry: for read-only plumbing (`diff`, `patch-id`).
    func runBounded(_ args: [String], maxOutput: Int, timeout: TimeInterval, stdin: Data? = nil) throws -> BoundedGitOutput {
        let label = args.joined(separator: " ")
        let (argv, environment) = try commandLine(args)
        EngineGitGuard.willRunGit("git \(label)")
        // The engine's git (`ToolPaths.git`, B9), as `run` starts it: never a lookup on the child's PATH.
        let executable = try Self.executable(command: label)
        // Plan S combine (spawn rule): started through `Spawn` like every engine child (its own process group, in
        // `engineDirectory`, `.data` stdin fed by Spawn's own thread), never a Foundation `Process`.
        // `Spawn.pipePair`, never Foundation's `Pipe`: with no descriptor left that one hands back 0 and 0, so git would write
        // into whatever this process has there, and its output would read as empty.
        let out: (read: Int32, write: Int32), err: (read: Int32, write: Int32), child: Spawn.Child
        do {
            out = try Spawn.pipePair()
            do { err = try Spawn.pipePair() } catch { close(out.read); close(out.write); throw error }
        } catch {
            throw GitError.failed(command: label, status: -1, stderr: "\(error)")
        }
        do {
            child = try Spawn.start(executable, argv, cwd: engineDirectory, env: environment, stdin: stdin.map { .data($0) } ?? .none,
                                    stdout: .descriptor(out.write),
                                    stderr: .descriptor(err.write))
        } catch {
            for fd in [out.read, out.write, err.read, err.write] { close(fd) }
            throw GitError.failed(command: label, status: -1, stderr: "\(error)")
        }
        // Our copies of git's ends: git alone holds the write end of stdout (end of file when it exits).
        close(out.write); close(err.write)
        let errors = StderrTail(err.read)
        defer { close(out.read) }
        return collect(child, fd: out.read, errors: errors, maxOutput: maxOutput, timeout: timeout)
    }

    /// `fd`: the read end of git's stdout; the caller closes it.
    private func collect(_ child: Spawn.Child, fd: Int32, errors: StderrTail, maxOutput: Int, timeout: TimeInterval) -> BoundedGitOutput {
        let deadline = AwakeTime.uptime() + timeout   // awake time, like every engine timeout
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var cut = false, timedOut = false
        func stop() { if child.isAlive() { _ = child.signal(SIGKILL) } }
        reading: while true {
            let left = deadline - AwakeTime.uptime()
            if left <= 0 { timedOut = true; stop(); break }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, Int32(max(1, min(left, 0.1) * 1000)))
            if ready < 0 {
                if errno == EINTR { continue }
                stop(); break
            }
            if ready == 0 {
                // Nothing to read: git may have exited while something else still holds the pipe; what it wrote is drained.
                if !child.isAlive() { break }
                continue
            }
            let want = min(buffer.count, maxOutput - data.count + 1)
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, want) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                stop(); break reading
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if data.count > maxOutput {
                data = data.prefix(maxOutput)
                cut = true
                stop()
                break
            }
        }
        let raw = child.waitStatus()
        // X6a re-review minor 3: git may write its last bytes and exit between an empty poll and the `isRunning` check; one
        // final non-blocking read to end of file keeps them (never past the cap). Not after a kill: that output is cut anyway.
        if !cut, !timedOut { cut = Self.drainRemaining(fd, into: &data, maxOutput: maxOutput) }
        let signalled = raw & 0x7f != 0 || child.lostTrack
        return BoundedGitOutput(status: signalled ? -1 : ProcessGroupChild.exitCode(raw), stdout: data,
                                cut: cut, timedOut: timedOut, stderr: errors.text())
    }
}

extension GitCommand {
    /// Reads what is left in `fd` without blocking (end of file, or nothing more ready while another process still holds the
    /// write end), appending to `data` up to `maxOutput` bytes in all. Returns true when more than that was there (cut).
    static func drainRemaining(_ fd: Int32, into data: inout Data, maxOutput: Int) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let want = min(buffer.count, maxOutput - data.count + 1)
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, want) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return false }
            data.append(contentsOf: buffer[0..<n])
            if data.count > maxOutput {
                data = data.prefix(maxOutput)
                return true
            }
        }
    }
}

/// Git's stderr, read on a thread of its own so a chatty git never blocks on it: the first 16 KiB kept, the rest dropped.
private final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = Data()
    private let done = DispatchSemaphore(value: 0)

    /// Owns `fd` from here on and closes it at end of file.
    init(_ fd: Int32) {
        Thread { [self] in
            defer { close(fd); done.signal() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return }
                lock.withLock { if kept.count < 16 * 1024 { kept.append(contentsOf: buffer[0..<min(n, 16 * 1024 - kept.count)]) } }
            }
        }.start()
    }

    /// What git wrote, once its end is closed (at most a second after git has exited).
    func text() -> String {
        _ = done.wait(timeout: .now() + 1)
        return lock.withLock { String(decoding: kept, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
