import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

/// Safety audit (after the 2026-12-12 repo loss): every delete Plan G added removes only what is strictly below its expected
/// root — never the root itself, a sibling sharing its name as a prefix, a `..` escape, or anything reached through a link.
@MainActor @Suite(.scratch) struct ContainedRemovalTests {
    func layout() throws -> (root: URL, outside: URL) {
        let base = try tempDir()
        let root = base.appending(path: "preview", directoryHint: .isDirectory)
        let outside = base.appending(path: "outside", directoryHint: .isDirectory)
        for d in [root, outside] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("keep".utf8).write(to: outside.appending(path: "keep.txt"))
        return (root, outside)
    }

    @Test func strictlyBelowRefusesTheRootSiblingsEscapesAndLinks() throws {
        let (root, outside) = try layout()
        try FileManager.default.createDirectory(at: root.appending(path: "a"), withIntermediateDirectories: false)
        #expect(ContainedRemoval.isStrictlyBelow(root.appending(path: "a"), root: root))
        #expect(ContainedRemoval.isStrictlyBelow(root.appending(path: "a/b"), root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(root, root: root), "the root itself")
        #expect(!ContainedRemoval.isStrictlyBelow(root.appending(path: "."), root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(root.appending(path: ".."), root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(root.appending(path: "a/../.."), root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(root.appending(path: "a/../../outside"), root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(URL(fileURLWithPath: root.path + "-x"), root: root), "a sibling sharing the prefix")
        #expect(!ContainedRemoval.isStrictlyBelow(outside, root: root))
        #expect(!ContainedRemoval.isStrictlyBelow(URL(fileURLWithPath: "/tmp/x"), root: URL(fileURLWithPath: "/")), "a shallow root")
        #expect(!ContainedRemoval.isStrictlyBelow(URL(fileURLWithPath: "/Users/x/y"), root: URL(fileURLWithPath: "/Users")))
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(!ContainedRemoval.isStrictlyBelow(link.appending(path: "keep.txt"), root: root), "through a link")
        #expect(ContainedRemoval.isStrictlyBelow(link, root: root), "the link itself (removing it removes only the link)")
    }

    @Test func removeTreeRemovesOnlyBelowTheRoot() throws {
        let (root, outside) = try layout()
        let fm = FileManager.default
        let inside = root.appending(path: "open-artifact-1/sub", directoryHint: .isDirectory)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: inside.appending(path: "f"))
        let sibling = URL(fileURLWithPath: root.path + "-x", isDirectory: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)

        #expect(!ContainedRemoval.removeTree(root, below: root))
        #expect(!ContainedRemoval.removeTree(sibling, below: root))
        #expect(!ContainedRemoval.removeTree(root.appending(path: "../outside"), below: root))
        let link = root.appending(path: "link")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(!ContainedRemoval.removeTree(link.appending(path: "keep.txt"), below: root))
        #expect(ContainedRemoval.removeTree(link, below: root), "the link goes, not what it points at")
        #expect(fm.fileExists(atPath: root.path) && fm.fileExists(atPath: sibling.path))
        #expect(fm.fileExists(atPath: outside.appending(path: "keep.txt").path))

        #expect(ContainedRemoval.removeTree(root.appending(path: "open-artifact-1"), below: root))
        #expect(!fm.fileExists(atPath: root.appending(path: "open-artifact-1").path))
        #expect(fm.fileExists(atPath: root.path))
    }

    /// G re-review minor: the removal is a descriptor walk: the root opened `O_NOFOLLOW`, each directory below it opened
    /// relative to its parent's descriptor, every entry unlinked against its directory's descriptor. A link anywhere in the
    /// tree is removed as a link; what it points at stays.
    @Test func removeTreeWalksByDescriptor() throws {
        let (root, outside) = try layout()
        let fm = FileManager.default
        let tree = root.appending(path: "open-tab-1", directoryHint: .isDirectory)
        var deep = tree
        for i in 0..<12 { deep = deep.appending(path: "d\(i)", directoryHint: .isDirectory) }
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: deep.appending(path: "f"))
        try fm.createSymbolicLink(at: deep.appending(path: "out"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: tree.appending(path: "keep"), withDestinationURL: outside.appending(path: "keep.txt"))
        #expect(ContainedRemoval.removeTree(tree, below: root))
        #expect(!fm.fileExists(atPath: tree.path))
        #expect(fm.fileExists(atPath: outside.appending(path: "keep.txt").path))
        #expect(fm.fileExists(atPath: root.path))

        // A root that is itself a link is never walked.
        let linkedRoot = root.appending(path: "linked")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: outside)
        #expect(!ContainedRemoval.removeTree(linkedRoot.appending(path: "keep.txt"), below: linkedRoot))
        #expect(fm.fileExists(atPath: outside.appending(path: "keep.txt").path))

        // The descriptor-level removal: a name is one component (byte check), never `.`/`..`, never with a `/`.
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        #expect(dir >= 0)
        defer { close(dir) }
        for bad in ["", ".", "..", "a/b", "../outside"] { #expect(!ContainedRemoval.removeEntry(bad, in: dir), "\(bad)") }
        try Data("y".utf8).write(to: root.appending(path: "plain"))
        #expect(ContainedRemoval.removeEntry("plain", in: dir))
        #expect(!fm.fileExists(atPath: root.appending(path: "plain").path))
        #expect(ContainedRemoval.removeEntry("linked", in: dir), "the link goes")
        #expect(fm.fileExists(atPath: outside.appending(path: "keep.txt").path), "not what it points at")
    }

    /// The artifact tab's copy is removed only when it is under `renderScratch` (it was a bare `hasPrefix` on the path).
    @Test func renderCopyRemovalStaysInRenderScratch() async throws {
        let w = try await WorkWorld.make()
        let fm = FileManager.default
        let scratch = try w.model.ensureRenderScratch()
        let sibling = URL(fileURLWithPath: scratch.path + "-keep", isDirectory: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        let copy = scratch.appending(path: "open-artifact-x", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)

        w.model.removeRenderCopy(sibling)
        w.model.removeRenderCopy(scratch)
        w.model.removeRenderCopy(scratch.appending(path: "open-artifact-x/../.."))
        #expect(fm.fileExists(atPath: sibling.path) && fm.fileExists(atPath: scratch.path))
        w.model.removeRenderCopy(copy)
        #expect(!fm.fileExists(atPath: copy.path))
        try fm.removeItem(at: sibling)
    }

    /// The copies sweep never follows a linked copies folder: day-old files where the link points stay.
    @Test func copiesSweepIgnoresALinkedFolder() throws {
        let (root, outside) = try layout()
        let old = Date().addingTimeInterval(-(OpenInHandoff.copyLifetime + 3600))
        let kept = outside.appending(path: "keep.txt")
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: kept.path)
        let linked = root.appending(path: "open-in")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        OpenInHandoff.sweep(linked)
        #expect(FileManager.default.fileExists(atPath: kept.path), "the sweep followed a linked folder")

        // A real folder: the day-old copy goes, a fresh one and a subfolder stay.
        let folder = root.appending(path: "copies", directoryHint: .isDirectory)
        try BrahmaPaths.ensurePrivateDirectory(folder)
        let stale = folder.appending(path: "a.png"), fresh = folder.appending(path: "b.png")
        let sub = folder.appending(path: "sub", directoryHint: .isDirectory)
        try Data("a".utf8).write(to: stale); try Data("b".utf8).write(to: fresh)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: sub.path)
        OpenInHandoff.sweep(folder)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path) && FileManager.default.fileExists(atPath: sub.path))
    }

    /// A copy is never written into a linked copies folder either.
    @Test func copyIsNotWrittenThroughALinkedFolder() throws {
        let (root, outside) = try layout()
        let linked = root.appending(path: "open-in")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        let written = OpenInHandoff.writeCopy(Data("x".utf8), originalName: "a.png", ext: "png", into: linked)
        guard case .failure = written else { Issue.record("wrote through a linked folder: \(written)"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep.txt"])
    }
}
