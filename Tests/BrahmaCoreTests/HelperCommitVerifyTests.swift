import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan S combine (final review minor): `verifyCommit` judges the helper's commit again from its objects: a link target
/// that leaves the checkout, a gitlink with no nested repository behind it, an oversized blob are refused in the engine
/// whatever the helper said.
@Suite(.scratch) struct HelperCommitVerifyTests {
    static let message = "brahma: test"

    /// A commit on `main` made as the engine would make it, with `build` run in the fixture first; (tip, commit, tree).
    static func commit(_ f: GitFixture, _ build: () throws -> Void) throws -> (String, String, String) {
        let tip = try f.git(["rev-parse", "HEAD"])
        try build()
        try f.git(["add", "-A"])
        try f.git(["-c", "user.name=Brahma", "-c", "user.email=engine@brahma.local", "commit", "-q", "--no-verify", "-m", message])
        return (tip, try f.git(["rev-parse", "HEAD"]), try f.git(["rev-parse", "HEAD^{tree}"]))
    }

    static func verify(_ f: GitFixture, _ c: (String, String, String), caps: EngineCommitCaps = EngineCommitCaps()) throws {
        var ws = f.ws
        ws.commitCaps = caps
        let git = GitCommand(gitDir: f.root.appending(path: ".git"), workTree: f.root, commonDir: nil)
        try ws.verifyCommit(git, c.1, parent: c.0, tree: c.2, message: message, dir: f.root, roots: [f.root.path])
    }

    static func fixture() throws -> GitFixture {
        let f = try GitFixture(files: ["a.txt": "a\n"], ensure: false)
        try f.git(["init", "-q", "-b", "main"])
        try f.git(["add", "-A"])
        try f.git(["-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-q", "-m", "base"])
        return f
    }

    @Test func plainFilesAndAnInsideLinkPass() throws {
        let f = try Self.fixture()
        let c = try Self.commit(f) {
            try f.write("b.txt", "b\n")
            try FileManager.default.createSymbolicLink(atPath: f.root.appending(path: "rel").path, withDestinationPath: "a.txt")
            try FileManager.default.createSymbolicLink(atPath: f.root.appending(path: "abs").path, withDestinationPath: f.root.appending(path: "a.txt").path)
        }
        try Self.verify(f, c)
    }

    @Test func linkOutOfTheCheckoutRefused() throws {
        for target in ["../../etc/passwd", "/etc/passwd", "x/../../y"] {
            let f = try Self.fixture()
            let c = try Self.commit(f) {
                try FileManager.default.createSymbolicLink(atPath: f.root.appending(path: "evil").path, withDestinationPath: target)
            }
            #expect(throws: GitError.self, "\(target)") { try Self.verify(f, c) }
        }
    }

    @Test func gitlinkWithoutANestedRepositoryRefused() throws {
        let f = try Self.fixture()
        let tip = try f.git(["rev-parse", "HEAD"])
        try f.git(["update-index", "--add", "--cacheinfo", "160000,\(tip),sub"])
        try f.git(["-c", "user.name=Brahma", "-c", "user.email=engine@brahma.local", "commit", "-q", "--no-verify", "-m", Self.message])
        let c = (tip, try f.git(["rev-parse", "HEAD"]), try f.git(["rev-parse", "HEAD^{tree}"]))
        #expect(throws: GitError.self) { try Self.verify(f, c) }
    }

    @Test func oversizedBlobRefused() throws {
        let f = try Self.fixture()
        let c = try Self.commit(f) { try f.write("big.txt", String(repeating: "x", count: 4096)) }
        var caps = EngineCommitCaps()
        caps.op.maxChangedBytes = 1024
        #expect(throws: GitError.self) { try Self.verify(f, c, caps: caps) }
        try Self.verify(f, c)
    }
}
