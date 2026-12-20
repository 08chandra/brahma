import Testing
import Foundation
import CryptoKit

// Shared by BrahmaCoreTests, BrahmaAppModelTests, BrahmaMapKitTests and BrahmaSafetyTests: the copies are byte-identical (TempHygieneTests checks). All targets
// run in one test process; each module keeps its own registry, so each works in its own subroot (`Scratch.moduleTag`).

/// Test scratch space, structural. One root per test process (`$TMPDIR/brahma-test-<pid>/<TestTarget>/`), one directory
/// per test case (`tempDir()`), removed when the test case ends — passed, failed or thrown — by the `.scratch` trait every
/// suite carries, so no test has to remember a `defer`. A crash leaks at most the one root, which the next test process
/// removes (its pid is dead). Fake executables (`FakeTools`) are written once per process under `<subroot>/tools/`, keyed
/// by content, so the suite does not mint a fresh executable per test (macOS assesses every new one).
///
/// The guards are order-independent: when a test case ends, `ScratchScope.finish()` records an issue against THAT test if
/// one of its directories survives removal (after retries) or holds an executable the test made outside the shared tool
/// dir; `tempDir()` outside a scope records an issue against the running test. `ScratchHygieneTests` re-checks the
/// process-level lists, and the exit hook prints them.
/// `realpath` only (this file is shared by modules that do not all import BrahmaSafety).
enum SandboxPathLite {
    static func resolve(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }
}

enum Scratch {
    static let pid = getpid()
    static let rootName = "brahma-test-\(pid)"
    fileprivate static let temporaryBase = FileManager.default.temporaryDirectory
    fileprivate static let homeBase = FileManager.default.homeDirectoryForCurrentUser
    /// The test target this copy is compiled into (`BrahmaCoreTests`, `BrahmaAppModelTests`, `BrahmaMapKitTests`, `BrahmaSafetyTests`).
    static let moduleTag = String(#fileID.prefix { $0 != "/" })

    /// `$TMPDIR/brahma-test-<pid>/<TestTarget>/`, created on first use; stale roots are swept first.
    static let root: URL = makeRoot(in: temporaryBase, prefix: "brahma-test-")

    /// `~/.brahma-test-<pid>/<TestTarget>/`, for the Seatbelt tests (a home denial has to be the real one); same sweep and
    /// exit removal. Reached only through `homeDir()`, so every directory under it is scoped.
    fileprivate static let homeRoot: URL = makeRoot(in: homeBase, prefix: ".brahma-test-")

    /// Plan S step 0: `GIT_CEILING_DIRECTORIES` for a test's own git: the parents of this process's scratch roots, so git run
    /// in a scratch directory whose `.git` is missing never discovers a repository above it.
    static var gitCeilings: String {
        [temporaryBase, homeBase].map { URL(fileURLWithPath: SandboxPathLite.resolve($0.path)).path + ":" + $0.path }.joined(separator: ":")
    }

    /// A fresh directory for the current test case under the owner's real home (Seatbelt tests), removed when the case ends.
    static func homeDir() throws -> URL { try dir(under: homeRoot) }

    /// A fresh directory for the current test case, under `root` (or `parent`), removed when the test case ends.
    static func dir(under parent: URL? = nil) throws -> URL {
        let scope = ScratchScope.current
        let base = parent ?? root
        let url = (scope == nil ? base.appending(path: "orphan", directoryHint: .isDirectory) : base)
            .appending(path: state.nextName(), directoryHint: .isDirectory)
        if let scope {
            scope.register(url)
        } else {
            state.lock.withLock { state.orphans.append(url.path) }
            if Test.current != nil {
                Issue.record("tempDir() outside a scratch scope: this test's type is not a @Suite(.scratch), or the call is in detached work: \(url.path)")
            }
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: roots

    /// This process's start time: the sweep marker carries it, so a root left by a dead process that had our pid is told
    /// from our own (I5), and the two modules sweep each base once per process (I7).
    static let startTime: String = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return "0" }
        return "\(info.kp_proc.p_starttime.tv_sec)"
    }()

    private static func makeRoot(in base: URL, prefix: String) -> URL {
        let fm = FileManager.default
        let rootURL = base.appending(path: prefix + "\(pid)", directoryHint: .isDirectory)
        let marker = rootURL.appending(path: ".swept-\(startTime)")
        let subroot = rootURL.appending(path: moduleTag, directoryHint: .isDirectory)
        // The two modules' first uses may race: a lock on the base directory serialises them.
        let lock = open(base.path, O_RDONLY)
        if lock >= 0 { _ = flock(lock, LOCK_EX) }
        defer { if lock >= 0 { close(lock) } }
        if !fm.fileExists(atPath: marker.path) {
            // Not ours: a root of a dead process that had our pid (I5), or nothing yet.
            if fm.fileExists(atPath: rootURL.path) { removeOnce(rootURL) }
            sweep(in: base, prefix: prefix)
            try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
            fm.createFile(atPath: marker.path, contents: nil)
            fm.createFile(atPath: rootURL.appending(path: ownerMarker).path, contents: Data(checkout.utf8))
        }
        try? fm.createDirectory(at: subroot, withIntermediateDirectories: true)
        _ = exitHook
        return subroot
    }

    /// Removes the roots of this process at exit (the per-test cleanup has emptied them; `tools/` is what is left), and
    /// prints what the guards recorded (the issues were already recorded against the owning tests).
    private static let exitHook: Void = {
        atexit {
            for url in [Scratch.temporaryBase.appending(path: Scratch.rootName), Scratch.homeBase.appending(path: "." + Scratch.rootName)]
            where FileManager.default.fileExists(atPath: url.path) {
                Scratch.removeOnce(url)
            }
            let s = Scratch.state
            let (leaks, orphans, executables) = s.lock.withLock { (s.leaks, s.orphans, s.executables) }
            for (what, list) in [("leaked scratch dirs", leaks), ("orphan scratch dirs", orphans), ("executables outside tools/", executables)]
            where !list.isEmpty {
                FileHandle.standardError.write(Data("brahma tests (\(Scratch.moduleTag)): \(what): \(list.joined(separator: " "))\n".utf8))
            }
        }
    }()

    /// The file in each root naming the checkout whose tests made it (Plan P Task 1): two worktrees share `$TMPDIR` and the
    /// home, and each sweeps only its own dead roots.
    static let ownerMarker = ".owner"

    /// This checkout's folder (the one holding `Tests/`), as the `.owner` marker records it.
    static let checkout: String = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().path

    /// The roots under `base` the startup sweep removes (never this process's):
    /// - its `.owner` marker names `checkout` and its process is dead;
    /// - its marker names a checkout that no longer exists (no `Package.swift`: a removed worktree), and its pid is not a
    ///   running test process;
    /// - it has no marker (it predates the marker) and its pid is not a running test process (SVC-6 review: such roots were
    ///   left in the home for good).
    /// A root of another checkout that still exists is left to that checkout's sweep. Only `mayRemove` paths are ever removed.
    static func deadRoots(in base: URL, prefix: String, checkout: String = Scratch.checkout, now: Date = Date()) -> [URL] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).compactMap { name in
            guard name.hasPrefix(prefix), let other = pidNumber(name.dropFirst(prefix.count)), other != pid else { return nil }
            let url = base.appending(path: name, directoryHint: .isDirectory)
            guard let owner = try? String(contentsOf: url.appending(path: ownerMarker), encoding: .utf8) else {
                return isTestProcess(other) ? nil : url
            }
            if owner == checkout { return isDead(other) ? url : nil }
            let gone = !FileManager.default.fileExists(atPath: URL(fileURLWithPath: owner).appending(path: "Package.swift").path)
            return gone && !isTestProcess(other) ? url : nil
        }
    }

    /// Whether `other` is a running test process (`swift test`'s runner: `swiftpm-testing-helper`, `xctest`, a
    /// `…PackageTests` bundle). One whose executable cannot be read counts as one (its root is kept).
    static func isTestProcess(_ other: Int32) -> Bool {
        guard !isDead(other) else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(other, &buffer, UInt32(buffer.count)) > 0 else { return true }
        let path = String(cString: buffer).lowercased()
        return ["swiftpm-testing-helper", "xctest", "packagetests"].contains { path.contains($0) }
    }

    /// Digits only (I8): `kill` of 0 or a negative number means a process group, never "this root's process".
    static func pidNumber(_ suffix: Substring) -> Int32? {
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int32(suffix)
    }

    static func isDead(_ other: Int32) -> Bool { other > 0 && kill(other, 0) == -1 && errno == ESRCH }

    /// The old per-test layout (`brahma-test-<UUID>` in `$TMPDIR`, `.brahma-test-<UUID>` in the home — nothing else, I3),
    /// swept when older than a day: at most `oldFormatExamined` looked at and `oldFormatRemoved` removed per process start.
    static let oldFormatExamined = 5000, oldFormatRemoved = 1000

    static func isOldFormat(_ suffix: Substring) -> Bool { suffix.count == 36 && UUID(uuidString: String(suffix)) != nil }

    private static func sweep(in base: URL, prefix: String) {
        guard var names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        names.sort()                                                            // deterministic progress through the old dirs (I7)
        var examined = 0, removed = 0, roots = 0
        let dayAgo = Date().addingTimeInterval(-86_400)
        for url in deadRoots(in: base, prefix: prefix) {
            removeOnce(url)
            roots += 1
        }
        for name in names where name.hasPrefix(prefix) {
            let suffix = name.dropFirst(prefix.count)
            if pidNumber(suffix) != nil {
                continue                                                        // a pid root: `deadRoots` above decided
            } else if examined < oldFormatExamined, removed < oldFormatRemoved, isOldFormat(suffix) {
                examined += 1
                let url = base.appending(path: name)
                guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      modified < dayAgo else { continue }
                removeOnce(url)
                removed += 1
            }
        }
        state.lock.withLock { state.sweptRoots += roots; state.sweptOldFormat += removed }
    }

    // MARK: removal

    /// One attempt, no chmod pass, no sleep: the sweep (under the base lock), the stale own-pid root and the exit hook. What
    /// it cannot remove is left for the next process's sweep.
    static func removeOnce(_ url: URL) {
        guard mayRemove(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Whether a removal may reach `url` (safety audit): by text alone, with `.` and `..` folded, it lies inside a root of
    /// this suite: the first part below `$TMPDIR` or the home is `brahma-test-<digits>` / `.brahma-test-<digits>` (or the old
    /// `<prefix><UUID>` layout), never the base itself, its parent, or anything beside the roots (`~/brahma` included).
    static func mayRemove(_ url: URL) -> Bool {
        let target = lexicalParts(url.path)
        for (base, prefix) in [(temporaryBase, "brahma-test-"), (homeBase, ".brahma-test-")] {
            let parts = lexicalParts(base.path)
            guard target.count > parts.count, Array(target.prefix(parts.count)) == parts else { continue }
            let first = target[parts.count]
            guard first.hasPrefix(prefix) else { continue }
            let suffix = first.dropFirst(prefix.count)
            if pidNumber(suffix) != nil || isOldFormat(suffix) { return true }
        }
        return false
    }

    /// A directory `dir(under:)` made for a running case under a parent of the test's choosing (`/tmp`, say): registered
    /// live, named `t<digits>`, at least two parts deep, and no `.` or `..` in its spelling (split on the byte `/`: `/\u{301}` is
    /// one Character, so a Character split would hide a `..` behind a combining mark).
    static func isOwnCaseDir(_ url: URL) -> Bool {
        let parts = lexicalParts(url.path), name = url.lastPathComponent
        return state.isLive(url.path) && parts.count >= 2 && parts.last == name && name.hasPrefix("t")
            && pidNumber(name.dropFirst()) != nil
            && !Array(url.path.utf8).split(separator: UInt8(ascii: "/")).contains { $0.elementsEqual([0x2e]) || $0.elementsEqual([0x2e, 0x2e]) }
    }

    /// `path`'s parts split on the byte `/`, with `.` dropped and `..` folded by text.
    static func lexicalParts(_ path: String) -> [String] {
        var out: [String] = []
        for bytes in Array(path.utf8).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            let part = String(decoding: bytes, as: UTF8.self)
            if part == "." { continue }
            if part == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(part)
        }
        return out
    }

    /// Removes a test's directory (`ScratchScope.finish` only): a tree the test left unwritable is made writable, and a
    /// removal a still-running child races is retried (3 × 50 ms, I4). What still remains is a leak: recorded, and
    /// `finish` fails the owning test.
    @discardableResult
    static func remove(_ url: URL, recordLeak: Bool = true) -> Bool {
        let fm = FileManager.default
        guard mayRemove(url) || isOwnCaseDir(url) else {
            if recordLeak { state.lock.withLock { state.leaks.append(url.path) } }
            return false
        }
        func gone() -> Bool { (try? fm.removeItem(at: url)) != nil || !fm.fileExists(atPath: url.path) }
        if gone() { return true }
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            for case let item as URL in e where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
            }
        }
        for _ in 0..<3 {
            usleep(50_000)
            if gone() { return true }
        }
        if recordLeak { state.lock.withLock { state.leaks.append(url.path) } }
        return false
    }

    // MARK: executables

    /// Executable regular files under `dir` that a test made itself: not a hard link of a shared fake (`FakeTools`), not a
    /// name the test declared with `FakeTools.fixtureMode`, and not inside `.git/` (git's own sample hooks and checkouts)
    /// or `.brahma/bin/` and `.brahma/hooks/` (the engine's shell prefix and pre-commit hook, the subject's own output).
    static func strayExecutables(in dir: URL, allowedNames: Set<String>) -> [String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isExecutableKey, .isDirectoryKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: Array(keys), options: []) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: keys) else { continue }
            let name = url.lastPathComponent
            if v.isDirectory == true {
                // The engine's own executable places: `.brahma/bin` and `.brahma/hooks`, and exactly
                // `dev.brahma.engine/gateway-prefix` (Plan X1 X1-42: `GatewayShellPrefix` writes each Workspace/Full gateway
                // turn's prefix there, 0555, under a test's stand-in for the owner's `~/Library/Caches`).
                let parent = url.deletingLastPathComponent().lastPathComponent
                if name == ".git" || ((name == "bin" || name == "hooks") && parent == ".brahma")
                    || (name == "gateway-prefix" && parent == "dev.brahma.engine") { e.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, v.isExecutable == true, !allowedNames.contains(name) else { continue }
            var st = stat()
            if stat(url.path, &st) == 0, state.isToolInode(UInt64(st.st_ino)) { continue }
            out.append(url.path)
        }
        return out
    }

    // MARK: state

    final class State: @unchecked Sendable {
        let lock = NSLock()
        var counter = 0
        var live: Set<String> = []
        var leaks: [String] = [], orphans: [String] = [], executables: [String] = []
        var sweptRoots = 0, sweptOldFormat = 0
        var written: Set<String> = []
        var toolInodes: Set<UInt64> = []

        /// A counter only: a test's name in the path would show up in what tests assert on (`ultracodeNeverEmitted`...).
        func nextName() -> String {
            let n = lock.withLock { counter += 1; return counter }
            return "t\(n)"
        }
        func isLive(_ path: String) -> Bool { lock.withLock { live.contains(path) } }
        func isToolInode(_ inode: UInt64) -> Bool { lock.withLock { toolInodes.contains(inode) } }
        var leakedPaths: [String] { lock.withLock { leaks } }
        var orphanPaths: [String] { lock.withLock { orphans } }
        var strayExecutablePaths: [String] { lock.withLock { executables } }
    }
    static let state = State()
}

/// The directories one test case made; checked and removed when the case ends, with any problem recorded against that test.
final class ScratchScope: @unchecked Sendable {
    @TaskLocal static var current: ScratchScope?
    private let lock = NSLock()
    private var dirs: [URL] = []
    private var allowedNames: Set<String> = []
    private var endings: [@Sendable () async -> Void] = []

    /// `body` runs when the test case ends (passed, failed or thrown), before its directories are removed: for something the
    /// test left running that still works in them (a started engine). The last one registered runs first.
    func atEnd(_ body: @escaping @Sendable () async -> Void) { lock.withLock { endings.append(body) } }

    func runEndings() async {
        while let body = lock.withLock({ endings.popLast() }) { await body() }
    }

    func register(_ url: URL) {
        lock.withLock { dirs.append(url) }
        Scratch.state.lock.withLock { _ = Scratch.state.live.insert(url.path) }
    }

    func allowExecutable(named name: String) { lock.withLock { _ = allowedNames.insert(name) } }

    func finish() {
        let (mine, allowed) = lock.withLock { let d = dirs; dirs = []; return (d, allowedNames) }
        var strays: [String] = [], leaked: [String] = []
        for url in mine {
            strays += Scratch.strayExecutables(in: url, allowedNames: allowed)
            if !Scratch.remove(url) { leaked.append(url.path) }
            Scratch.state.lock.withLock { _ = Scratch.state.live.remove(url.path) }
        }
        if !strays.isEmpty {
            Scratch.state.lock.withLock { Scratch.state.executables += strays }
            Issue.record("this test wrote executables outside the shared fake-tool dir (use FakeTools.script/bin/install, or FakeTools.fixtureMode for a mode that is itself under test): \(strays)")
        }
        if !leaked.isEmpty {
            Issue.record("this test's scratch directories could not be removed (a child still writing there?): \(leaked)")
        }
    }
}

/// `@Suite(.scratch)` / `@Test(.scratch)`: every `tempDir()` of the test case is removed when the case ends, however it ends.
struct ScratchTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> ScratchTrait? { testCase == nil ? nil : self }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let scope = ScratchScope()
        defer { scope.finish() }
        do { try await ScratchScope.$current.withValue(scope) { try await function() } } catch {
            await scope.runEndings()
            throw error
        }
        await scope.runEndings()
    }
}

extension Trait where Self == ScratchTrait {
    static var scratch: ScratchTrait { ScratchTrait() }
}

/// Fake executables (`#!/bin/sh` scripts standing in for claude, litestream, rclone, git helpers...), written once per process
/// under `<subroot>/tools/<content hash>/` and shared by every test that asks for the same content. Behaviour variants are
/// driven by the script's arguments, its working directory or an environment variable the subject passes through, not by
/// another script file.
enum FakeTools {
    static var toolsDir: URL { Scratch.root.appending(path: "tools", directoryHint: .isDirectory) }

    /// The one executable for this (name, body): `<subroot>/tools/<hash>/<name>`.
    static func script(_ name: String, _ body: String) throws -> URL {
        try bin([name: body]).appending(path: name)
    }

    /// A directory holding exactly these scripts (a PATH entry), written once per process.
    static func bin(_ scripts: [String: String]) throws -> URL {
        let key = hash(scripts)
        let dir = toolsDir.appending(path: key, directoryHint: .isDirectory)
        let fm = FileManager.default
        try Scratch.state.lock.withLock {
            guard !Scratch.state.written.contains(key) else { return }
            if !fm.fileExists(atPath: dir.path) {
                let staging = toolsDir.appending(path: ".\(key)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                for (name, body) in scripts {
                    let url = staging.appending(path: name)
                    try Data(text(body).utf8).write(to: url)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
                try fm.moveItem(at: staging, to: dir)
            }
            for name in scripts.keys {                                          // the shared inodes: hard links of them are not strays
                var st = stat()
                if stat(dir.appending(path: name).path, &st) == 0 { Scratch.state.toolInodes.insert(UInt64(st.st_ino)) }
            }
            Scratch.state.written.insert(key)
        }
        return dir
    }

    /// The shared script hard-linked at `destination`, for an executable that has to sit at its own path (a hook inside a
    /// repository, a program a git config names, a bundle layout). `$0` in the body is that path. No new executable
    /// content is written; a copy is the fallback across volumes. The link shares the shared script's inode: a test must
    /// only run it, never chmod, append to or truncate it in place (an atomic rewrite makes a new inode and is fine).
    static func install(at destination: URL, _ body: String) throws {
        let shared = try script(destination.lastPathComponent, body)
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        do { try fm.linkItem(at: shared, to: destination) } catch { try fm.copyItem(at: shared, to: destination) }
    }

    /// Sets `mode` on a fixture whose mode is itself the thing under test (a hook's mode for the plan barrier, a mode change
    /// under review). The file is never run; its name is allowed by this test's exec-bit walk, copies git makes included.
    static func fixtureMode(_ mode: Int, at url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        ScratchScope.current?.allowExecutable(named: url.lastPathComponent)
    }

    static func text(_ body: String) -> String { "#!/bin/sh\n" + body + (body.hasSuffix("\n") ? "" : "\n") }

    static func hash(_ scripts: [String: String]) -> String {
        var h = SHA256()
        for (name, body) in scripts.sorted(by: { $0.key < $1.key }) {
            for part in [name, "\u{0}", text(body), "\u{0}"] { h.update(data: Data(part.utf8)) }
        }
        return h.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// This target leaves nothing behind (the source scans are in BrahmaCoreTests/TempHygieneTests.swift). The order-independent
/// guard is `ScratchScope.finish()`, which fails the owning test; these re-check the process-level lists (whatever has
/// finished by the time they run) and the roots.
@Suite(.scratch) struct ScratchHygieneTests {
    /// After the startup sweep no root of a dead test process remains, in `$TMPDIR` or in the home (Seatbelt tests).
    @Test func noStaleRootsAfterTheStartupSweep() {
        _ = Scratch.root; _ = Scratch.homeRoot
        // A failure names what it found: the names tell whose they are.
        #expect(Scratch.deadRoots(in: Scratch.temporaryBase, prefix: "brahma-test-").map(\.lastPathComponent) == [])
        #expect(Scratch.deadRoots(in: Scratch.homeBase, prefix: ".brahma-test-").map(\.lastPathComponent) == [])
        #expect(FileManager.default.fileExists(atPath: Scratch.root.path))
        #expect(Scratch.pidNumber("12") == 12 && Scratch.pidNumber("-1") == nil && Scratch.pidNumber("+5") == nil && Scratch.pidNumber("") == nil)
        #expect(Scratch.isOldFormat("3B02DE0E-11AE-4E61-AF53-731D7180DB90") && !Scratch.isOldFormat("home-3B02DE0E") && !Scratch.isOldFormat("12"))
    }

    /// This target's subroots hold only `tools/`, `preview-helper/` (the fake previews' helper call dirs, S9) and the directories of tests still running: a finished test's directory is
    /// gone, none could not be removed, none was made outside a test scope, none held a stray executable.
    @Test func finishedTestsLeaveNothingInTheRoot() throws {
        #expect(Scratch.state.leakedPaths == [], "scratch directories that could not be removed")
        #expect(Scratch.state.orphanPaths == [], "tempDir() called outside a test scope")
        #expect(Scratch.state.strayExecutablePaths == [], "executables written outside the shared fake-tool dir")
        for root in [Scratch.root, Scratch.homeRoot] {
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name != "tools" && name != "orphan" && name != "preview-helper" {
                let path = root.appending(path: name).path
                if Scratch.state.isLive(path) { continue }                   // a test still running
                #expect(!FileManager.default.fileExists(atPath: path), "\(path) outlived its test")
            }
        }
    }

    /// Safety audit: the suite's removals reach only its own roots. Never the bases, the home, the repository's folder (on a
    /// case-insensitive volume `~/Brahma` is `~/brahma`) or a path that climbs out of a root.
    @Test func removalsStayInsideTheSuitesRoots() {
        let home = Scratch.homeBase.path, tmp = Scratch.temporaryBase.path
        for path in [tmp, home, "/", home + "/brahma", home + "/Brahma", home + "/.brahma-test-", home + "/.brahma-test-x1",
                     home + "/.brahma-test-12/..", home + "/.brahma-test-12/../brahma", tmp + "/brahma-test-12/../../x",
                     tmp + "/../brahma-test-12", home + "/brahma-test-12", tmp + "/.brahma-test-12"] {
            #expect(!Scratch.mayRemove(URL(fileURLWithPath: path)), "\(path)")
        }
        for path in [Scratch.root.path, Scratch.homeRoot.path, home + "/.brahma-test-12", tmp + "/brahma-test-12/BrahmaCoreTests/t3",
                     home + "/.brahma-test-3B02DE0E-11AE-4E61-AF53-731D7180DB90"] {
            #expect(Scratch.mayRemove(URL(fileURLWithPath: path)), "\(path)")
        }
    }

    /// The shared tool directory hands the same file back for the same content and a different one for different content,
    /// `install` hard-links it rather than writing another executable, and the exec-bit walk tells a stray from both.
    @Test func fakeToolsAreWrittenOncePerContent() throws {
        let a = try FakeTools.script("probe", "exit 0"), b = try FakeTools.script("probe", "exit 0"), c = try FakeTools.script("probe", "exit 1")
        #expect(a == b && a != c)
        #expect(a.path.hasPrefix(FakeTools.toolsDir.path))
        #expect(FileManager.default.isExecutableFile(atPath: a.path))
        #expect(try String(contentsOf: a, encoding: .utf8) == "#!/bin/sh\nexit 0\n")
        let dir = try tempDir()
        let dest = dir.appending(path: "hook")
        try FakeTools.install(at: dest, "exit 0")
        let inode = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path))?[.systemFileNumber] as? UInt64 }
        #expect(inode(dest) == inode(try FakeTools.script("hook", "exit 0")), "a hard link, not a new executable")
        // The walk: a hard link and a declared fixture pass; a plain executable the test wrote does not (checked here, then
        // its bit is cleared so this test's own finish() does not report it).
        let fixture = dir.appending(path: "fixture"), stray = dir.appending(path: "stray")
        try Data("x".utf8).write(to: fixture); try Data("x".utf8).write(to: stray)
        try FakeTools.fixtureMode(0o755, at: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stray.path)  // exec-bit fixture: the walk's own probe
        #expect(Scratch.strayExecutables(in: dir, allowedNames: ["fixture"]).map { URL(fileURLWithPath: $0).lastPathComponent } == ["stray"])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stray.path)
    }
}

// MARK: - Plan P Task 1: test tiers, event waits, the git template

/// Which tiers this test process runs (Plan P): the unit tier always; `.processTier` tests (real processes, ports, Seatbelt,
/// timing) unless `BRAHMA_TEST_TIER` is `unit` (controller ruling: a plain `swift test` runs every security test; the fast
/// unit-only run is opt-in, `scripts/test.sh unit`); `.liveTier` tests only with `BRAHMA_LIVE=1`, as before.
enum TestTier {
    static var process: Bool { runsProcess(ProcessInfo.processInfo.environment["BRAHMA_TEST_TIER"]) }
    /// Unset or empty, `process` or `all`: the process tier runs. `unit`: it does not.
    static func runsProcess(_ value: String?) -> Bool { value != "unit" }
    static var live: Bool { ProcessInfo.processInfo.environment["BRAHMA_LIVE"] == "1" }
}

extension Trait where Self == ConditionTrait {
    /// Runs unless the run is unit-only (`scripts/test.sh unit`, `BRAHMA_TEST_TIER=unit`).
    static var processTier: Self { .enabled(if: TestTier.process, "process tier: skipped by BRAHMA_TEST_TIER=unit (scripts/test.sh unit)") }
    /// Runs only in the live tier (`BRAHMA_LIVE=1`, owner-run).
    static var liveTier: Self { .enabled(if: TestTier.live, "live tier: BRAHMA_LIVE=1, owner-run") }
}

/// A one-shot event a test awaits instead of polling with sleeps. Safe to fire before anyone waits, and to fire twice. A wait
/// ends with its task too (a time limit cancels the test), fired or not.
final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var lastWait = 0

    var isFired: Bool { lock.withLock { fired } }

    func fire() {
        let resumed: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !fired else { return [] }
            fired = true
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        for c in resumed { c.resume() }
    }

    func wait() async {
        let id: Int = lock.withLock { lastWait += 1; return lastWait }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock {
                    if fired || Task.isCancelled { return true }
                    waiters[id] = c
                    return false
                }
                if now { c.resume() }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?.resume()
        }
    }
}

/// Awaits `signal`; the test's `.timeLimit` is the only bound.
func waitFor(_ signal: Signal) async { await signal.wait() }

/// A git repository with one commit on `main`, made once per test process under the shared tool dir and cloned per test
/// with `cp -c -R` (an APFS clone: no per-test `git init` + commit).
enum TemplateRepo {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var made: URL?

    static var template: URL {
        get throws {
            try lock.withLock {
                if let made { return made }
                let dir = FakeTools.toolsDir.appending(path: "git-template-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("template\n".utf8).write(to: dir.appending(path: "README.md"))
                for args in [["init", "-q", "-b", "main"], ["add", "README.md"],
                             ["-c", "user.name=Brahma Test", "-c", "user.email=test@brahma.invalid", "-c", "commit.gpgsign=false",
                              "commit", "-q", "-m", "template"]] {
                    try run("/usr/bin/git", args, in: dir)
                }
                made = dir
                return dir
            }
        }
    }

    /// `dir` becomes a clone of the template (it must not exist yet).
    static func clone(into dir: URL) throws {
        try run("/bin/cp", ["-c", "-R", try template.path, dir.path], in: nil)
    }

    private static func run(_ tool: String, _ args: [String], in dir: URL?) throws {
        struct Failed: Error, CustomStringConvertible { var description: String }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let dir { p.currentDirectoryURL = dir }
        var env = ProcessInfo.processInfo.environment
        env["GIT_CEILING_DIRECTORIES"] = Scratch.gitCeilings
        p.environment = env
        try p.run()
        TestReap.wait(p, limit: TestReap.runLimit)
        guard p.terminationStatus == 0 else { throw Failed(description: "\(tool) \(args.joined(separator: " ")) exited \(p.terminationStatus)") }
    }
}

/// A bounded wait for a child `Process` a test started (fix-check after the SVC-9 review: a bare `waitUntilExit` hung a run
/// past its timeout with no output). It waits for the child's exit as an event (its `terminationHandler`, chained after any
/// the test set; Foundation delivers it off the run loop), at most `limit` of awake time (`DispatchTime`), then SIGKILLs the
/// pid and waits `killGrace` more. A child still there after that is recorded as an issue against the calling test, and the
/// wait returns. True when the child ended within `limit` on its own.
///
/// However it ends, it then turns the calling thread's run loop (`letGo`). A child that ended before any termination handler was
/// set (one whose output was read to its end first, mostly) is handed by Foundation to the run loop of the thread that started
/// it, and one that never turns keeps the `Process` and its `Pipe`s for as long as the thread lives; the cooperative pool's
/// threads live on. `waitUntilExit` turns it, but has no limit and can wait forever after an `await` (`OutsideChild`); this
/// turns it only once the wait is over, and never waits there. Without it a full run gathered descriptors by the thousand, and
/// past `OPEN_MAX` (10240) every `Process.run()` fails with EBADF ("Bad file descriptor"). Call it on the thread that started
/// the child (no `await` between): from another one the child is waited for, but not let go.
enum TestReap {
    /// A child the test has already told to stop (terminate, interrupt, a signal, its stdin closed).
    static let reapLimit: Duration = .seconds(10)
    /// A command the test runs to its end: far past any honest run, short of the run's own `timeout 900`.
    static let runLimit: Duration = .seconds(600)
    static let killGrace: Duration = .seconds(3)

    @discardableResult
    static func wait(_ process: Process, limit: Duration = reapLimit, fileID: String = #fileID, filePath: String = #filePath,
                     line: Int = #line, column: Int = #column) -> Bool {
        defer { letGo() }
        let ended = DispatchSemaphore(value: 0)
        let previous = process.terminationHandler
        process.terminationHandler = { p in
            previous?(p)
            ended.signal()
        }
        if !process.isRunning { return true }
        if ended.wait(timeout: .now() + seconds(limit)) == .success { return true }
        let pid = process.processIdentifier
        kill(pid, SIGKILL)
        if ended.wait(timeout: .now() + seconds(killGrace)) == .success || !process.isRunning { return false }
        Issue.record("child pid \(pid) (\(process.executableURL?.lastPathComponent ?? "?")) did not exit within \(limit) nor after SIGKILL",
                     sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
        return false
    }

    /// Runs what is ready on this thread's run loop, without waiting (bounded: a source that is always ready cannot hold it).
    private static func letGo() {
        for _ in 0..<100 where CFRunLoopRunInMode(.defaultMode, 0, true) != .handledSource { return }
    }

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
