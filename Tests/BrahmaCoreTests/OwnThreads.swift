import Testing
import Foundation

/// `@Test(.ownThread)`: for a synchronous body that blocks for long (a walk through hundreds of git calls, a git that hangs until its limit).
///
/// The tests of a target share one pool of threads, one for each core. A synchronous body keeps its thread until it returns, so a dozen such
/// cases stop every other test of the run, whose own waits then run out. With this trait the body runs on one of a few threads that are
/// kept for such bodies. It stays in the test's task: what it records counts against its test, and task-local values (the scratch scope, the
/// engine's tools) reach it, which they do not on a thread or a queue it is handed to.
///
/// The bodies wait for each other when there are more of them than threads; none may wait for another one's work.
struct OwnThreadTrait: TestTrait, TestScoping {
    func scopeProvider(for test: Test, testCase: Test.Case?) -> OwnThreadTrait? { testCase == nil ? nil : self }

    /// (Before macOS 15 a task cannot choose where it runs: there the body stays on the shared pool.)
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard #available(macOS 15.0, *) else { return try await function() }
        try await withTaskExecutorPreference(OwnThreads.shared) { try await function() }
    }
}

extension Trait where Self == OwnThreadTrait {
    static var ownThread: OwnThreadTrait { OwnThreadTrait() }
}

/// The threads behind `.ownThread`: the process's, they never end.
@available(macOS 15.0, *) final class OwnThreads: TaskExecutor, @unchecked Sendable {
    static let shared = OwnThreads(count: 6), name = "test bodies that block"

    private let changed = NSCondition()
    private var waiting: [UnownedJob] = []

    private init(count: Int) {
        for _ in 1...count {
            let thread = Thread { [self] in while true { runNext() } }  // scope-escape: runs jobs of the tests' tasks, which bring their scope
            thread.name = Self.name
            thread.stackSize = 8 << 20
            thread.start()
        }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        changed.withLock { waiting.append(job) }
        changed.signal()
    }

    private func runNext() {
        changed.lock()
        while waiting.isEmpty { changed.wait() }
        let job = waiting.removeFirst()
        changed.unlock()
        autoreleasepool { job.runSynchronously(on: asUnownedTaskExecutor()) }
    }
}

/// What the tests with `.ownThread` count on.
@Suite(.scratch) struct OwnThreadTests {
    /// The body is off the shared pool, and still its test's: the scope that removes its folders, and the test its failures go to.
    @Test(.ownThread, arguments: [1, 2]) func theBodyStaysItsTests(_ n: Int) throws {
        if #available(macOS 15.0, *) { #expect(Thread.current.name == OwnThreads.name) }
        #expect(ScratchScope.current != nil && Test.current?.name == "theBodyStaysItsTests(_:)" && Test.Case.current != nil)
    }
}
