import Testing
import Foundation
@testable import BrahmaSafety

/// `/` followed by a combining mark (`/\u{301}`) is one Swift Character, so a path split on Character keeps `../\u{301}y`
/// and `link/\u{301}y` as single names: a `.`/`..` check passes them and `openat` or `lstat` then resolves them through `..` or
/// the link. Every path split in the kernel is on the UTF-8 byte `/` (`PathBytes`), and a name directly under a root that
/// starts with a combining mark is inside it.
@Suite(.scratch) struct PathBytesTests {
    /// `top/ws` (the root), `ws/link -> outside`, and a file `\u{301}y` beside the root and in `outside`.
    struct Tree {
        let top: URL, ws: URL, outside: URL
        init() throws {
            let fm = FileManager.default
            top = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
            outside = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
            ws = top.appending(path: "ws", directoryHint: .isDirectory)
            try fm.createDirectory(at: ws, withIntermediateDirectories: true)
            try Data("PARENT".utf8).write(to: top.appending(path: "\u{301}y"))
            try Data("LINKED".utf8).write(to: outside.appending(path: "\u{301}y"))
            try fm.createSymbolicLink(at: ws.appending(path: "link"), withDestinationURL: outside)
        }
        func under(_ rest: String) -> String { ws.path + "/" + rest }
    }

    @Test func componentsSplitOnTheByte() {
        #expect("../\u{301}y".split(separator: "/").count == 1)   // the bug this type exists for
        #expect(PathBytes.components("../\u{301}y") == ["..", "\u{301}y"])
        #expect(PathBytes.components("/a//b/") == ["a", "b"])
        #expect(PathBytes.components("/a//b/", omittingEmpty: false) == ["", "a", "", "b", ""])
        #expect(PathBytes.components("a/b/c", maxSplits: 1) == ["a", "b/c"])
        #expect(PathBytes.components("x/\u{301}y"[...]) == ["x", "\u{301}y"])
        #expect(PathBytes.byteComponents("link/\u{301}y") == [Array("link".utf8), Array("\u{301}y".utf8)])
        #expect(PathBytes.components(of: "/r/\u{301}d/f", under: "/r") == ["\u{301}d", "f"])
        #expect(PathBytes.components(of: "/r", under: "/r") == [])
        #expect(PathBytes.components(of: "/rx/f", under: "/r") == nil)
        #expect(PathBytes.components(of: "/r/\u{301}d", under: "/") == ["r", "\u{301}d"])
        #expect(PathBytes.hasDotPart("/a/../\u{301}y") && PathBytes.hasDotPart("./\u{301}y") && !PathBytes.hasDotPart("/a/..b/.c"))
        #expect(PathBytes.isInside("/r/\u{301}d", "/r") && PathBytes.isInside("/r", "/r") && !PathBytes.isInside("/rx", "/r"))
        for bad in ["", ".", "..", "a/b", "../\u{301}y", "a\0b"] { #expect(!PathBytes.isValidName(bad), "\(bad.debugDescription)") }
        #expect(PathBytes.isValidName("\u{301}y") && PathBytes.isValidName("..x"))
    }

    /// `Place.verify`: a directory named with a leading combining mark directly under the root is a place; a `..` part behind
    /// one is refused as a `.`/`..` part before anything is opened.
    @Test func placeSplitsOnBytes() throws {
        let t = try Tree()
        try FileManager.default.createDirectory(at: t.ws.appending(path: "\u{301}d"), withIntermediateDirectories: true)
        let place = try Place.verify(URL(fileURLWithPath: t.under("\u{301}d")), kind: .directory, under: t.ws)
        #expect(place.resolvedPath == t.under("\u{301}d"))
        #expect(throws: SandboxError.self) { try Place.verify(URL(fileURLWithPath: t.under("../\u{301}z")), kind: .directory, under: t.ws) }
        #expect(throws: SandboxError.self) { try Place.verify(URL(fileURLWithPath: t.under("../\u{301}y")), kind: .file, under: t.ws) }
    }

    /// `Reach.canonical`: `sub/../\u{301}y` is refused for its `..` part (not let through as one name the parent resolution
    /// folds), and `\u{301}y` directly in the workspace is inside it.
    @Test func reachSplitsOnBytes() throws {
        let t = try Tree()
        try FileManager.default.createDirectory(at: t.ws.appending(path: "sub"), withIntermediateDirectories: true)
        let ws = try Place.verify(t.ws, kind: .directory, under: t.top)
        guard case .deny(let why) = Reach.canonical(t.under("sub/../\u{301}y"), in: ws) else { Issue.record("a .. part was let through"); return }
        #expect(why.contains(". or .."), "\(why)")
        guard case .allow(let spelled, _) = Reach.canonical(t.under("\u{301}y"), in: ws) else { Issue.record("a name under the workspace was refused"); return }
        #expect(spelled == t.under("\u{301}y"))
    }

    /// `SandboxPath`: the link and the `..` behind a combining mark are found, and resolution folds a `..` it can see.
    @Test func sandboxPathSplitsOnBytes() throws {
        let t = try Tree()
        #expect(SandboxPath.linkedComponent(t.under("link/\u{301}y"), under: t.ws.path) == t.under("link"))
        #expect(SandboxPath.linkedComponent(t.under("../\u{301}y"), under: t.ws.path) == t.under(".."))
        #expect(SandboxPath.resolve(t.under("nope/../\u{301}q")) == t.under("\u{301}q"))
        #expect(SandboxPath.isInside(t.under("\u{301}q"), t.ws.path))
        #expect(!SandboxPath.isPinnedDirectory(t.under("link/\u{301}y")))
    }
}
