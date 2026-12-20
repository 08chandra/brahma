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

        func release(_ count: Int = .max) {
            lock.withLock { for _ in 0..<min(count, fds.count) { close(fds.removeLast()) } }
        }
    }

    /// Run first in each child: the traps every temp dir arms, the engine's tools, and few descriptors to use up.
    static func prepareChild() -> Bool {
        _ = keychainTrapArmed
        _ = toolPathsInstalled
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return false }
        limit.rlim_cur = 128
        return setrlimit(RLIMIT_NOFILE, &limit) == 0
    }

    static func openDescriptors() -> Int { (0..<Int32(128)).count { fcntl($0, F_GETFD) >= 0 } }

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
            let held = Held()
            git.tempRootObserver = { _ in held.release(12) }
            held.fill(leaving: 1)
            let out = try git.run(args, stdin: .data(input))
            #expect(out.status == 0 && out.stdout == expected.stdout, "status \(out.status), \(out.stdout.count) bytes: \(out.stderr)")
            held.release()
        }
    }
}
