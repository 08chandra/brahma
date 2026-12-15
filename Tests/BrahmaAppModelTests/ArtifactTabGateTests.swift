import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G4 (H4, spec §6.6.2): the ARTIFACTS tab renders only what the `AR-<n>` ref renders (the bytes through
/// `Store.gatedBytes`, into a per-open confined copy); its text bodies are gated again at render; no workspace URL reaches it.
@MainActor @Suite(.scratch) struct ArtifactTabGateTests {
    static let value = "abcdef" + "123456"

    /// An artifact of `files` (relative path → bytes) under `.brahma/artifacts/<number>-a`, as 4a stores one.
    @discardableResult
    static func put(_ w: WorkWorld, number: Int, kind: ArtifactKind, entry: String, files: [String: Data]) throws -> Artifact {
        let ws = URL(fileURLWithPath: w.company.workspacePath, isDirectory: true)
        let folder = ".brahma/artifacts/\(number)-a"
        for (rel, data) in files {
            let url = ws.appending(path: "\(folder)/\(rel)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let a = Artifact(id: "ar\(number)", companyId: w.company.id, number: number, title: "A\(number)", kind: kind, storedPath: folder,
                         entryFile: entry, sourcePath: "x", publishedById: w.eng.id, itemId: nil, bytes: Int64(files[entry]?.count ?? 0),
                         createdAt: Date())
        try w.store.writer.write { db in try a.insert(db) }
        return a
    }

    /// The `AR-<n>` ref's own render, as the OPENED tab makes it.
    static func refBody(_ w: WorkWorld, _ a: Artifact) async throws -> RefBody {
        let ctx = try await w.model.renderContext(companyId: w.company.id, scratchPrefix: "test-ref")
        let resolved = try w.store.resolveRef(WorkRef(kind: .artifact, id: String(a.number)), for: .owner, companyId: w.company.id)
        return try await RefBodies.body(for: resolved, store: w.store, companyId: w.company.id, context: ctx, via: nil)
    }

    static func file(_ c: RefContent) -> FileBody? {
        if case .file(let fb, _) = c { return fb }
        return nil
    }

    static func unavailable(_ c: RefContent) -> String? {
        if case .unavailable(let t) = c { return t }
        return nil
    }

    /// The tab's body and the ref's agree: the same copy bytes (every staged file), or the same content, or the same refusal.
    static func expectSame(_ w: WorkWorld, _ a: Artifact, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let tab = await w.model.artifactBody(a)
        let ref = try await Self.refBody(w, a)
        if let t = Self.file(tab.content), let r = Self.file(ref.content) {
            #expect(t.mode == r.mode && t.kind == r.kind, sourceLocation: sourceLocation)
            #expect(try Data(contentsOf: t.url) == Data(contentsOf: r.url), sourceLocation: sourceLocation)
            #expect(t.url.path.dropFirst(t.root.path.count) == r.url.path.dropFirst(r.root.path.count), sourceLocation: sourceLocation)
        } else {
            #expect(tab.content == ref.content, sourceLocation: sourceLocation)
        }
    }

    @Test func tabMatchesRef() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let txt = try Self.put(w, number: 1, kind: .text, entry: "notes.txt", files: ["notes.txt": Data("one\ntwo\n".utf8)])
        let csv = try Self.put(w, number: 2, kind: .table, entry: "parts.csv", files: ["parts.csv": Data("a,b\n1,2\n".utf8)])
        let md = try Self.put(w, number: 3, kind: .markdown, entry: "README.md", files: ["README.md": Data("# Hi\n".utf8)])
        let html = try Self.put(w, number: 4, kind: .html, entry: "index.html",
                                files: ["index.html": Data("<script src=\"js/app.js\"></script>".utf8), "js/app.js": Data("let x = 1\n".utf8)])
        w.model.refArchives = { _, _, _ in FlaggedPDFReader() }
        let pdf = try Self.put(w, number: 5, kind: .pdf, entry: "spec.pdf", files: ["spec.pdf": Data("%PDF-1.4 the original".utf8)])
        await w.refresh()
        for a in [txt, csv, md, html, pdf] { try await Self.expectSame(w, a) }

        // The text artifact is the ref's code lines; the web artifact's sibling is staged beside the entry in the copy.
        if case .code = await w.model.artifactBody(txt).content {} else { Issue.record("a .txt artifact is code lines") }
        let web = try #require(Self.file(await w.model.artifactBody(html).content))
        #expect(web.mode == .web && web.url.lastPathComponent == "index.html")
        #expect(try String(contentsOf: web.root.appending(path: "js/app.js"), encoding: .utf8) == "let x = 1\n")

        // An unvouched PDF the helper can't verify: refused, the gate's words, in both.
        let refused = try #require(Self.unavailable(await w.model.artifactBody(pdf).content))
        #expect(refused != RefBodies.unavailableText)
        // The owner vouches for it: both show the flattened copy, never the original bytes.
        let sha = SHA256.hex(Data("%PDF-1.4 the original".utf8))
        _ = try w.store.vouchFile(companyId: w.company.id, fileId: Store.canonicalHash(pdf.ref), sha256: sha, now: Date(), owner: try #require(w.model.owner))
        w.model.artifactBodyMemo = nil
        try await Self.expectSame(w, pdf)
        let flat = try #require(Self.file(await w.model.artifactBody(pdf).content))
        let bytes = try Data(contentsOf: flat.url)
        #expect(bytes.starts(with: FlaggedPDFReader.copyMark) && bytes != Data("%PDF-1.4 the original".utf8))
    }

    @Test func envArtifactHoldingAValueIsWithheld() async throws {
        let w = try await WorkWorld.make()
        try w.store.setSecret(companyId: w.company.id, name: "KEY_1", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let env = try Self.put(w, number: 1, kind: .text, entry: "prod.env", files: ["prod.env": Data("HOST=x\nKEY=\(Self.value)\n".utf8)])
        let body = await w.model.artifactBody(env)
        #expect(Self.unavailable(body.content) != nil, "refused, never its lines")
        #expect(!"\(body)".contains(Self.value))
    }

    @Test func csvValueStoredLaterIsWithheld() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let csv = try Self.put(w, number: 1, kind: .table, entry: "keys.csv", files: ["keys.csv": Data("name,key\nprod,\(Self.value)\n".utf8)])
        let before = await w.model.artifactBody(csv)
        let copy = try #require(Self.file(before.content))
        #expect(try String(contentsOf: copy.url, encoding: .utf8).contains(Self.value), "not a value yet")
        let keyBefore = w.model.artifactBodyKey(csv)

        try w.store.setSecret(companyId: w.company.id, name: "KEY_1", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        // The gate changed, so the memo key did: the tab renders again and the gate refuses it.
        #expect(w.model.artifactBodyKey(csv) != keyBefore)
        let after = await w.model.artifactBody(csv)
        #expect(Self.unavailable(after.content) != nil)
        // The old copy is removed with the old body; a view still holding it re-gates its text at render against the current
        // gate (`FileBodyView`), which holds it.
        #expect(!FileManager.default.fileExists(atPath: copy.url.path))
        #expect(StreamGate.holds("name,key\nprod,\(Self.value)\n", gate: w.model.displayGate(for: w.company.id)))
    }

    @Test func webArtifactWithAValueInASubresourceIsRefused() async throws {
        let w = try await WorkWorld.make()
        try w.store.setSecret(companyId: w.company.id, name: "KEY_1", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let html = try Self.put(w, number: 1, kind: .html, entry: "index.html",
                                files: ["index.html": Data("<script src=\"app.js\"></script>".utf8), "app.js": Data("const k = '\(Self.value)'\n".utf8)])
        let body = await w.model.artifactBody(html)
        #expect(Self.file(body.content) == nil && Self.unavailable(body.content) != nil)
        // Nothing of it is left in the render scratch.
        let left = FileManager.default.enumerator(at: w.model.renderScratch, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(!left.contains { (try? String(contentsOf: $0, encoding: .utf8))?.contains(Self.value) == true })
    }

    @Test func noWorkspaceURLReachesTheView() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let html = try Self.put(w, number: 1, kind: .html, entry: "index.html", files: ["index.html": Data("<h1>hi</h1>".utf8), "a.css": Data("p{}".utf8)])
        let csv = try Self.put(w, number: 2, kind: .table, entry: "t.csv", files: ["t.csv": Data("a\n1\n".utf8)])
        let md = try Self.put(w, number: 3, kind: .markdown, entry: "r.md", files: ["r.md": Data("# r\n".utf8)])
        await w.refresh()
        for a in [html, csv, md] {
            let fb = try #require(Self.file(await w.model.artifactBody(a).content))
            #expect(fb.url.path.hasPrefix(w.model.renderScratch.path) && fb.root.path.hasPrefix(w.model.renderScratch.path))
            #expect(!fb.url.path.hasPrefix(w.company.workspacePath) && !fb.root.path.hasPrefix(w.company.workspacePath))
        }
        // The snapshot carries no body of its own (the tab's body is only `artifactBody`).
        #expect(!"\(w.model.snapshot.preview)".contains("fileBodies"))
    }

    @Test func unscannablePdfRefusesWithGateMessage() async throws {
        let w = try await WorkWorld.make()
        w.model.refArchives = { _, _, _ in UnavailableArchiveReader() }
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let pdf = try Self.put(w, number: 1, kind: .pdf, entry: "a.pdf", files: ["a.pdf": Data("%PDF-1.4 x".utf8)])
        let text = try #require(Self.unavailable(await w.model.artifactBody(pdf).content))
        #expect(text != RefBodies.unavailableText, "the gate's words, not the generic text")
        #expect(text == Self.unavailable(try await Self.refBody(w, pdf).content))
    }

    // MARK: G fix round 1 (S3)

    /// A body rendered before a value was stored is no longer the one to draw: the view compares the whole key (the gate's
    /// token included) and shows progress until the new render lands.
    @Test func bodyRenderedBeforeAValueIsStoredIsNotCurrent() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let csv = try Self.put(w, number: 1, kind: .table, entry: "keys.csv", files: ["keys.csv": Data("name,key\nprod,\(Self.value)\n".utf8)])
        let key = w.model.artifactBodyKey(csv)
        _ = await w.model.artifactBody(csv)
        #expect(w.model.artifactBodyIsCurrent(key, for: csv))
        try w.store.setSecret(companyId: w.company.id, name: "KEY_1", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        #expect(!w.model.artifactBodyIsCurrent(key, for: csv), "the stale body is not drawn")
        var other = csv
        other.id = "other"
        #expect(!w.model.artifactBodyIsCurrent(w.model.artifactBodyKey(csv), for: other))
    }

    /// G fix round 1 (minor): the memo is keyed by the entry's SHA-256 read now, not its size: an entry rewritten with the same
    /// size renders again.
    @Test func memoFollowsTheEntryDigest() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let csv = try Self.put(w, number: 1, kind: .table, entry: "parts.csv", files: ["parts.csv": Data("a,b\n1,2\n".utf8)])
        let first = try #require(Self.file(await w.model.artifactBody(csv).content))
        #expect(try String(contentsOf: first.url, encoding: .utf8) == "a,b\n1,2\n")
        let ws = URL(fileURLWithPath: w.company.workspacePath, isDirectory: true)
        try Data("a,b\n3,4\n".utf8).write(to: ws.appending(path: ".brahma/artifacts/1-a/parts.csv"))
        let second = try #require(Self.file(await w.model.artifactBody(csv).content))
        #expect(try String(contentsOf: second.url, encoding: .utf8) == "a,b\n3,4\n")
    }
}
