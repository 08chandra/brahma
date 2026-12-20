import Testing
import Foundation
@testable import BrahmaSafety

/// `Spawn.launch` starts nothing when a part of the child's setup fails, and `FileLimit` keeps the engine's descriptors below
/// `OPEN_MAX`, where `posix_spawn` takes them. Before, a stream that could not be set up started the child with it closed: the
/// next file the child opened took the number, and its output went into that file.
///
/// A test that changes this process's limit or counts its descriptors runs in a child of its own (an exit test), so it never
/// disturbs the suites beside it.
@Suite(.scratch, .serialized) struct SpawnRefusalTests {
    static let root = URL(fileURLWithPath: "/", isDirectory: true)

    #if canImport(Darwin)
    /// `OPEN_MAX` itself, above it, and negative: each of the three streams, each leadership.
    @Test(arguments: [10_240, 1_000_000, -1] as [Int32], [0, 1, 2] as [Int32])
    func aStreamThatCannotBeSetUpStartsNothing(source: Int32, stream: Int32) throws {
        let dir = try tempDir()
        for (n, leadership) in [Spawn.Leadership.none, .group, .session].enumerated() {
            let mark = dir.appending(path: "started-\(n)")
            func at(_ fd: Int32) -> Spawn.Stream { fd == stream ? .fd(source) : .null }
            do {
                let pid = try Spawn.launch(executable: "/usr/bin/touch", arguments: ["touch", mark.path], environment: [:], cwd: Self.root,
                                           cwdDescriptor: nil, stdin: at(0), stdout: at(1), stderr: at(2), leadership: leadership)
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                Issue.record("a child started with its descriptor \(stream) closed (\(leadership))")
            } catch let failure as Spawn.Failure {
                #expect(failure.message == "cannot set up the child's descriptor \(stream) (Bad file descriptor)")
            }
            #expect(!FileManager.default.fileExists(atPath: mark.path), "nothing ran (\(leadership))")
        }
    }

    /// The engine's real case: its descriptors are used up to `OPEN_MAX` under a higher soft limit, so every pipe it makes lies
    /// above. Every entry refuses with the reason, and leaves no descriptor of its own open.
    @Test(.enabled(if: SpawnRefusalTests.hardLimit >= 12_000, "the hard limit is too low to hold descriptors above OPEN_MAX"))
    func everyEntryRefusesAndLeavesNoDescriptorOpen() async throws {
        let output = try tempDir().appending(path: "check.out").path
        await #expect(processExitsWith: .success) { [output = output as String] in
            try #require(SpawnRefusalTests.setSoft(12_000))
            let null = open("/dev/null", O_RDWR | O_CLOEXEC)
            while true {
                let fd = fcntl(null, F_DUPFD_CLOEXEC, 0)
                try #require(fd >= 0)
                if fd >= 10_240 { close(fd); break }
            }
            let root = SpawnRefusalTests.root, before = SpawnRefusalTests.openDescriptors()
            let text = "cannot set up the child's descriptor"
            func refused(_ what: String, _ body: () throws -> Void) {
                do { try body(); Issue.record("\(what) started a child") } catch { #expect("\(error)".contains(text), "\(what): \(error)") }
                #expect(SpawnRefusalTests.openDescriptors() == before, "\(what) left a descriptor open")
            }
            refused("run") { _ = try Spawn.run("/usr/bin/true", [], cwd: root, env: [:], timeout: .seconds(10), outputCap: 16) }
            refused("start with data") { _ = try Spawn.start("/usr/bin/true", [], cwd: root, env: [:], stdin: .data(Data("in".utf8))) }
            let pair = try Spawn.pipePair()
            #expect(pair.read >= 10_240 && pair.write >= 10_240)
            for leadership in [true, false] {
                do {
                    _ = try ProcessGroupChild.spawn(executable: "/usr/bin/true", arguments: ["true"], environment: [:], workingDirectory: root,
                                                    output: pair.write, stdin: pair.read, newSession: leadership)
                    Issue.record("the group spawn started a child")
                } catch { #expect("\(error)".contains(text)) }
            }
            // The caller's descriptors are still the caller's.
            #expect(fcntl(pair.read, F_GETFD) >= 0 && fcntl(pair.write, F_GETFD) >= 0)
            close(pair.read); close(pair.write)
            let bounded = GroupExec.run(executable: "/usr/bin/true", arguments: [], environment: [:], output: .capture(cap: 16, stderr: true), timeout: 10)
            #expect(!bounded.launched && bounded.status == -1 && bounded.error?.contains(text) == true)
            let check = GroupRun.run(executable: "/usr/bin/true", arguments: ["true"], workingDirectory: root, timeout: 10,
                                     outputURL: URL(fileURLWithPath: output), environment: [:], termGrace: 1, clock: { AwakeTime.uptime() },
                                     cancel: GroupRun.CancelFlag())
            #expect(check.exitCode == nil && !check.timedOut && check.tail.contains(text), "never a pass: \(check)")
            #expect(SpawnRefusalTests.openDescriptors() == before)
        }
    }

    @Test(.enabled(if: SpawnRefusalTests.hardLimit >= 12_000, "the hard limit is too low to be lowered from"))
    func aHigherSoftLimitIsLoweredAndALowerOneRaised() async {
        await #expect(processExitsWith: .success) {
            try #require(SpawnRefusalTests.setSoft(12_000))
            #expect(FileLimit.raise()?.hasPrefix("soft limit set from 12000 to 10240 (hard ") == true)
            #expect(SpawnRefusalTests.soft() == 10_240)
            #expect(FileLimit.raise()?.hasSuffix("(unchanged)") == true)
            try #require(SpawnRefusalTests.setSoft(300))
            #expect(FileLimit.raise()?.hasPrefix("soft limit set from 300 to 10240 (hard ") == true)
            #expect(SpawnRefusalTests.soft() == 10_240)
            // Every descriptor the process can now get is one a child can be given.
            var last: Int32 = -1
            while case let fd = open("/dev/null", O_RDWR | O_CLOEXEC), fd >= 0 { last = max(last, fd) }
            #expect(errno == EMFILE && last == 10_239)
            let pid = try Spawn.launch(executable: "/usr/bin/true", arguments: ["true"], environment: [:], cwd: SpawnRefusalTests.root,
                                       cwdDescriptor: nil, stdin: .fd(last), stdout: .fd(last), stderr: .fd(last), leadership: .group)
            var status: Int32 = -1
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            #expect(status == 0)
        }
    }

    @Test(.enabled(if: SpawnRefusalTests.hardLimit >= 5000, "the hard limit is already below"))
    func aHardLimitBelowTheTargetIsRespected() async {
        await #expect(processExitsWith: .success) {
            var limit = rlimit(rlim_cur: 400, rlim_max: 5000)
            try #require(setrlimit(RLIMIT_NOFILE, &limit) == 0)
            #expect(FileLimit.raise() == "soft limit set from 400 to 5000 (hard 5000)")
            #expect(FileLimit.raise() == "soft 5000, hard 5000 (unchanged)")
            #expect(SpawnRefusalTests.soft() == 5000)
        }
    }
    #endif

    /// Every setup call's status goes through `setup`, which refuses a failed one. The attribute calls cannot be made to fail
    /// from outside, so the source is checked for a call whose status is dropped.
    @Test func noSetupStatusIsDropped() throws {
        #expect(throws: Spawn.Failure(message: "cannot give the child its own group (Invalid argument)")) {
            try Spawn.setup(EINVAL, "give the child its own group")
        }
        #expect(throws: Never.self) { try Spawn.setup(0, "give the child its own group") }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/BrahmaSafety/Process/Spawn.swift")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        let call = /posix_spawn(attr|_file_actions)_(init|set\w+|add\w+)\(/
        let calls = lines.enumerated().filter { !$0.element.contains("///") && $0.element.contains(call) }
        #expect(calls.count >= 14, "the scan finds the calls: \(calls.count)")
        let kept = /(try setup\(|let queued = .*|chdirStatus = |^ +: )posix_spawn/
        for (n, line) in calls where !line.contains(kept) { Issue.record("Spawn.swift:\(n + 1) drops a status: \(line)") }
    }

    /// The attributes took: a group child leads its group, a session child its session, and one with neither stays here.
    @Test func theChildGetsTheLeadershipAskedFor() throws {
        for leadership in [Spawn.Leadership.none, .group, .session] {
            let pid = try Spawn.launch(executable: "/bin/sleep", arguments: ["sleep", "30"], environment: [:], cwd: Self.root,
                                       cwdDescriptor: nil, stdin: .null, stdout: .null, stderr: .null, leadership: leadership)
            let (group, session) = (getpgid(pid), getsid(pid))
            kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            #expect(group == (leadership == .none ? getpgrp() : pid), "\(leadership)")
            #expect(session == (leadership == .session ? pid : getsid(0)), "\(leadership)")
        }
    }

    #if canImport(Darwin)
    static var hardLimit: UInt64 {
        var limit = rlimit()
        return getrlimit(RLIMIT_NOFILE, &limit) == 0 ? limit.rlim_max : 0
    }

    static func soft() -> UInt64 {
        var limit = rlimit()
        return getrlimit(RLIMIT_NOFILE, &limit) == 0 ? limit.rlim_cur : 0
    }

    static func setSoft(_ value: UInt64) -> Bool {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return false }
        limit.rlim_cur = value
        return setrlimit(RLIMIT_NOFILE, &limit) == 0
    }

    static func openDescriptors() -> Int { (0..<Int32(12_000)).count { fcntl($0, F_GETFD) >= 0 } }
    #endif
}
