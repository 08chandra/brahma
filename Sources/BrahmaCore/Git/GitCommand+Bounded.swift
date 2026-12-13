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
        let out = Pipe(), err = Pipe()
        for fd in [out.fileHandleForReading.fileDescriptor, out.fileHandleForWriting.fileDescriptor,
                   err.fileHandleForReading.fileDescriptor, err.fileHandleForWriting.fileDescriptor] {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        let child: Spawn.Child
        do {
            child = try Spawn.start(executable, argv, cwd: engineDirectory, env: environment, stdin: stdin.map { .data($0) } ?? .none,
                                    stdout: .descriptor(out.fileHandleForWriting.fileDescriptor),
                                    stderr: .descriptor(err.fileHandleForWriting.fileDescriptor))
        } catch {
            for h in [out.fileHandleForReading, out.fileHandleForWriting, err.fileHandleForReading, err.fileHandleForWriting] { closeQuietly(h) }
            throw GitError.failed(command: label, status: -1, stderr: "\(error)")
        }
        // Our copies of git's ends: git alone holds the write end of stdout (end of file when it exits).
        closeQuietly(out.fileHandleForWriting)
        closeQuietly(err.fileHandleForWriting)
        let errors = StderrTail(err.fileHandleForReading)
        return try collect(child, out: out, errors: errors, maxOutput: maxOutput, timeout: timeout)
    }

    private func collect(_ child: Spawn.Child, out: Pipe, errors: StderrTail, maxOutput: Int, timeout: TimeInterval) throws -> BoundedGitOutput {
        let fd = out.fileHandleForReading.fileDescriptor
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
        closeQuietly(out.fileHandleForReading)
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

/// Closes a pipe end whose close error says nothing useful (the descriptor is gone either way).
private func closeQuietly(_ handle: FileHandle) {
    do { try handle.close() } catch { return }
}

/// Git's stderr, read on a thread of its own so a chatty git never blocks on it: the first 16 KiB kept, the rest dropped.
private final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = Data()
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        Thread { [self] in
            defer { closeQuietly(handle); done.signal() }
            while true {
                let chunk: Data
                do { chunk = try handle.read(upToCount: 4096) ?? Data() } catch { return }
                if chunk.isEmpty { return }
                lock.withLock { if kept.count < 16 * 1024 { kept.append(chunk.prefix(16 * 1024 - kept.count)) } }
            }
        }.start()
    }

    /// What git wrote, once its end is closed (at most a second after git has exited).
    func text() -> String {
        _ = done.wait(timeout: .now() + 1)
        return lock.withLock { String(decoding: kept, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
