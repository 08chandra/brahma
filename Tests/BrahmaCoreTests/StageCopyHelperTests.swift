import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S11: artifact publishing and the preview's OpenAPI copy go through the helper's `stageCopy`; the engine never
/// opens the agent's file for its bytes, and it re-checks the helper's quiescent copy before anything is recorded.
@Suite(.scratch) struct StageCopyHelperTests {
    typealias Rig = ArtifactTests.Rig

    /// The rig's store with a helper whose transport is `configure`d (the in-process op code, a forged reply, a recorder).
    static func useTransport(_ r: Rig, _ configure: (inout InProcessHelperTransport) -> Void) {
        var transport = WorktreeTestHelper.transport(workspaces: { [r.company.id: r.ws] })
        configure(&transport)
        r.store.useHelper(WorktreeTestHelper.client(transport))
    }

    /// `response` (a `stageCopy` reply) with its listing and result rewritten.
    static func rewrite(_ response: Data, files: ([HelperOutFile]) -> [HelperOutFile] = { $0 },
                        result: (StageCopyResult) -> StageCopyResult = { $0 }) -> Data {
        guard let decoded = try? JSONDecoder().decode(HelperResponse<StageCopyResult>.self, from: response),
              case .ok(let r) = decoded.result else { return response }
        let forged = HelperResponse(result: .ok(result(r)), files: files(decoded.files))
        return (try? JSONEncoder().encode(forged)) ?? response
    }

    @Test func publishGoesThroughStageCopy() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        try r.write("<h1>x</h1>", "mock.html", in: wt)
        let ops = CanaryBox<[HelperOp]>([])
        Self.useTransport(r) { $0.onCall = { op in ops.value.append(op) } }
        let a = try r.publish(.agent(r.designer.id), "mock.html", base: wt)
        #expect(ops.value == [.stageCopy])
        #expect(try String(contentsOf: a.entryURL(workspace: r.ws), encoding: .utf8) == "<h1>x</h1>")
    }

    /// A listed SHA-256 that is not the bytes in `out/`: refused by the engine's re-check, nothing published.
    @Test func forgedManifestRejectedByEngineRecheck() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        try r.write("<h1>x</h1>", "mock.html", in: wt)
        Self.useTransport(r) { t in
            t.forge = { op, response, _ in
                guard op == .stageCopy else { return response }
                return Self.rewrite(response, files: { $0.map { HelperOutFile(name: $0.name, size: $0.size, sha256: String(repeating: "0", count: 64)) } })
            }
        }
        #expect(r.refusal(.agent(r.designer.id), "mock.html", base: wt) == "the artifact could not be stored")
        #expect(try r.count() == 0)
        #expect(r.stored().isEmpty, "\(r.stored())")
    }

    /// The helper claiming another kind, or bytes in `out/` that are not what a file's extension says (HTML as a .png, with a
    /// listing that matches them): the engine's own sniff refuses.
    @Test func forgedKindRejected() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        try r.write("<h1>x</h1>", "mock.html", in: wt)
        Self.useTransport(r) { t in
            t.forge = { op, response, _ in
                op == .stageCopy ? Self.rewrite(response, result: { StageCopyResult(kind: "image", entry: $0.entry, hints: $0.hints) }) : response
            }
        }
        #expect(r.refusal(.agent(r.designer.id), "mock.html", base: wt) == "the file's content doesn't match .html")
        // A site whose picture the helper swapped for HTML (and listed truthfully).
        let png = try Data(contentsOf: try #require(Bundle.module.url(forResource: "sample", withExtension: "png", subdirectory: "Fixtures/artifacts")))
        try r.write("<h1>site</h1>", "site/index.html", in: wt)
        try r.write(png, "site/pic.png", in: wt)
        let html = Data("<script>alert(1)</script>".utf8)
        Self.useTransport(r) { t in
            t.forge = { op, response, callDir in
                guard op == .stageCopy else { return response }
                let pic = callDir.appending(path: "out/pic.png")
                try? FileManager.default.removeItem(at: pic)
                try? html.write(to: pic)
                return Self.rewrite(response, files: { files in
                    files.map { $0.name == "pic.png" ? HelperOutFile(name: "pic.png", size: html.count, sha256: SHA256.hex(html)) : $0 }
                })
            }
        }
        #expect(r.refusal(.agent(r.designer.id), "site", base: wt) == "the file's content doesn't match .png")
        #expect(try r.count() == 0)
        #expect(r.stored().isEmpty, "\(r.stored())")
    }

    /// `out/<name>` replaced by `bytes` (created in `out/`, sub-folders made), listed truthfully (size and SHA-256).
    static func swapOut(_ callDir: URL, _ name: String, _ bytes: Data, response: Data, entry: String? = nil) -> Data {
        let file = callDir.appending(path: "out/" + name)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        try? bytes.write(to: file)
        let listed = HelperOutFile(name: name, size: bytes.count, sha256: SHA256.hex(bytes))
        return rewrite(response, files: { files in files.filter { $0.name != name } + [listed] },
                       result: { r in StageCopyResult(kind: r.kind, entry: entry ?? r.entry, hints: r.hints) })
    }

    /// Fix round 1 (MUST): a lying helper that copies a zip bomb as the .docx (listed truthfully, every hint fine) is
    /// refused by the engine's own central-directory check of the staged copy; nothing is published.
    @Test func forgedZipBombRejectedByEngineRatio() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        let docx = try Data(contentsOf: try #require(Bundle.module.url(forResource: "sample", withExtension: "docx", subdirectory: "Fixtures/artifacts")))
        try r.write(docx, "report.docx", in: wt)
        let bomb = ZipFixture.make([.init(name: "word/document.xml", data: Data(repeating: 65, count: 10_000), claimedUncompressed: 50_000_000)])
        Self.useTransport(r) { t in
            t.forge = { op, response, callDir in
                op == .stageCopy ? Self.swapOut(callDir, "report.docx", bomb, response: response) : response
            }
        }
        #expect(r.refusal(.agent(r.designer.id), "report.docx", base: wt) == ArtifactMessages.archive)
        #expect(try r.count() == 0)
        #expect(r.stored().isEmpty, "\(r.stored())")
    }

    /// Fix round 1: the entry is compared byte for byte (Swift's `==` would take a canonically equivalent NFD spelling),
    /// and the recorded entry is the engine's own.
    @Test func forgedNFDEntryRejected() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        let nfc = "caf\u{E9}.html", nfd = "cafe\u{301}.html"
        #expect(nfc == nfd && Array(nfc.utf8) != Array(nfd.utf8))
        try r.write("<h1>x</h1>", nfc, in: wt)
        Self.useTransport(r) { t in
            t.forge = { op, response, _ in
                guard op == .stageCopy else { return response }
                return Self.rewrite(response, files: { $0.map { HelperOutFile(name: nfd, size: $0.size, sha256: $0.sha256) } },
                                    result: { StageCopyResult(kind: $0.kind, entry: nfd, hints: $0.hints) })
            }
        }
        #expect(r.refusal(.agent(r.designer.id), nfc, base: wt) == "the file's content doesn't match .html")
        #expect(try r.count() == 0)
    }

    /// Fix round 1: a folder copy holding a `.git` entry (any case: APFS folds it) is refused by the engine, which the
    /// helper should have left out.
    @Test func forgedGitEntryRejected() throws {
        for name in [".git/config", ".GIT/config", "sub/.Git/HEAD"] {
            let r = try Rig()
            let (_, wt) = try r.lease(r.designer)
            try r.write("<h1>site</h1>", "site/index.html", in: wt)
            Self.useTransport(r) { t in
                t.forge = { op, response, callDir in
                    op == .stageCopy ? Self.swapOut(callDir, name, Data("x".utf8), response: response) : response
                }
            }
            #expect(r.refusal(.agent(r.designer.id), "site", base: wt) == "the artifact could not be stored", "\(name)")
            #expect(try r.count() == 0)
        }
    }

    /// Fix round 1: a .gltf over 20 MB in the copy is refused by the engine (4a's text), whatever the helper listed.
    @Test func forgedLargeGLTFRejected() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        try r.write(#"{"asset":{"version":"2.0"}}"#, "model/chair.gltf", in: wt)
        let big = Data(#"{"asset":{"version":"2.0"},"x":""#.utf8) + Data(repeating: UInt8(ascii: " "), count: StageCopyOp.maxGLTFJSONBytes)
            + Data(#""}"#.utf8)
        Self.useTransport(r) { t in
            t.forge = { op, response, callDir in
                op == .stageCopy ? Self.swapOut(callDir, "chair.gltf", big, response: response) : response
            }
        }
        #expect(r.refusal(.agent(r.designer.id), "model/chair.gltf", base: wt) == ArtifactMessages.largeGLTF)
        #expect(try r.count() == 0)
    }

    /// Fix round 1: the op leaves `.git` out in any case (APFS is case-insensitive: `.GIT` is the same folder).
    @Test func opSkipsGitInAnyCase() throws {
        let root = try tempDir().resolvedForSandbox
        let site = root.appending(path: "site", directoryHint: .isDirectory)
        for dir in [".GIT", "sub/.Git"] { try FileManager.default.createDirectory(at: site.appending(path: dir), withIntermediateDirectories: true) }
        try Data("<h1>x</h1>".utf8).write(to: site.appending(path: "index.html"))
        try Data("ref".utf8).write(to: site.appending(path: ".GIT/HEAD"))
        try Data("ref".utf8).write(to: site.appending(path: "sub/.Git/HEAD"))
        try Data("a".utf8).write(to: site.appending(path: "sub/a.txt"))
        let dir = try tempDir().resolvedForSandbox
        try FileManager.default.createDirectory(at: dir.appending(path: "out"), withIntermediateDirectories: true)
        let (result, files) = StageCopyOp.run(StageCopyArgs(source: site.path, mode: .folder, ext: "", entry: "index.html", remainingQuota: 1 << 30),
                                              callDir: dir.path)
        guard case .ok = result else { Issue.record("\(result)"); return }
        #expect(files.map(\.name).sorted() == ["index.html", "sub/a.txt"], "\(files.map(\.name))")
    }

    /// A helper that cannot be used: the publish is refused with its reason, and nothing is left.
    @Test func failingTransportPublishesNothing() throws {
        let r = try Rig()
        let (_, wt) = try r.lease(r.designer)
        try r.write("<h1>x</h1>", "mock.html", in: wt)
        r.store.useHelper(.unavailable("no helper in this test"))
        let refusal = r.refusal(.agent(r.designer.id), "mock.html", base: wt)
        #expect(refusal == "the artifact could not be copied: unavailable (helper: no helper in this test)", "\(refusal)")
        #expect(try r.count() == 0)
        #expect(r.stored().isEmpty, "\(r.stored())")
    }

    /// The OpenAPI copy is read by the helper (one `stageCopy` call, the engine as its subject); a file over 2 MB keeps 4a's
    /// refusal and leaves no copy; a helper that cannot be used refuses too.
    @Test func openapiThroughHelper() async throws {
        let refusal = "openapi_path must be a regular file of at most 2 MB inside the repo"
        let s = try BackendAdapterTests.setup(openapiPath: "openapi.json", http: FakeHTTPProbe([FakeHTTPProbe.ok()]))
        let spec = "{\"openapi\":\"3.0.0\",\"paths\":{}}"
        try Data(spec.utf8).write(to: s.context.run.appending(path: "openapi.json"))
        let ops = CanaryBox<[HelperOp]>([])
        var transport = WorktreeTestHelper.transport(workspaces: { [:] })
        transport.onCall = { op in ops.value.append(op) }
        let helper = WorktreeTestHelper.client(transport)
        #expect(await BackendAdapter.copyOpenAPI(s.context, helper: helper) == nil)
        #expect(ops.value == [.stageCopy])
        #expect(CLIAdapterTests.text(s.context.layout.previewOpenAPI(name: "api")) == spec)
        // Over 2 MB: refused, and the earlier copy is gone.
        try Data(repeating: UInt8(ascii: " "), count: BackendAdapter.openapiMaxBytes + 1).write(to: s.context.run.appending(path: "openapi.json"))
        #expect(await BackendAdapter.copyOpenAPI(s.context, helper: helper) == refusal)
        #expect(!FileManager.default.fileExists(atPath: s.context.layout.previewOpenAPI(name: "api").path))
        // No helper: refused, no copy.
        try Data(spec.utf8).write(to: s.context.run.appending(path: "openapi.json"))
        #expect(await BackendAdapter.copyOpenAPI(s.context, helper: .unavailable("down")) == refusal)
        #expect(!FileManager.default.fileExists(atPath: s.context.layout.previewOpenAPI(name: "api").path))
        #expect(HelperLimits.StageCopy.openapiBytes == BackendAdapter.openapiMaxBytes)
    }

    /// The op itself (in process): a folder's files keep their sub-folders under `out/`, each listed with its size and
    /// SHA-256; a source swapped for a link after the engine resolved it is never followed.
    @Test func opCopiesFolderAndRefusesLinks() throws {
        let root = try tempDir().resolvedForSandbox
        let site = root.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: site.appending(path: "css"), withIntermediateDirectories: true)
        try Data("<h1>x</h1>".utf8).write(to: site.appending(path: "index.html"))
        try Data("body{}".utf8).write(to: site.appending(path: "css/app.css"))
        func call(_ args: StageCopyArgs) throws -> (HelperResult<StageCopyResult>, [HelperOutFile], URL) {
            let dir = try tempDir().resolvedForSandbox
            try FileManager.default.createDirectory(at: dir.appending(path: "out"), withIntermediateDirectories: true)
            let (result, files) = StageCopyOp.run(args, callDir: dir.path)
            return (result, files, dir)
        }
        let (result, files, dir) = try call(StageCopyArgs(source: site.path, mode: .folder, ext: "", entry: "index.html", remainingQuota: 1 << 30))
        guard case .ok(let ok) = result else { Issue.record("\(result)"); return }
        #expect(ok.kind == "html" && ok.entry == "index.html")
        #expect(files.map(\.name).sorted() == ["css/app.css", "index.html"])
        #expect(files.first { $0.name == "css/app.css" }?.sha256 == SHA256.hex(Data("body{}".utf8)))
        #expect(try Data(contentsOf: dir.appending(path: "out/css/app.css")) == Data("body{}".utf8))
        // The folder swapped for a link to elsewhere: not followed.
        let elsewhere = try tempDir().resolvedForSandbox
        try Data("<h1>secret</h1>".utf8).write(to: elsewhere.appending(path: "index.html"))
        let swapped = root.appending(path: "swapped")
        try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: elsewhere)
        let (linked, linkedFiles, _) = try call(StageCopyArgs(source: swapped.path, mode: .folder, ext: "", entry: "index.html", remainingQuota: 1 << 30))
        guard case .refused(let refusal) = linked else { Issue.record("\(linked)"); return }
        #expect(refusal.code == StageCopyOp.notRegular && linkedFiles.isEmpty)
        // A file under a folder link on its way: not followed either.
        let (inner, _, _) = try call(StageCopyArgs(source: swapped.path + "/index.html", mode: .file, ext: "html", entry: "index.html", remainingQuota: 1 << 30))
        guard case .refused(let innerRefusal) = inner else { Issue.record("\(inner)"); return }
        #expect(innerRefusal.code == StageCopyOp.notRegular)
    }
}

/// Plan S Task S11 (live sandbox): the built `brahma-helper` under the real `.helper(.stageCopy)` policy. A source the engine
/// verified, swapped for a link to a file outside the workspace before the helper starts, is refused, and the outside bytes
/// never reach `out/`.
@Suite(.scratch, .serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
       .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
struct StageCopyLiveTests {
    /// The live transport, with `beforeCall` run just before each call starts the helper.
    struct SwappingTransport: HelperTransport {
        let inner: SeatbeltHelperTransport
        let beforeCall: @Sendable () -> Void
        var helperDirectory: URL { inner.helperDirectory }
        func policyBaseline() -> SandboxBaseline { inner.policyBaseline() }
        func available() -> Decision<Void> { inner.available() }
        func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
            beforeCall()
            return try await inner.call(op, args: args, git: git, policy: policy, callDir: callDir, limits: limits)
        }
    }

    @Test func sourceSwappedAfterResolveCannotReadOutside() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home"), ws = scratch.appending(path: "ws"), outside = scratch.appending(path: "outside")
        for dir in [dataHome, ws.appending(path: "site"), outside] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let secret = Data("owner secret bytes".utf8)
        try secret.write(to: outside.appending(path: "secret.html"))
        try Data("<h1>page</h1>".utf8).write(to: ws.appending(path: "page.html"))
        try Data("<h1>site</h1>".utf8).write(to: ws.appending(path: "site/index.html"))
        guard case .allow(let url, let why) = HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome]) else {
            Issue.record("the built brahma-helper did not verify (swift build first)"); return
        }
        _ = why
        let inner = SeatbeltHelperTransport(executable: url, tools: nil, baseline: { SeatbeltRunnerTests.baseline(engineHomes: [dataHome]) }, groups: nil)
        let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)

        // A file swapped for a link to the outside file.
        let page = try Place.verify(ws.appending(path: "page.html"), kind: .file, under: ws)
        let fileClient = HelperClient(transport: SwappingTransport(inner: inner, beforeCall: {
            try? FileManager.default.removeItem(at: ws.appending(path: "page.html"))
            try? FileManager.default.createSymbolicLink(at: ws.appending(path: "page.html"), withDestinationURL: outside.appending(path: "secret.html"))
        }), home: dataHome, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        do {
            let reply: HelperReply<StageCopyResult> = try await fileClient.run(
                .stageCopy, args: StageCopyArgs(source: page.resolvedPath, mode: .file, ext: "html", entry: "page.html", remainingQuota: 1 << 30),
                principals: engine, places: HelperTargets(targets: [page]), network: .none)
            Issue.record("a swapped source was staged: \(reply.files)")
        } catch {
            // Refused: by the policy's own check of the target (a link where a file was verified), or by the helper's
            // no-follow open when the swap lands after the profile was written.
            guard case .refused(let r) = error else { Issue.record("\(error)"); return }
            #expect([StageCopyOp.notRegular, HelperRefusal.policy].contains(r.code), "\(r)")
        }

        // A folder swapped for a link to the outside folder (which holds an index.html).
        try Data("<h1>outside</h1>".utf8).write(to: outside.appending(path: "index.html"))
        let site = try Place.verify(ws.appending(path: "site"), kind: .directory, under: ws)
        let folderClient = HelperClient(transport: SwappingTransport(inner: inner, beforeCall: {
            try? FileManager.default.removeItem(at: ws.appending(path: "site"))
            try? FileManager.default.createSymbolicLink(at: ws.appending(path: "site"), withDestinationURL: outside)
        }), home: dataHome, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        do {
            let reply: HelperReply<StageCopyResult> = try await folderClient.run(
                .stageCopy, args: StageCopyArgs(source: site.resolvedPath, mode: .folder, ext: "", entry: "index.html", remainingQuota: 1 << 30),
                principals: engine, places: HelperTargets(targets: [site]), network: .none)
            Issue.record("a swapped folder was staged: \(reply.files)")
        } catch {
            guard case .refused(let r) = error else { Issue.record("\(error)"); return }
            #expect([StageCopyOp.notRegular, HelperRefusal.policy].contains(r.code), "\(r)")
        }
        // Nothing of the outside is in any call dir left behind.
        let leftovers = FileManager.default.enumerator(at: dataHome, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for file in leftovers where (try? Data(contentsOf: file)) == secret { Issue.record("the outside bytes were copied to \(file.path)") }
    }
}
