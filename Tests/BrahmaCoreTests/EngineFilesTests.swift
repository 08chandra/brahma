import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// The removal probe is process-wide, so these run one at a time; each probe only acts on its own temporary directory.
@Suite(.scratch, .serialized) struct EngineFilesTests {
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A probe that runs `body` once, the first time an entry called `name` under `inside` is about to be removed.
    private func probeOnce(inside: URL, name: String, _ body: @escaping (_ parent: String) -> Void) -> () -> Bool {
        let fired = Flag()
        // The kernel's path (`/private/var/…`), which is what the probe is given.
        let prefix = realpath(inside.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? inside.path
        EngineFiles.removalProbe = { parent, entry in
            guard entry == name, parent.hasPrefix(prefix), !fired.value else { return }
            fired.value = true
            body(parent)
        }
        return { fired.value }
    }

    @Test func removalNeverFollowsAParentSwappedForALink() throws {
        defer { EngineFiles.removalProbe = nil }
        let fm = FileManager.default
        let ws = try tempDir(), outside = try tempDir()
        try EngineFiles.directory(workspace: ws, ".brahma/checks/K/rev1/s")
        #expect(try EngineFiles.create(Data("x".utf8), workspace: ws, dir: ".brahma/checks/K/rev1/s", name: "a.sh"))
        try fm.createDirectory(at: outside.appending(path: "rev1/s"), withIntermediateDirectories: true)
        let keep = outside.appending(path: "rev1/s/keep.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)
        // Right before the removal, `.brahma/checks/K` is moved away and a link to the outside directory takes its place.
        let parent = ws.appending(path: ".brahma/checks/K"), moved = ws.appending(path: ".brahma/checks/K-moved")
        let fired = probeOnce(inside: ws, name: "rev1") { _ in
            try? fm.moveItem(at: parent, to: moved)
            try? fm.createSymbolicLink(at: parent, withDestinationURL: outside)
        }
        try EngineFiles.remove(workspace: ws, dir: ".brahma/checks/K", name: "rev1")
        #expect(fired(), "the probe ran")
        #expect(exists(keep), "the removal followed the link to the outside directory")
        #expect(!exists(moved.appending(path: "rev1")), "the directory that was checked is the one removed")
    }

    @Test func removalNeverFollowsASubdirectorySwappedForALink() throws {
        defer { EngineFiles.removalProbe = nil }
        let fm = FileManager.default
        let ws = try tempDir(), outside = try tempDir()
        let tree = ".brahma/x/tree"
        try EngineFiles.directory(workspace: ws, "\(tree)/sub/deeper")
        #expect(try EngineFiles.create(Data("1".utf8), workspace: ws, dir: tree, name: "g.txt"))
        #expect(try EngineFiles.create(Data("2".utf8), workspace: ws, dir: "\(tree)/sub", name: "f.txt"))
        #expect(try EngineFiles.create(Data("3".utf8), workspace: ws, dir: "\(tree)/sub/deeper", name: "h.txt"))
        let keep = outside.appending(path: "keep.txt"), deeper = outside.appending(path: "deeper/h.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: deeper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "keep".write(to: deeper, atomically: true, encoding: .utf8)
        // Mid-removal, the subdirectory is swapped for a link to the outside directory.
        let fired = probeOnce(inside: ws, name: "sub") { parent in
            let sub = URL(fileURLWithPath: parent).appending(path: "sub")
            try? fm.removeItem(at: sub)
            try? fm.createSymbolicLink(at: sub, withDestinationURL: outside)
        }
        try EngineFiles.remove(workspace: ws, dir: ".brahma/x", name: "tree")
        #expect(fired(), "the probe ran")
        #expect(exists(keep) && exists(deeper), "the removal followed the link to the outside directory")
        #expect(!exists(ws.appending(path: tree)))
        #expect(try fm.contentsOfDirectory(atPath: ws.appending(path: ".brahma/x").path).isEmpty, "nothing was left behind")
    }

    @Test func removalTakesLinksAndFilesAndLeavesTheirTargets() throws {
        let fm = FileManager.default
        let ws = try tempDir(), outside = try tempDir()
        let keep = outside.appending(path: "keep.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)
        let dir = try EngineFiles.directory(workspace: ws, ".brahma/y/tree/inner")
        try fm.createSymbolicLink(at: dir.appending(path: "out"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: dir.appending(path: "file"), withDestinationURL: keep)
        try fm.createSymbolicLink(at: ws.appending(path: ".brahma/y/link"), withDestinationURL: outside)
        try EngineFiles.remove(workspace: ws, dir: ".brahma/y", name: "tree")
        try EngineFiles.remove(workspace: ws, dir: ".brahma/y", name: "link")
        try EngineFiles.remove(workspace: ws, dir: ".brahma/y", name: "missing")
        #expect(try fm.contentsOfDirectory(atPath: ws.appending(path: ".brahma/y").path).isEmpty)
        #expect(exists(keep))
        // A link on the way to the directory refuses the removal outright.
        try fm.createDirectory(at: outside.appending(path: "victim"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: ws.appending(path: ".brahma/z"), withDestinationURL: outside)
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.remove(workspace: ws, dir: ".brahma/z", name: "victim") }
        #expect(exists(outside.appending(path: "victim")))
    }

    @Test func snapshotReadsNeverGoThroughALinkedParent() throws {
        let fm = FileManager.default
        let ws = try tempDir(), elsewhere = try tempDir()
        let rel = ".brahma/checks/K/rev1"
        let manifest = try CheckScripts.write(contents: ["s/a.sh": Data("echo ok\n".utf8)], workspace: ws, dir: rel)
        let dir = ws.appending(path: rel)
        #expect(CheckScripts.hashes(files: ["s/a.sh"], in: dir, root: ws) == ["s/a.sh": manifest["s/a.sh"]!])
        // The same bytes behind a linked `.brahma/checks` do not count: the read refuses the link on the way.
        let checks = ws.appending(path: ".brahma/checks")
        try fm.moveItem(at: checks, to: elsewhere.appending(path: "checks"))
        try fm.createSymbolicLink(at: checks, withDestinationURL: elsewhere.appending(path: "checks"))
        let linked = CheckScripts.hashes(files: ["s/a.sh"], in: dir, root: ws)
        #expect(linked.keys.sorted() == ["s/a.sh"] && linked["s/a.sh"]! == nil)
        // A workspace that is itself behind a link (the owner's choice) is still read.
        let alias = try tempDir().appending(path: "alias")
        try fm.removeItem(at: checks)
        try fm.moveItem(at: elsewhere.appending(path: "checks"), to: checks)
        try fm.createSymbolicLink(at: alias, withDestinationURL: ws)
        #expect(CheckScripts.hashes(files: ["s/a.sh"], in: alias.appending(path: rel), root: alias) == ["s/a.sh": manifest["s/a.sh"]!])
        // A path outside the root is never read.
        #expect(EngineFiles.readNoFollow(dir.appending(path: "s/a.sh"), under: elsewhere) == nil)
    }

    /// S7: every read whose bytes the engine may hand to a writer returns only a regular file with a single link that this
    /// user owns. A name hard-linked to a file outside the workspace (an owner secret) is refused by `read`, `readNoFollow`
    /// and `entry`; a notes append then replaces the name with a fresh file, never copying the secret, which keeps its bytes.
    @Test func readsRefuseMultiplyLinkedAndForeignFiles() throws {
        let fm = FileManager.default
        let ws = try tempDir(), outside = try tempDir()
        let secret = outside.appending(path: "secret")
        try "SECRET-BYTES\n".write(to: secret, atomically: true, encoding: .utf8)
        try EngineFiles.directory(workspace: ws, ".brahma/notes")
        let named = ws.appending(path: ".brahma/notes/team.md")
        try fm.linkItem(at: secret, to: named)
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.read(workspace: ws, dir: ".brahma/notes", name: "team.md") }
        #expect(EngineFiles.readNoFollow(named, under: ws) == nil)
        guard case .unsafe = try EngineFiles.entry(workspace: ws, dir: ".brahma/notes", name: "team.md") else {
            Issue.record("a hard link reads as a plain file"); return
        }
        let found = try NotesFile.append(workspace: ws, team: "team", heading: "h", lines: ["l"])
        #expect(found?.problem.contains("hard link") == true)
        #expect(!(try String(contentsOf: named, encoding: .utf8)).contains("SECRET"))
        #expect(try String(contentsOf: secret, encoding: .utf8) == "SECRET-BYTES\n")
        var st = stat()
        #expect(lstat(secret.path, &st) == 0 && st.st_nlink == 1)
        // The rule itself (a file of another user cannot be made without privileges, so it is checked on a status).
        var mine = stat()
        mine.st_mode = S_IFREG | 0o644; mine.st_nlink = 1; mine.st_uid = getuid()
        #expect(EngineFiles.copyProblem(mine) == nil)
        var foreign = mine; foreign.st_uid = getuid() &+ 1
        #expect(EngineFiles.copyProblem(foreign)?.contains("owned by") == true)
        var linked = mine; linked.st_nlink = 2
        #expect(EngineFiles.copyProblem(linked)?.contains("hard link") == true)
        var fifo = mine; fifo.st_mode = S_IFIFO | 0o644
        #expect(EngineFiles.copyProblem(fifo)?.contains("not a regular file") == true)
    }

    /// A combining mark after `/` makes `/\u{301}` one Character, so a split on Character keeps `../\u{301}y` and
    /// `link/\u{301}y` as single names that `openat` then resolves through `..` or the link. `readNoFollow` splits the UTF-8
    /// bytes and checks each part, as remove and move do.
    @Test func readNoFollowSplitsOnBytesNotCharacters() throws {
        let fm = FileManager.default
        let top = try tempDir(), outside = try tempDir()
        let ws = top.appending(path: "ws")
        try fm.createDirectory(at: ws, withIntermediateDirectories: true)
        try Data("PARENT-SECRET".utf8).write(to: top.appending(path: "\u{301}y"))
        try Data("LINKED-SECRET".utf8).write(to: outside.appending(path: "\u{301}y"))
        try fm.createSymbolicLink(at: ws.appending(path: "link"), withDestinationURL: outside)
        let dotdot = URL(fileURLWithPath: ws.path + "/../\u{301}y"), linked = URL(fileURLWithPath: ws.path + "/link/\u{301}y")
        #expect(EngineFiles.readNoFollow(dotdot, under: ws) == nil)
        #expect(EngineFiles.readNoFollow(linked, under: ws) == nil)
        // Remove and move refuse the same two paths and leave both files.
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.removeNoFollow(dotdot, under: ws) }
        if case .blocked = try EngineFiles.removeNoFollow(linked, under: ws) {} else { Issue.record("a link on the way was not refused") }
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.moveNoFollow(dotdot, under: ws, toDirectory: ".trash", name: "a") }
        if case .blocked = try EngineFiles.moveNoFollow(linked, under: ws, toDirectory: ".trash", name: "b") {} else {
            Issue.record("a link on the way was not refused")
        }
        #expect(fm.fileExists(atPath: top.appending(path: "\u{301}y").path) && fm.fileExists(atPath: outside.appending(path: "\u{301}y").path))
        // A plain decomposed name under the root still reads.
        try fm.createDirectory(at: ws.appending(path: "d"), withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: ws.appending(path: "d/\u{301}y"))
        #expect(EngineFiles.readNoFollow(URL(fileURLWithPath: ws.path + "/d/\u{301}y"), under: ws) == Data("ok".utf8))
        #expect(try EngineFiles.removeNoFollow(URL(fileURLWithPath: ws.path + "/d/\u{301}y"), under: ws) == .removed)
        // `openDirectory` (the engine's create walk) refuses `../\u{301}x` and makes nothing beside the root.
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.directory(workspace: ws, "../\u{301}x") }
        #expect(!fm.fileExists(atPath: top.appending(path: "\u{301}x").path))
    }

    /// `checkInside` compares the kernel's path with the root as UTF-8 bytes: a directory whose name starts with a combining
    /// mark, directly under the root, is inside it (a Character `hasPrefix` saw `/\u{301}` as no `/` and refused it).
    @Test func aCombiningMarkNameDirectlyUnderTheRootIsInside() throws {
        let fm = FileManager.default
        let ws = try tempDir().appending(path: "ws")
        try fm.createDirectory(at: ws.appending(path: "\u{301}d"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: ws.appending(path: "\u{301}d/f"))
        try Data("b".utf8).write(to: ws.appending(path: "\u{301}d/g"))
        #expect(try EngineFiles.removeNoFollow(URL(fileURLWithPath: ws.path + "/\u{301}d/f"), under: ws) == .removed)
        #expect(try EngineFiles.moveNoFollow(URL(fileURLWithPath: ws.path + "/\u{301}d/g"), under: ws, toDirectory: ".trash", name: "g") == .removed)
        #expect(!fm.fileExists(atPath: ws.appending(path: "\u{301}d/f").path) && !fm.fileExists(atPath: ws.appending(path: "\u{301}d/g").path))
    }

    /// Safety audit (S15-R6 final): a removal or move reaches only what lies strictly below its root, compared by text before
    /// anything is opened: never the root itself (however spelled), never its parent, a sibling sharing its prefix, or
    /// anything when the root is `/`.
    @Test func removalsReachOnlyStrictlyBelowTheirRoot() throws {
        let fm = FileManager.default
        let top = try tempDir()
        let ws = top.appending(path: "ws"), sibling = top.appending(path: "ws2")
        for dir in [ws.appending(path: "x"), sibling] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data("keep".utf8).write(to: sibling.appending(path: "f"))
        let refused = [ws.path, ws.path + "/", ws.path + "/.", ws.path + "/x/..", ws.path + "/x/../..", top.path,
                       sibling.path + "/f", ws.path + "2/f", ws.path + "/../ws2/f", "/"]
        for spelling in refused {
            let url = URL(fileURLWithPath: spelling)
            #expect(throws: UnsafeEngineFile.self, "\(spelling)") { try EngineFiles.removeNoFollow(url, under: ws) }
            #expect(throws: UnsafeEngineFile.self, "\(spelling)") { try EngineFiles.moveNoFollow(url, under: ws, toDirectory: ".trash", name: "n") }
            #expect(EngineFiles.readNoFollow(url, under: ws) == nil)
        }
        // A root of `/` has nothing under it.
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.removeNoFollow(sibling.appending(path: "f"), under: URL(fileURLWithPath: "/")) }
        // The relative form refuses an empty path, `.` and `..`.
        for relative in ["", "/", ".", "..", "x/..", "x/../.."] {
            #expect(throws: UnsafeEngineFile.self, "\(relative)") { try EngineFiles.removeNoFollow(relative: Array(relative.utf8), under: ws) }
        }
        #expect(fm.fileExists(atPath: ws.appending(path: "x").path) && fm.fileExists(atPath: sibling.appending(path: "f").path))
        #expect(try EngineFiles.removeNoFollow(ws.appending(path: "x"), under: ws) == .removed)
        #expect(fm.fileExists(atPath: ws.path) && fm.fileExists(atPath: sibling.appending(path: "f").path))
    }

    /// `readNoFollow` opens the same base as remove and move (`root.path` resolved), not the root's text with `..` folded:
    /// for a root spelled `<b>/link/..` with the link to `<a>/inner`, all three act in `<a>`.
    @Test func readNoFollowResolvesTheSameBaseAsRemoval() throws {
        let fm = FileManager.default
        let a = try tempDir(), b = try tempDir()
        try fm.createDirectory(at: a.appending(path: "inner"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: b.appending(path: "link"), withDestinationURL: a.appending(path: "inner"))
        try Data("A".utf8).write(to: a.appending(path: "f"))
        try Data("B".utf8).write(to: b.appending(path: "f"))
        let root = URL(fileURLWithPath: b.path + "/link/..")
        #expect(EngineFiles.readNoFollow(URL(fileURLWithPath: root.path + "/f"), under: root) == Data("A".utf8))
        #expect(try EngineFiles.removeNoFollow(URL(fileURLWithPath: root.path + "/f"), under: root) == .removed)
        #expect(!fm.fileExists(atPath: a.appending(path: "f").path) && fm.fileExists(atPath: b.appending(path: "f").path))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
