import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan S S15 ruling S15-R2: the hard-link race on every engine read of a path an agent can write or link into. An agent
/// hard-links an owner file (`secret`, outside its reach) under a name the engine reads, the engine opens it, and the agent
/// removes its own link before the engine's `fstat`: the descriptor then shows one link, and only re-checking that the name
/// is still the file's only link refuses it. Path-opening sites are raced (a thread cycles the name through "own file",
/// "nothing", "link to the secret", "nothing"); descriptor-taking sites are driven deterministically.
@Suite(.scratch, .serialized) struct SoleLinkRaceTests {
    static let secret = Data("OWNER-SECRET-BYTES".utf8)
    static let own = Data("agent-own-bytes".utf8)
    static let rounds = 3000

    /// A secret outside the agent's place and the place itself.
    struct Fixture {
        let base: URL, secretFile: URL, place: URL
        init() throws {
            base = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path))
            secretFile = base.appending(path: "owner/secret.txt")
            place = base.appending(path: "place")
            try FileManager.default.createDirectory(at: secretFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try SoleLinkRaceTests.secret.write(to: secretFile)
        }
    }

    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isSet: Bool { lock.withLock { stopped } }
        func set() { lock.withLock { stopped = true } }
    }

    /// What `rounds` reads gave while a racer ran: how many gave the secret's bytes, and how many were refused for a link
    /// or a swap (S15-R2 round 2: a refusal count above zero shows the racer's link was in place while reads ran, so a
    /// zero `leaked` is not vacuous).
    struct Tally { var leaked = 0, refused = 0 }

    /// A refusal's text names a link, a move or a swap; a missing name ("cannot open", ENOENT) does not count.
    static func isRefusal(_ error: Error) -> Bool {
        "\(error)".range(of: "link|moved|swap", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Runs `read` `rounds` times while `step` runs over and over on another thread.
    static func race(step: @escaping @Sendable () -> Void, read: () throws -> Data?) -> Tally {
        let stop = Stop()
        let racer = Thread { while !stop.isSet { step() } }
        racer.start()
        defer { stop.set(); while !racer.isFinished { usleep(500) } }
        var tally = Tally()
        // A starved racer (a loaded machine) may not land a link in `rounds` reads: keep reading, up to ten times as many,
        // until one is refused, so `refused > 0` measures the race, not the scheduler.
        var round = 0
        while round < rounds || (tally.refused == 0 && round < rounds * 10) {
            round += 1
            do {
                if try read().map({ $0.range(of: Self.secret) != nil }) == true { tally.leaked += 1 }
            } catch {
                if isRefusal(error) { tally.refused += 1 }
            }
        }
        return tally
    }

    /// Runs `read` while a racer cycles `name` through the agent's own file, nothing, a hard link to the secret, and nothing.
    static func race(secret: URL, name: URL, read: () throws -> Data?) -> Tally {
        let path = name.path, temp = name.path + ".own", secretPath = secret.path
        return race(step: {
            let fd = open(temp, O_CREAT | O_TRUNC | O_WRONLY, 0o600)
            if fd >= 0 {
                own.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
                close(fd)
                rename(temp, path)
            }
            unlink(path)
            link(secretPath, path)
            unlink(path)
        }, read: read)
    }

    /// S15-R2 round 2: runs `read` while a racer swaps the directory `dir` (holding the agent's own file) for a symbolic link
    /// to `ownerDir` (holding the secret under the same name) and back: a read that walks the path, not descriptors, follows
    /// the link on the way and its last-component checks all pass.
    static func race(swapping dir: URL, for ownerDir: URL, read: () throws -> Data?) -> Tally {
        let path = dir.path, aside = dir.path + ".real", target = ownerDir.path
        return race(step: {
            rename(path, aside)
            symlink(target, path)
            unlink(path)
            rename(aside, path)
        }, read: read)
    }

    /// The agent's own `name` in `dir`, and the owner's secret under the same name in its own directory.
    static func swapFixture(_ f: Fixture, dir: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try own.write(to: dir.appending(path: name))
        let ownerDir = f.base.appending(path: "owner-dir")
        try FileManager.default.createDirectory(at: ownerDir, withIntermediateDirectories: true)
        try secret.write(to: ownerDir.appending(path: name))
        return ownerDir
    }

    static func bytes(of fd: Int32) -> Data {
        var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Foundation.read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    @Test func homeFilesCopySourceRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let dir = try HomeFiles.root(f.place)
        let t = Self.race(secret: f.secretFile, name: f.place.appending(path: "data.sqlite")) {
            let fd = try HomeFiles.openRead(dir, "data.sqlite", copySource: true)
            defer { close(fd) }
            return Self.bytes(of: fd)
        }
        #expect(t.leaked == 0, "the owner's bytes were read \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    @Test func resourceMirrorHashRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let dir = try EngineFiles.openWalked(workspace: f.place, "")
        let secretHash = SHA256.hex(digest: { var h = SHA256.Hasher(); Self.secret.withUnsafeBytes { h.update($0) }; return h.finalize() }())
        let t = Self.race(secret: f.secretFile, name: f.place.appending(path: "mirror.pdf")) {
            guard let read = try MirrorFile.hash(dir: dir, name: "mirror.pdf", shown: "mirror.pdf", limit: 1 << 20),
                  read.sha256 == secretHash else { return nil }
            return Self.secret
        }
        #expect(t.leaked == 0, "the owner's bytes were hashed \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    @Test func transcriptReadRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let name = f.place.appending(path: "session.jsonl")
        let t = Self.race(secret: f.secretFile, name: name) {
            try TranscriptCapture.read(under: f.place, "session.jsonl", from: 0, upTo: Int64(Self.secret.count))
        }
        #expect(t.leaked == 0, "the owner's bytes were captured \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    @Test func transcriptReadRefusesAnIntermediateDirectorySwap() throws {
        let f = try Fixture()
        let project = f.place.appending(path: "project")
        let ownerDir = try Self.swapFixture(f, dir: project, name: "session.jsonl")
        let t = Self.race(swapping: project, for: ownerDir) {
            try TranscriptCapture.read(under: f.place, "project/session.jsonl", from: 0, upTo: Int64(Self.secret.count))
        }
        #expect(t.leaked == 0, "the owner's bytes were captured \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    @Test func extensionValidatorRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let name = f.place.appending(path: "SKILL.md")
        let t = Self.race(secret: f.secretFile, name: name) {
            let fd = try ExtensionValidator.openOwnRegular(PackageRoot(f.place), "SKILL.md")
            defer { close(fd) }
            return Self.bytes(of: fd)
        }
        #expect(t.leaked == 0, "the owner's bytes were opened \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    /// `ext lint --fix` opens for writing (O_RDWR): through a swapped directory it would rewrite the owner's file.
    @Test func extensionValidatorRefusesAnIntermediateDirectorySwap() throws {
        let f = try Fixture()
        let skills = f.place.appending(path: "skills")
        let ownerDir = try Self.swapFixture(f, dir: skills, name: "SKILL.md")
        let t = Self.race(swapping: skills, for: ownerDir) {
            let fd = try ExtensionValidator.openOwnRegular(PackageRoot(f.place), "skills/SKILL.md")
            defer { close(fd) }
            return Self.bytes(of: fd)
        }
        #expect(t.leaked == 0, "the owner's file was opened for writing \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    @Test func extensionImportRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let name = f.place.appending(path: "notes.md")
        var round = 0
        let t = Self.race(secret: f.secretFile, name: name) {
            round += 1
            let dest = f.base.appending(path: "import-\(round)")
            defer { try? FileManager.default.removeItem(at: dest) }
            _ = try ExtensionImporter.copyTree(from: f.place, to: dest)
            return try? Data(contentsOf: dest.appending(path: "notes.md"))
        }
        #expect(t.leaked == 0, "the owner's bytes were imported \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    /// S15-R2 round 2 (MUST): the package walk lists paths first, then reads them; a directory on the way swapped for a link
    /// to an owner directory meanwhile must not be followed (every part opened by descriptor with `O_NOFOLLOW`).
    @Test func extensionImportRefusesAnIntermediateDirectorySwap() throws {
        let f = try Fixture()
        let package = f.place.appending(path: "package")
        let sub = package.appending(path: "sub")
        let ownerDir = try Self.swapFixture(f, dir: sub, name: "notes.md")
        var round = 0
        let t = Self.race(swapping: sub, for: ownerDir) {
            round += 1
            let dest = f.base.appending(path: "import-\(round)")
            defer { try? FileManager.default.removeItem(at: dest) }
            _ = try ExtensionImporter.copyTree(from: package, to: dest)
            return try? Data(contentsOf: dest.appending(path: "sub/notes.md"))
        }
        #expect(t.leaked == 0, "the owner's bytes were imported \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    /// S15-R2 round 3 (MUST 1): the package ROOT swapped for a link to an owner directory after the walk. Every read is
    /// anchored to the root descriptor the walk opened (once, `O_NOFOLLOW`), never to the root re-resolved per file.
    @Test func extensionImportRefusesARootSwap() throws {
        let f = try Fixture()
        let package = f.place.appending(path: "package")
        let ownerDir = try Self.swapFixture(f, dir: package, name: "notes.md")
        var round = 0
        let t = Self.race(swapping: package, for: ownerDir) {
            round += 1
            let dest = f.base.appending(path: "import-\(round)")
            defer { try? FileManager.default.removeItem(at: dest) }
            _ = try ExtensionImporter.copyTree(from: package, to: dest)
            return try? Data(contentsOf: dest.appending(path: "notes.md"))
        }
        #expect(t.leaked == 0, "the owner's bytes were imported \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    /// S15-R2 round 3 (MUST 2): `ext lint --lock` in place never writes through a link planted at `ext.lock.json`, neither
    /// one there before it starts nor one planted after its link check (raced).
    @Test func lockWriteNeverFollowsALinkAtTheLockName() throws {
        let f = try Fixture()
        let plugin = try PluginFixture(under: f.place)
        let lock = plugin.root.appending(path: ExtensionLock.path)
        #expect(symlink(f.secretFile.path, lock.path) == 0)
        _ = try? ExtensionValidator.writeLock(root: plugin.root)
        #expect(try Data(contentsOf: f.secretFile) == Self.secret, "the owner's file was overwritten through the link")
        #expect(unlink(lock.path) == 0)
        let lockPath = lock.path, secretPath = f.secretFile.path
        let t = Self.race(step: { symlink(secretPath, lockPath); unlink(lockPath) }) {
            try ExtensionValidator.writeLock(root: plugin.root)
            return nil
        }
        #expect(try Data(contentsOf: f.secretFile) == Self.secret, "the owner's file was overwritten through the link")
        #expect(t.refused > 0, "the racer's link was never in place during a write")
    }

    /// S15-R2 round 3 (MUST 2): an owner file hard-linked into the package never has its hash land in the lock.
    @Test func lockNeverHashesAHardLinkedOwnerFile() throws {
        let f = try Fixture()
        let plugin = try PluginFixture(under: f.place)
        #expect(link(f.secretFile.path, plugin.root.appending(path: "skills/demo/notes.md").path) == 0)
        let secretHash = SHA256.hex(Self.secret)
        #expect(throws: (any Error).self) { try ExtensionLock.entries(root: plugin.root) }
        _ = try? ExtensionValidator.writeLock(root: plugin.root)
        let lock = (try? Data(contentsOf: plugin.root.appending(path: ExtensionLock.path))) ?? Data()
        #expect(lock.range(of: Data(secretHash.utf8)) == nil, "the owner file's hash landed in the lock")
    }

    /// S15-R2 round 4: the skill directory's names come from the walk (through the root descriptor), never from a listing by
    /// path: with a link above the root repointed after the root was opened, the path names another tree (whose skill has no
    /// SKILL.md) while the walk still sees the opened one.
    @Test func skillNamesComeFromTheWalk() throws {
        let f = try Fixture()
        let first = try PluginFixture(under: f.place.appending(path: "real1"))
        let second = try PluginFixture(under: f.place.appending(path: "real2"))
        try FileManager.default.removeItem(at: second.root.appending(path: "skills/demo/SKILL.md"))
        let current = f.place.appending(path: "current")
        #expect(symlink(first.root.deletingLastPathComponent().path, current.path) == 0)
        let package = try PackageRoot(current.appending(path: "demo"))
        #expect(unlink(current.path) == 0)
        #expect(symlink(second.root.deletingLastPathComponent().path, current.path) == 0)
        let r = ExtensionValidator.validate(package: package)
        #expect(!r.issues.contains { $0.message.contains("needs a SKILL.md") }, "\(r.issues)")
    }

    /// Ruling S15-R5: an owner-given folder is opened by a descriptor walk from `/`, `O_NOFOLLOW | O_DIRECTORY` on every
    /// part; only macOS's fixed system links (`/var`, `/tmp`, `/etc`) are taken (their `/private` prefix put in first).
    /// Any other link anywhere in the path refuses, naming it: no workspace list, alias or containment check is involved.
    static func refusesAsALink(_ body: () throws -> Void, component: String) -> Bool {
        do { try body(); return false } catch {
            return "\(error)".contains("the path goes through a link (\(component)); give the real path")
        }
    }

    /// The reviewer's shape: an owner alias (`side` → `ws/real`) in, an agent's link (`ws/real/exts` → outside) out.
    @Test func ownerPathThroughAnAliasAndAnAgentLinkIsRefused() throws {
        let f = try Fixture()
        let ws = f.place.appending(path: "ws")
        try FileManager.default.createDirectory(at: ws.appending(path: "real"), withIntermediateDirectories: true)
        let outside = f.base.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside.appending(path: "pkg"), withIntermediateDirectories: true)
        #expect(symlink(outside.path, ws.appending(path: "real/exts").path) == 0)
        #expect(symlink(ws.appending(path: "real").path, f.place.appending(path: "side").path) == 0)
        #expect(Self.refusesAsALink({ _ = try EngineFiles.openRealPath(f.place.appending(path: "side/exts/pkg")) }, component: "side"))
        #expect(Self.refusesAsALink({ _ = try EngineFiles.openRealPath(ws.appending(path: "real/exts/pkg")) }, component: "exts"))
        #expect(Self.refusesAsALink({ _ = try PackageRoot(ownerPath: ws.appending(path: "real/exts/pkg")) }, component: "exts"))
    }

    /// No store or workspace list is consulted (the reviewer's unreadable-store shape cannot fail open): the agent's link is
    /// refused by the walk alone.
    @Test func ownerPathNeedsNoWorkspaceList() throws {
        let f = try Fixture()
        let lab = f.place.appending(path: "lab")
        try FileManager.default.createDirectory(at: lab, withIntermediateDirectories: true)
        let outside = f.base.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(symlink(outside.path, lab.appending(path: "plugin").path) == 0)
        #expect(Self.refusesAsALink({ _ = try PackageRoot(ownerPath: lab.appending(path: "plugin")) }, component: "plugin"))
    }

    /// An owner alias anywhere in the path refuses, with the message.
    @Test func ownerAliasAnywhereIsRefused() throws {
        let f = try Fixture()
        try FileManager.default.createDirectory(at: f.place.appending(path: "real/a/pkg"), withIntermediateDirectories: true)
        #expect(symlink(f.place.appending(path: "real").path, f.place.appending(path: "alias").path) == 0)
        #expect(symlink(f.place.appending(path: "real/a").path, f.place.appending(path: "real/mid").path) == 0)
        #expect(Self.refusesAsALink({ _ = try EngineFiles.openRealPath(f.place.appending(path: "alias/a/pkg")) }, component: "alias"))
        #expect(Self.refusesAsALink({ _ = try EngineFiles.openRealPath(f.place.appending(path: "real/mid/pkg")) }, component: "mid"))
        #expect(Self.refusesAsALink({ _ = try EngineFiles.openRealPath(f.place.appending(path: "alias")) }, component: "alias"))
        _ = try EngineFiles.openRealPath(f.place.appending(path: "real/a/pkg"))
    }

    /// Final fix wave (2): the walk's refusal carries its kind, and "goes through a link" is chosen by that kind, never by
    /// matching the English: a plain file named like the message on the way is not a link.
    @Test func linkRefusalIsChosenByKind() throws {
        let f = try Fixture()
        try Self.own.write(to: f.place.appending(path: "symbolic link"))
        do {
            _ = try EngineFiles.openRealPath(f.place.appending(path: "symbolic link/pkg"))
            Issue.record("a file on the way opened")
        } catch let error as UnsafeEngineFile {
            #expect(error.kind != .link, "\(error)")
            #expect(!error.problem.contains("goes through a link"), "\(error)")
        }
        try FileManager.default.createDirectory(at: f.place.appending(path: "real"), withIntermediateDirectories: true)
        #expect(symlink(f.place.appending(path: "real").path, f.place.appending(path: "alias").path) == 0)
        do {
            _ = try EngineFiles.openRealPath(f.place.appending(path: "alias"))
            Issue.record("a link on the way opened")
        } catch let error as UnsafeEngineFile {
            #expect(error.kind == .link, "\(error)")
        }
    }

    /// `/tmp` and `/var` (macOS's fixed links to `/private/...`) work.
    @Test func systemLinksAreTaken() throws {
        let f = try Fixture()
        let real = f.place.path
        if real.hasPrefix("/private/var/") {
            _ = try EngineFiles.openRealPath(URL(fileURLWithPath: String(real.dropFirst("/private".count))))
        }
        // Spelled through `/tmp` itself (the system link under test), so the scratch dir sits directly under it; made by the
        // scratch helper (scoped and removed when the case ends).
        let tmp = try Scratch.dir(under: URL(fileURLWithPath: "/tmp", isDirectory: true))
        try FileManager.default.createDirectory(at: tmp.appending(path: "pkg"), withIntermediateDirectories: true)
        let opened = try EngineFiles.openRealPath(tmp.appending(path: "pkg"))
        #expect(opened.real.hasSuffix("/pkg"))
        _ = try PackageRoot(ownerPath: tmp.appending(path: "pkg"))
    }

    /// A link inside the package is refused, as before (the walk).
    @Test func linkInsideTheOwnerPackageIsRefused() throws {
        let f = try Fixture()
        let package = f.place.appending(path: "package")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        #expect(symlink(f.base.appending(path: "owner").path, package.appending(path: "sub").path) == 0)
        let root = try PackageRoot(ownerPath: package)
        let kinds = try root.files(includeDirectories: true).map(\.kind)
        #expect(kinds == [.link])
        #expect(throws: ExtensionError.self) { try ExtensionImporter.copyTree(from: root, to: f.base.appending(path: "dest")) }
    }

    /// S15-R2 round 4: a replaced file gets exactly the mode asked for (the temp file is `fchmod`ed, not left to the umask).
    @Test func replacedFileGetsItsExactMode() throws {
        let f = try Fixture()
        let top = try EngineFiles.openAnchored(f.place)
        try EngineFiles.replaceFile(in: top, relative: "x.txt", data: Self.own, mode: 0o666)
        var st = stat()
        #expect(lstat(f.place.appending(path: "x.txt").path, &st) == 0)
        #expect(st.st_mode & 0o777 == 0o666)
    }

    /// The package walk itself lists by descriptor: a directory that is a link when it is walked into is refused, never
    /// listed through (the owner directory's names never reach the result).
    @Test func packageWalkNeverListsThroughALink() throws {
        let f = try Fixture()
        let package = f.place.appending(path: "package")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Self.own.write(to: package.appending(path: "a.md"))
        let ownerDir = f.base.appending(path: "owner-dir")
        try FileManager.default.createDirectory(at: ownerDir, withIntermediateDirectories: true)
        try Self.secret.write(to: ownerDir.appending(path: "owner-only-name.txt"))
        let files = try PackageWalk.files(root: package, includeDirectories: true)
        #expect(files.map(\.relative) == ["a.md"])
    }

    /// S15-R2 round 2: an ask's document is read by the engine and its hash shown to approvers; agents name it. A hard link
    /// to an owner file is refused, and so is a directory on the way swapped for a link after the path was resolved.
    @Test func askDocumentRefusesAHardLinkedOwnerFile() throws {
        let f = try Fixture()
        #expect(link(f.secretFile.path, f.place.appending(path: "doc.md").path) == 0)
        #expect(throws: WorkError.self) { try Store.readDocument("doc.md", workspace: f.place.path) }
        try Self.own.write(to: f.place.appending(path: "own.md"))
        #expect(try Store.readDocument("own.md", workspace: f.place.path).path == "own.md", "control: an own file reads")
    }

    @Test func askDocumentRefusesAnIntermediateDirectorySwap() throws {
        let f = try Fixture()
        let docs = f.place.appending(path: "docs")
        let ownerDir = try Self.swapFixture(f, dir: docs, name: "doc.md")
        let secretHash = StableHash.fnv1a64(Self.secret)
        let t = Self.race(swapping: docs, for: ownerDir) {
            try Store.readDocument("docs/doc.md", workspace: f.place.path).hash == secretHash ? Self.secret : nil
        }
        #expect(t.leaked == 0, "the owner's bytes were hashed \(t.leaked) times")
        #expect(t.refused > 0, "the racer's link was never in place during a read")
    }

    /// S15 review: a name moved away (or replaced) after the open is its own kind, not "another link".
    @Test func renameDuringOpenIsChangedDuringOpen() throws {
        let f = try Fixture()
        let parent = open(f.place.path, O_RDONLY | O_DIRECTORY)
        defer { close(parent) }
        try Self.own.write(to: f.place.appending(path: "a.txt"))
        let fd = openat(parent, "a.txt", O_RDONLY | O_NOFOLLOW)
        defer { close(fd) }
        var st = stat()
        #expect(fstat(fd, &st) == 0)
        #expect(EngineFiles.copyIssue(st, openedAt: parent, name: "a.txt") == nil)
        #expect(renameat(parent, "a.txt", parent, "b.txt") == 0)
        #expect(EngineFiles.copyIssue(st, openedAt: parent, name: "a.txt")?.kind == .changedDuringOpen)
        try Self.own.write(to: f.place.appending(path: "a.txt"))
        #expect(EngineFiles.copyIssue(st, openedAt: parent, name: "a.txt")?.kind == .changedDuringOpen, "another file now")
        #expect(unlinkat(parent, "a.txt", 0) == 0)
        #expect(symlinkat("b.txt", parent, "a.txt") == 0)
        #expect(EngineFiles.copyIssue(st, openedAt: parent, name: "a.txt")?.kind == .changedDuringOpen, "a link to the same file")
        #expect(link(f.place.appending(path: "b.txt").path, f.place.appending(path: "c.txt").path) == 0)
        #expect(fstat(fd, &st) == 0)
        #expect(EngineFiles.copyIssue(st, openedAt: parent, name: "b.txt")?.kind == .multiplyLinked)
    }

    /// The artifact copy takes the opened descriptor: the race is driven exactly (link, open, unlink, then the copy). A
    /// control copies an own file the same way, so the refusal is the re-check's, not a content check's.
    @Test func artifactCopyRefusesARelinkedOwnerFile() throws {
        let f = try Fixture()
        let parent = open(f.place.path, O_RDONLY | O_DIRECTORY)
        defer { close(parent) }
        func copy(_ name: String, into dir: URL) throws {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = open(dir.path, O_RDONLY | O_DIRECTORY)
            defer { close(dst) }
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW)
            defer { close(fd) }
            if (try? Data(contentsOf: f.place.appending(path: name))) == nil || name.hasPrefix("raced") {
                // The race: the agent's link is gone before the engine's look at the descriptor.
                unlinkat(parent, name, 0)
            }
            var st = stat()
            try #require(fstat(fd, &st) == 0 && st.st_nlink == 1)
            if name.hasSuffix(".md") {
                _ = try Store.copyArtifactFile(fd: fd, st: st, name: name, parentFd: parent, into: dst, hooks: ArtifactPublishHooks())
            } else {
                var budget = Store.ArtifactBudget()
                _ = try Store.copyMember(file: fd, st: st, name: name, parentFd: parent, into: dst, budget: &budget, hooks: ArtifactPublishHooks())
            }
        }
        for name in ["notes.md", "font.woff2"] {
            try Self.own.write(to: f.place.appending(path: name))
            try copy(name, into: f.base.appending(path: "ok-\(name)"))                       // control: an own file copies
            #expect(link(f.secretFile.path, f.place.appending(path: "raced-\(name)").path) == 0)
            #expect(throws: WorkError.self, "\(name)") { try copy("raced-\(name)", into: f.base.appending(path: "raced-\(name)")) }
        }
    }
}
