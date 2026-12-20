import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaSafety

/// Git's pipes when the process runs out of descriptors: a git call gives the right answer or throws, never an empty or wrong
/// one. Foundation's `Pipe` hands back descriptors 0 and 0 then, so git wrote into (or read from) whatever this process has there.
///
/// Each test uses up the descriptors of a child of its own (an exit test), never of the shared test process.
@Suite(.scratch, .processTier) struct GitPipeExhaustionTests {
    /// Every descriptor the process may still open, held, so that a test decides how many are left.
    final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var fds: [Int32] = []

        func fill(leaving free: Int) {
            lock.withLock {
                while case let fd = open("/dev/null", O_RDWR | O_CLOEXEC), fd >= 0 { fds.append(fd) }
            }
            release(free)
        }

        func take() {
            lock.withLock { if case let fd = open("/dev/null", O_RDWR | O_CLOEXEC), fd >= 0 { fds.append(fd) } }
        }

        func release(_ count: Int = .max) {
            lock.withLock { for _ in 0..<min(count, fds.count) { close(fds.removeLast()) } }
        }
    }

    /// Run first in each child: the traps every temp dir arms, the engine's tools, and few descriptors to use up. Foundation
    /// raises the soft limit by 2304 when a process opens its first `FileHandle`; one is opened here, so that the limit set
    /// after it stays.
    static func prepareChild() -> Bool {
        _ = keychainTrapArmed
        _ = toolPathsInstalled
        guard (try? FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null")).close()) != nil else { return false }
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return false }
        limit.rlim_cur = 128
        return setrlimit(RLIMIT_NOFILE, &limit) == 0
    }

    /// Counted up to the limit of this moment: whatever raised it, no open descriptor lies above the count.
    static func openDescriptors() -> Int { (0..<getdtablesize()).count { fcntl($0, F_GETFD) >= 0 } }

    @Test func boundedGitGivesTheRightAnswerOrThrows() async throws {
        let root = try GitFixture(files: ["a.txt": "one\n"]).root.path
        await #expect(processExitsWith: .success) { [root = root as String] in
            try #require(GitPipeExhaustionTests.prepareChild())
            let git = GitWorkspace(root: URL(fileURLWithPath: root, isDirectory: true)).main
            let expected = try git.runBounded(["rev-parse", "HEAD"], maxOutput: 4096, timeout: 30)
            try #require(expected.status == 0 && expected.text.count >= 40)
            var refused = 0, answered = 0
            for free in 0...14 {
                let held = Held()
                held.fill(leaving: free)
                let before = GitPipeExhaustionTests.openDescriptors()
                do {
                    let out = try git.runBounded(["rev-parse", "HEAD"], maxOutput: 4096, timeout: 30)
                    #expect(out.status == 0 && out.stdout == expected.stdout, "\(free) free: status \(out.status), \(out.stdout.count) bytes")
                    answered += 1
                } catch { refused += 1 }
                #expect(GitPipeExhaustionTests.openDescriptors() == before, "\(free) free: a descriptor was left open or closed twice")
                held.release()
            }
            #expect(refused > 0 && answered > 0, "both were met: \(refused) refused, \(answered) answered")
        }
    }

    /// Git's input. One descriptor is free when the call starts and more are given back before git does, the order in which
    /// the old pipe (made first) was 0 and 0 and git then started on it.
    @Test func gitsInputIsNeverThisProcessesOwn() async throws {
        let root = try GitFixture(files: ["a.txt": "one\n"]).root.path
        await #expect(processExitsWith: .success) { [root = root as String] in
            try #require(GitPipeExhaustionTests.prepareChild())
            var git = GitWorkspace(root: URL(fileURLWithPath: root, isDirectory: true)).main
            let args = ["cat-file", "--batch-check"], input = Data("HEAD\n".utf8)
            let expected = try git.run(args, stdin: .data(input))
            try #require(String(decoding: expected.stdout, as: UTF8.self).contains(" commit "))
            for free in 0...14 {
                let held = Held()
                held.fill(leaving: free)
                let before = GitPipeExhaustionTests.openDescriptors()
                do {
                    let out = try git.run(args, stdin: .data(input))
                    #expect(out.stdout == expected.stdout, "\(free) free: \(out.stdout.count) bytes")
                } catch {}
                #expect(GitPipeExhaustionTests.openDescriptors() == before, "\(free) free: a descriptor was left open or closed twice")
                held.release()
            }
            // The checks before git is started need descriptors too and refuse first; here they run out after the checks.
            let open = GitPipeExhaustionTests.openDescriptors()
            var refused = 0, answered = 0
            for free in 0...14 {
                let held = Held()
                git.tempRootObserver = { _ in held.fill(leaving: free) }
                do {
                    let out = try git.run(args, stdin: .data(input))
                    #expect(out.stdout == expected.stdout, "\(free) free after the checks: \(out.stdout.count) bytes")
                    answered += 1
                } catch { refused += 1 }
                held.release()
                #expect(GitPipeExhaustionTests.openDescriptors() == open, "\(free) free after the checks: a descriptor was left open or closed twice")
            }
            #expect(refused > 2 && answered > 0, "both were met: \(refused) refused, \(answered) answered")
            let held = Held()
            git.tempRootObserver = { _ in held.release(12) }
            held.fill(leaving: 1)
            let out = try git.run(args, stdin: .data(input))
            #expect(out.status == 0 && out.stdout == expected.stdout, "status \(out.status), \(out.stdout.count) bytes: \(out.stderr)")
            held.release()
        }
    }

    /// The two files that take git's output are gone again when the call is refused between making them and opening them. That
    /// takes another thread: making a file needs two descriptors and opening it one. So one thread takes a descriptor at a
    /// moment that moves on with every call.
    @Test func noOutputFileIsLeftBehind() async throws {
        let root = try GitFixture(files: ["a.txt": "one\n"]).root.path
        await #expect(processExitsWith: .success) { [root = root as String] in
            try #require(GitPipeExhaustionTests.prepareChild())
            var git = GitWorkspace(root: URL(fileURLWithPath: root, isDirectory: true)).main
            git.tempRoot = URL(fileURLWithPath: root + "/.git/brahma-tmp", isDirectory: true)
            _ = try git.run(["rev-parse", "HEAD"])
            for attempt in 0..<600 {
                let held = Held(), taken = DispatchGroup()
                git.tempRootObserver = { _ in
                    held.fill(leaving: 2)
                    let moment = DispatchTime.now().uptimeNanoseconds + UInt64(attempt % 300) * 2_000
                    taken.enter()
                    Thread.detachNewThread {   // scope-escape: takes one descriptor; makes no files
                        while DispatchTime.now().uptimeNanoseconds < moment {}
                        held.take()
                        taken.leave()
                    }
                }
                _ = try? git.run(["rev-parse", "HEAD"])
                taken.wait()
                held.release()
                let left = try FileManager.default.contentsOfDirectory(atPath: git.tempRoot.path)
                try #require(left.isEmpty, "call \(attempt): git's output files were left: \(left)")
            }
        }
    }
}
