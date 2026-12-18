import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import BrahmaSafety

/// A Unix socket listener for the R-R1 tests: every accepted connection is counted and gets `token` (then the end of the
/// stream). Lives under the test's short scratch home (`LocalSocket.maxPathBytes`).
final class TokenListener: @unchecked Sendable {
    let path: String
    let token = "BRAHMA-SVC8-\(UUID().uuidString)"
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    private var stopped = false
    private let done = DispatchSemaphore(value: 0)

    init(runDir: String, name: String) throws {
        fd = try LocalSocket.listen(runDir: runDir, name: name)
        path = runDir + "/" + name
        let thread = Thread { [self] in loop() }
        thread.start()
    }

    var accepts: Int { lock.withLock { count } }

    private func loop() {
        defer { done.signal() }
        while !lock.withLock({ stopped }) {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 50) > 0 else { continue }
            guard let client = try? LocalSocket.accept(fd) else { continue }
            lock.withLock { count += 1 }
            let bytes = Array((token + "\n").utf8)
            _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            close(client)
        }
    }

    func stop() {
        lock.withLock { stopped = true }
        done.wait()
        close(fd)
    }
}

/// Plan R Task 18 (SVC-8, ruling R-R1): the rendered profiles under the real `sandbox-exec`. Every open-profile shape (and
/// its most permissive form) refuses a connect to a listener in `<engine home>/run`, which the same command reaches
/// unsandboxed (the control); and with `(allow network*)` and nothing but the R-R1 lines, the socket is still refused by
/// every spelling a command could use (relative, a symbolic link, a hard link, another case), and neither it nor its
/// directory can be removed, moved, touched or re-created, while a check's checkout under `run/checkouts` keeps working.
@Suite(.scratch, .processTier, .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"), "no /usr/bin/sandbox-exec"))
struct SeatbeltProfileProcessTests {
    struct Fixture {
        let home: String, run: String, socket: String, workspace: String
        let listener: TokenListener
    }

    /// A data home (resolved, under the short scratch home) with a 0700 `run` holding a listening `engine.sock`, and a
    /// workspace beside it.
    func fixture() throws -> Fixture {
        let root = try Scratch.homeDir().resolvedForSandbox
        let home = root.appending(path: "data", directoryHint: .isDirectory), workspace = root.appending(path: "ws", directoryHint: .isDirectory)
        let run = home.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let listener = try TokenListener(runDir: run.path, name: "engine.sock")
        return Fixture(home: home.path, run: run.path, socket: listener.path, workspace: workspace.path, listener: listener)
    }

    /// `argv` under `profile` (nil: unsandboxed), in `cwd`, at most 10 s.
    func run(_ profile: String?, _ argv: [String], cwd: String = "/") throws -> Spawn.Output {
        let (exe, args) = profile.map { ("/usr/bin/sandbox-exec", ["-p", $0] + argv) } ?? (argv[0], Array(argv.dropFirst()))
        return try Spawn.run(exe, args, cwd: URL(fileURLWithPath: cwd, isDirectory: true), env: ["PATH": "/usr/bin:/bin"],
                             timeout: .seconds(10), outputCap: 64 * 1024)
    }

    func nc(_ target: String) -> [String] { ["/usr/bin/nc", "-U", "-w", "3", target] }

    /// The connect is refused: the profile compiled (`true` runs under it), `nc` failed, printed no token, and the listener
    /// took no connection.
    func expectDenied(_ profile: String, _ f: Fixture, target: String, cwd: String = "/", _ label: String) throws {
        let compiled = try run(profile, ["/usr/bin/true"])
        #expect(compiled.status == 0, "\(label): the profile did not compile: \(String(decoding: compiled.stderr, as: UTF8.self))")
        let before = f.listener.accepts
        let out = try run(profile, nc(target), cwd: cwd)
        let text = String(decoding: out.stdout + out.stderr, as: UTF8.self)
        #expect(out.status != 0 && !out.timedOut, "\(label): nc exited \(out.status): \(text)")
        #expect(!text.contains(f.listener.token), "\(label): the token came back through the sandbox")
        #expect(f.listener.accepts == before, "\(label): the listener accepted a sandboxed connection")
    }

    /// The control: the same command unsandboxed reaches the listener (so a refusal under a profile is the profile's).
    func expectControl(_ f: Fixture, target: String? = nil, cwd: String = "/") throws {
        let before = f.listener.accepts
        let out = try run(nil, nc(target ?? f.socket), cwd: cwd)
        #expect(out.status == 0 && String(decoding: out.stdout, as: UTF8.self).contains(f.listener.token), "control: \(out)")
        #expect(f.listener.accepts == before + 1)
    }

    /// `(allow default)`, every network operation allowed, then only the R-R1 lines for `home` (ruling 20), with `writable`
    /// as the policy's writable entries.
    static func rrOnly(_ home: String, writable: [String] = []) -> String {
        (["(version 1)", "(allow default)", "(allow network*)"] + SeatbeltProfile.engineSocketRules(engineHomes: [home], writable: writable))
            .joined(separator: "\n") + "\n"
    }

    /// `profile` with a future broad allow spliced in before its R-R1 lines: every network operation and every Unix socket.
    static func withBroadAllow(_ profile: String) -> String {
        var lines = profile.split(separator: "\n").map(String.init)
        lines.insert(contentsOf: ["(allow network*)", "(allow network-outbound (remote unix-socket))", "(allow network-outbound (subpath \"/\"))",
                                  "(allow file-write* (subpath \"/\"))"], at: lines.count - 2)
        return lines.joined(separator: "\n") + "\n"
    }

    @Test func everyShapeDeniesTheEngineSocket() throws {
        let f = try fixture()
        defer { f.listener.stop() }
        try expectControl(f)
        let baseline = SeatbeltProfileTests.baseline(engineHomes: [f.home])
        for shape in SeatbeltProfileTests.everyShape(home: f.home) {
            let profile = SeatbeltProfile.render(shape.policy, baseline: baseline, proxyPort: shape.proxy, marker: shape.marker)
            try expectDenied(profile, f, target: f.socket, shape.name)
        }
        try expectControl(f)
    }

    /// The most permissive real shape (listening ports, the egress proxy, the toolchain, a writable checkout inside the data
    /// home's run directory, the marker), as rendered and with a future broad allow spliced in before the R-R1 lines; and
    /// the R-R1 lines alone after `(allow network*)`: refused by every spelling of the socket.
    @Test func everySpellingIsDenied() throws {
        let f = try fixture()
        defer { f.listener.stop() }
        let fm = FileManager.default
        // A symbolic link and a hard link to the socket in the workspace, a link to the data home, and the home's name in
        // another case (this disk is case-insensitive; on a case-sensitive one that spelling names nothing).
        let symlink = f.workspace + "/sym.sock", hardlink = f.workspace + "/hard.sock", homeLink = f.workspace + "/home-link"
        try fm.createSymbolicLink(atPath: symlink, withDestinationPath: f.socket)
        try fm.linkItem(atPath: f.socket, toPath: hardlink)
        try fm.createSymbolicLink(atPath: homeLink, withDestinationPath: f.home)
        let upper = URL(fileURLWithPath: f.home).deletingLastPathComponent().appending(path: "DATA").path + "/run/engine.sock"
        let caseInsensitive = fm.fileExists(atPath: upper)
        for target in [symlink, hardlink, homeLink + "/run/engine.sock"] + (caseInsensitive ? [upper] : []) { try expectControl(f, target: target) }
        try expectControl(f, target: "run/engine.sock", cwd: f.home)

        let baseline = SeatbeltProfileTests.baseline(engineHomes: [f.home])
        let permissive = SeatbeltProfileTests.everyShape(home: f.home).last!
        let rendered = SeatbeltProfile.render(permissive.policy, baseline: baseline, proxyPort: permissive.proxy, marker: permissive.marker)
        for (name, profile) in [("rendered", rendered), ("rendered + broad allow", Self.withBroadAllow(rendered)), ("R-R1 alone", Self.rrOnly(f.home, writable: [f.workspace]))] {
            try expectDenied(profile, f, target: f.socket, "\(name): absolute")
            try expectDenied(profile, f, target: "run/engine.sock", cwd: f.home, "\(name): relative")
            try expectDenied(profile, f, target: symlink, "\(name): symbolic link")
            try expectDenied(profile, f, target: hardlink, "\(name): hard link")
            try expectDenied(profile, f, target: homeLink + "/run/engine.sock", "\(name): through a link to the home")
            if caseInsensitive { try expectDenied(profile, f, target: upper, "\(name): another case") }
        }
        try expectControl(f)
    }

    /// The file half, under the R-R1 lines alone after `(allow network*)` and `(allow default)`, and with a broad write
    /// allow spliced in before them: nothing in the run directory can be written but the policy's own checkout there. The
    /// socket cannot be removed, touched, renamed or re-created; the engine's other files there (`service.lock`,
    /// `service-starts`) cannot be changed, removed or replaced; no new entry can be made; the run directory, the data home
    /// and its parent cannot be moved or have their mode changed; no other listener can take the socket's name. The checkout
    /// keeps working.
    @Test func socketAndRunDirectoryCannotBeReplaced() throws {
        let f = try fixture()
        defer { f.listener.stop() }
        let fm = FileManager.default
        let checkout = f.run + "/checkouts/r1"
        try fm.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        let lock = f.run + "/service.lock", starts = f.run + "/service-starts"
        try Data("4242\n".utf8).write(to: URL(fileURLWithPath: lock))
        try Data("1\n".utf8).write(to: URL(fileURLWithPath: starts))
        let parent = URL(fileURLWithPath: f.home).deletingLastPathComponent().path
        let rr = Self.rrOnly(f.home, writable: [checkout])
        for (name, profile) in [("R-R1 alone", rr), ("R-R1 + broad allow", Self.withBroadAllow(rr))] {
            #expect(try run(profile, ["/usr/bin/true"]).status == 0, "\(name): the profile did not compile")
            for (argv, what) in [(["/bin/rm", "-f", f.socket], "unlink the socket"), (["/usr/bin/touch", "-c", f.socket], "touch the socket"),
                                 (["/bin/mv", f.socket, f.run + "/moved.sock"], "rename the socket"),
                                 (["/bin/mv", f.run, f.home + "/run-moved"], "move the run directory"),
                                 (["/bin/chmod", "755", f.run], "change the run directory's mode"),
                                 (["/bin/sh", "-c", "echo 1 > '\(lock)'"], "overwrite service.lock"),
                                 (["/bin/sh", "-c", "echo 2 >> '\(starts)'"], "append to service-starts"),
                                 (["/bin/rm", "-f", lock], "remove service.lock"),
                                 (["/bin/mv", starts, f.run + "/starts-moved"], "rename service-starts"),
                                 (["/usr/bin/touch", f.run + "/new"], "create a file in the run directory"),
                                 (["/bin/mkdir", f.run + "/checkouts/r2"], "make another checkout"),
                                 (["/bin/mv", f.home, f.home + "-moved"], "rename the data home"),
                                 (["/bin/chmod", "777", f.home], "change the data home's mode"),
                                 (["/bin/mv", parent, parent + "-moved"], "rename the data home's parent")] {
                let out = try run(profile, argv)
                #expect(out.status != 0, "\(name): \(what) was allowed: \(out)")
            }
            #expect(fm.fileExists(atPath: f.socket) && !fm.fileExists(atPath: f.run + "/moved.sock") && !fm.fileExists(atPath: f.home + "/run-moved"))
            #expect(!fm.fileExists(atPath: f.run + "/new") && !fm.fileExists(atPath: f.run + "/checkouts/r2") && !fm.fileExists(atPath: f.home + "-moved"))
            #expect((try? String(contentsOfFile: lock, encoding: .utf8)) == "4242\n" && (try? String(contentsOfFile: starts, encoding: .utf8)) == "1\n")
            #expect(((try fm.attributesOfItem(atPath: f.run))[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            try expectControl(f)

            // The policy's own checkout in the run directory still works.
            let work = try run(profile, ["/bin/sh", "-c", "mkdir d && echo x > d/f && mv d/f d/g && cat d/g && rm -r d && /bin/pwd -P"], cwd: checkout)
            #expect(work.status == 0 && String(decoding: work.stdout, as: UTF8.self).contains(checkout), "\(name): \(work)")
        }

        // No listener can take the name: a second data home whose run directory holds no socket yet.
        let other = URL(fileURLWithPath: f.home).deletingLastPathComponent().appending(path: "data2/run", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let fake = other.appending(path: "engine.sock").path
        let home2 = other.deletingLastPathComponent().path
        for profile in [Self.rrOnly(home2, writable: [f.workspace]), Self.withBroadAllow(Self.rrOnly(home2, writable: [f.workspace]))] {
            #expect(try run(profile, ["/usr/bin/true"]).status == 0, "the profile did not compile")
            let bound = try run(profile, ["/usr/bin/nc", "-l", "-U", fake])
            #expect(bound.status != 0 && !bound.timedOut, "a sandboxed listener took the engine socket's name: \(bound)")
            #expect(!fm.fileExists(atPath: fake))
        }
    }

    /// Seatbelt matches the real path a firmlink resolves to, and `realpath` keeps the Data volume's spelling
    /// (`/System/Volumes/Data/Users/…`): R-R1 lines rendered for that spelling are inert (the connect goes through), so
    /// `SandboxPolicyCheck.recheck` refuses an engine home spelled so. The real spelling's lines refuse a connect through the
    /// alias spelling of the socket.
    @Test func aliasSpelledHomeIsInertAndRefused() throws {
        let f = try fixture()
        defer { f.listener.stop() }
        let alias = "/System/Volumes/Data" + f.home
        guard FileManager.default.fileExists(atPath: alias + "/run/engine.sock") else { return }   // no Data volume firmlink here
        let before = f.listener.accepts
        let inert = try run(Self.rrOnly(alias, writable: [f.workspace]), nc(f.socket))
        #expect(inert.status == 0 && String(decoding: inert.stdout, as: UTF8.self).contains(f.listener.token) && f.listener.accepts == before + 1,
                "the alias-spelled rules held, so this test no longer shows why the alias is refused: \(inert)")
        let baseline = SeatbeltProfileTests.baseline(engineHomes: [alias])
        #expect(baseline.engineHomes.map(\.path) == [alias], "the baseline kept the alias spelling")
        let policy = ValidatedPolicy(writable: [f.workspace], readable: [], network: .none, toolchain: false, memoryLimit: nil, confined: nil)
        #expect { try SandboxPolicyCheck.recheck(policy, baseline: baseline) } throws: { "\($0)".contains("alias spelling") }
        try SandboxPolicyCheck.recheck(policy, baseline: SeatbeltProfileTests.baseline(engineHomes: [f.home]))
        try expectDenied(Self.rrOnly(f.home, writable: [f.workspace]), f, target: alias + "/run/engine.sock", "the alias spelling of the socket")
    }
}
