import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import BrahmaSafety

/// Plan R Task 14 (kernel): the engine's socket in its private run directory. Every directory here is under the test's
/// scratch home root (`~/.brahma-test-<pid>/…`), short enough for a 103-byte socket path.
@Suite(.scratch, .processTier) struct LocalSocketTests {
    /// A fresh run directory, mode 0700.
    private func runDir() throws -> String {
        let run = try Scratch.homeDir().appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        return run.path
    }

    private func mode(_ path: String) throws -> (type: FileAttributeType?, permissions: Int) {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.type] as? FileAttributeType, (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1)
    }

    private func refusal(_ body: () throws(LocalSocketError) -> Int32) -> LocalSocketError? {
        do {
            let fd = try body()
            close(fd)
            return nil
        } catch {
            return error
        }
    }

    @Test func refusesSymlinkedRunDir() throws {
        let real = try runDir()
        let link = URL(fileURLWithPath: real).deletingLastPathComponent().appending(path: "linked").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        guard case .runDirUnusable(let path, let problem)? = refusal({ () throws(LocalSocketError) in
            try LocalSocket.listen(runDir: link, name: "engine.sock")
        }) else { Issue.record("a symlinked run directory was used"); return }
        #expect(path == link)
        #expect(problem.contains("symbolic link"))
        guard case .runDirUnusable? = refusal({ () throws(LocalSocketError) in try LocalSocket.connect(runDir: link, name: "engine.sock", expectedServerPid: getpid()) }) else {
            Issue.record("connect went through a symlinked run directory"); return
        }
    }

    @Test func refusesGroupReadableRunDir() throws {
        let dir = try runDir()
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: dir)   // exec-bit fixture: a directory mode
        let error = refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: "engine.sock") }
        #expect(error == .runDirNotPrivate(path: dir, owner: UInt32(getuid()), mode: 0o750))
        #expect(!FileManager.default.fileExists(atPath: dir + "/engine.sock"))
    }

    @Test func refusesRelativeRunDirAndBadNames() throws {
        let dir = try runDir()
        for bad in ["run", dir + "/", dir + "/.", dir + "/../run", "/" + dir, dir + "\u{0}x"] {
            #expect(refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: bad, name: "engine.sock") } == .runDirNotAbsolute(bad))
        }
        for name in ["", ".", "..", "a/b"] {
            #expect(refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: name) } == .badName(name))
        }
    }

    /// An access control list can open a 0700 directory to others: refused whatever the mode says (macOS).
    @Test func refusesRunDirWithACL() throws {
        let dir = try runDir()
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow list,search", dir]
        try chmod.run()
        TestReap.wait(chmod, limit: TestReap.runLimit)
        try #require(chmod.terminationStatus == 0)
        #expect(try mode(dir).permissions == 0o700, "the mode alone reads private")
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: "engine.sock") } == .runDirHasACL(path: dir))
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid()) } == .runDirHasACL(path: dir))
    }

    /// A link planted at the socket's name is never followed, unlinked or connected through.
    @Test func symlinkAtSocketNameRefused() throws {
        let dir = try runDir()
        let target = try Scratch.homeDir().appending(path: "elsewhere.sock").path
        let entry = dir + "/engine.sock"
        try FileManager.default.createSymbolicLink(atPath: entry, withDestinationPath: target)
        for error in [refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: "engine.sock") },
                      refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid()) }] {
            guard case .entryNotOurs(let path, let problem)? = error else { Issue.record("a link at the socket's name: \(String(describing: error))"); continue }
            #expect(path == entry)
            #expect(problem.contains("symbolic link"))
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: entry) == target, "the link is left in place")
        #expect(!FileManager.default.fileExists(atPath: target), "nothing was bound through it")
    }

    @Test func socketIs0600() throws {
        let dir = try runDir()
        let fd = try LocalSocket.listen(runDir: dir, name: "engine.sock")
        defer { close(fd) }
        let (type, permissions) = try mode(dir + "/engine.sock")
        #expect(type == .typeSocket)
        #expect(permissions == 0o600)
    }

    @Test func staleNonSocketNotUnlinked() throws {
        let dir = try runDir()
        let stale = dir + "/engine.sock"
        try Data("not a socket".utf8).write(to: URL(fileURLWithPath: stale))
        guard case .entryNotOurs(let path, _)? = refusal({ () throws(LocalSocketError) in
            try LocalSocket.listen(runDir: dir, name: "engine.sock")
        }) else { Issue.record("a regular file at the socket's name was not refused"); return }
        #expect(path == stale)
        #expect(try String(contentsOfFile: stale, encoding: .utf8) == "not a socket", "left as it was")
    }

    /// A socket of ours left by an engine that died is replaced.
    @Test func staleOwnSocketReplaced() throws {
        let dir = try runDir()
        close(try LocalSocket.listen(runDir: dir, name: "engine.sock"))
        let fd = try LocalSocket.listen(runDir: dir, name: "engine.sock")
        defer { close(fd) }
        let client = try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid())
        close(client)
    }

    @Test func connectRoundTrip() throws {
        let dir = try runDir()
        let listener = try LocalSocket.listen(runDir: dir, name: "engine.sock")
        defer { close(listener) }
        let client = try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid())
        defer { close(client) }
        let server = try LocalSocket.accept(listener)
        defer { close(server) }
        let sent = Array("hello".utf8)
        #expect(write(client, sent, sent.count) == sent.count)
        var received = [UInt8](repeating: 0, count: 16)
        let n = read(server, &received, received.count)
        #expect(Array(received.prefix(max(n, 0))) == sent)
        // Both ends are this process: the uid and pid read back as ours (which end's pid it is cannot be told apart here).
        let peer = try LocalSocket.peer(of: server)
        #expect(peer.uid == UInt32(getuid()))
        #expect(peer.pid == getpid())
        #expect(peer.pidVersion != 0, "the audit token carries the pid version")
    }

    @Test func connectWithNothingListening() throws {
        let dir = try runDir()
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid()) }
                == .notListening(path: dir + "/engine.sock"))
        close(try LocalSocket.listen(runDir: dir, name: "engine.sock"))   // bound, then closed: a socket nobody accepts on
        // A child that another test starts at this very moment holds the listener too, until its exec closes it. While it does, a
        // connect still gets through, so it is asked again. Each of those keeps a place in the backlog, and a full backlog refuses
        // in the same words: only half as many tries as it has places, so a listener that stays open is still told.
        var refused: LocalSocketError?
        for _ in 1...Int(LocalSocket.backlog) / 2 {
            refused = refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid()) }
            if refused == .notAccepting(path: dir + "/engine.sock") { break }
            usleep(250_000)
        }
        #expect(refused == .notAccepting(path: dir + "/engine.sock"))
        #expect(FileManager.default.fileExists(atPath: dir + "/engine.sock"), "a refusing socket is left where it is")
    }

    /// The pid is checked at connect: a peer that is not the expected process (or no expected process) is refused.
    @Test func unexpectedPeerRefused() throws {
        let dir = try runDir()
        let listener = try LocalSocket.listen(runDir: dir, name: "engine.sock")
        defer { close(listener) }
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: 1) }
                == .peerNotExpected(pid: getpid(), expected: 1))
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: nil) }
                == .peerNotExpected(pid: getpid(), expected: nil))
    }

    /// A socket of ours with a second name (a hard link) is neither replaced nor connected to; both names stay.
    @Test func hardLinkedSocketRefused() throws {
        let dir = try runDir()
        close(try LocalSocket.listen(runDir: dir, name: "engine.sock"))
        try FileManager.default.linkItem(atPath: dir + "/engine.sock", toPath: dir + "/other.sock")
        for error in [refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: "engine.sock") },
                      refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid()) }] {
            guard case .entryNotOurs(_, let problem)? = error else { Issue.record("a hard-linked socket: \(String(describing: error))"); continue }
            #expect(problem.contains("hard link"))
        }
        #expect(try mode(dir + "/engine.sock").type == .typeSocket && mode(dir + "/other.sock").type == .typeSocket)
    }

    /// The run directory is swapped by rename between its opening and the bind's re-check: refused (the bind resolved the
    /// path, not the descriptor).
    @Test func runDirSwappedAfterBindRefused() throws {
        let dir = try runDir()
        let moved = dir + "-moved"
        let error = refusal { () throws(LocalSocketError) in
            try LocalSocket.listen(runDir: dir, name: "engine.sock", afterBind: {
                #expect(rename(dir, moved) == 0)
                #expect(mkdir(dir, 0o700) == 0)   // exec-bit fixture: a directory mode
            })
        }
        #expect(error == .runDirMoved(path: dir))
    }

    @Test func pathOf103BytesWorks() throws {
        let dir = try runDir()
        let name = String(repeating: "s", count: LocalSocket.maxPathBytes - dir.utf8.count - 1)
        try #require(!name.isEmpty && name.utf8.count <= 255, "the scratch run directory is too long for this test: \(dir)")
        #expect((dir + "/" + name).utf8.count == 103)
        let listener = try LocalSocket.listen(runDir: dir, name: name)
        defer { close(listener) }
        close(try LocalSocket.connect(runDir: dir, name: name, expectedServerPid: getpid()))
    }

    @Test func pathOf104BytesRefusedNamingBrahmaHome() throws {
        let dir = try runDir()
        let name = String(repeating: "s", count: LocalSocket.maxPathBytes + 1 - dir.utf8.count - 1)
        let error = refusal { () throws(LocalSocketError) in try LocalSocket.listen(runDir: dir, name: name) }
        #expect(error == .pathTooLong(bytes: 104))
        #expect(error?.description.contains("BRAHMA_HOME") == true)
        #expect(refusal { () throws(LocalSocketError) in try LocalSocket.connect(runDir: dir, name: name, expectedServerPid: getpid()) } == .pathTooLong(bytes: 104))
        #expect(!FileManager.default.fileExists(atPath: dir + "/" + name))
    }

    /// The entry is replaced between the bind and the re-check (the test hook): refused, the socket closed.
    @Test func swappedEntryAfterBindRefused() throws {
        let dir = try runDir()
        let path = dir + "/engine.sock"
        let error = refusal { () throws(LocalSocketError) in
            try LocalSocket.listen(runDir: dir, name: "engine.sock", afterBind: {
                #expect(unlink(path) == 0)
                FileManager.default.createFile(atPath: path, contents: Data("swapped".utf8))
            })
        }
        #expect(error == .entryNotOurs(path: path, problem: "was replaced after the bind"))
        #expect(try mode(path).type == .typeRegular, "the swapped-in file is left alone")
    }

    @Test func descriptorsAreCloseOnExec() throws {
        let dir = try runDir()
        let listener = try LocalSocket.listen(runDir: dir, name: "engine.sock")
        defer { close(listener) }
        let client = try LocalSocket.connect(runDir: dir, name: "engine.sock", expectedServerPid: getpid())
        defer { close(client) }
        let accepted = try LocalSocket.accept(listener)
        defer { close(accepted) }
        for fd in [listener, client, accepted] {
            #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
            var on: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            #expect(getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, &length) == 0 && on != 0, "never SIGPIPE")
        }
    }
}
