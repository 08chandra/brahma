import Testing
import Foundation
@testable import BrahmaCore

/// Plan S step 0: the workspaces folder and the data home are never a source tree Brahma does not manage (the default
/// `~/Brahma` is the source checkout `~/brahma` on a case-insensitive volume). Refused, named, and never created.
@Suite(.scratch) struct SourceTreeGuardTests {
    private func checkout(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.appending(path: ".git"), withIntermediateDirectories: true)
        return url
    }

    @Test func checkoutAsWorkspacesRootRefused() throws {
        let repo = try checkout(try tempDir().appending(path: "brahma"))
        let why = try #require(SourceTreeGuard.refusal(root: repo, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", managed: []))
        #expect(why.contains(repo.path))
        #expect(why.contains("BRAHMA_WORKSPACES"))
    }

    @Test func worktreeFileCountsAsCheckout() throws {
        let wt = try tempDir().appending(path: "wt")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try Data("gitdir: /somewhere/.git/worktrees/wt\n".utf8).write(to: wt.appending(path: ".git"))
        #expect(SourceTreeGuard.refusal(root: wt, what: "w", variable: "BRAHMA_WORKSPACES", managed: []) != nil)
    }

    @Test func folderInsideCheckoutRefusedAndNotCreated() throws {
        let repo = try checkout(try tempDir().appending(path: "src"))
        let root = repo.appending(path: "nested/workspaces")
        let why = try #require(SourceTreeGuard.refusal(root: root, what: "w", variable: "BRAHMA_WORKSPACES", managed: []))
        #expect(why.contains(repo.path))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func packageSwiftRefused() throws {
        let root = try tempDir()
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: root.appending(path: "Package.swift"))
        let why = try #require(SourceTreeGuard.refusal(root: root, what: "w", variable: "BRAHMA_WORKSPACES", managed: []))
        #expect(why.contains("Package.swift"))
    }

    @Test func unmanagedChildCheckoutRefusedManagedOneAllowed() throws {
        let root = try tempDir()
        let company = try checkout(root.appending(path: "acme"))
        _ = try checkout(root.appending(path: RepoImport.stagingDirName))
        #expect(SourceTreeGuard.refusal(root: root, what: "w", variable: "BRAHMA_WORKSPACES", managed: [company.path]) == nil)
        let other = try checkout(root.appending(path: "brahma"))
        let why = try #require(SourceTreeGuard.refusal(root: root, what: "w", variable: "BRAHMA_WORKSPACES", managed: [company.path]))
        #expect(why.contains(other.path))
    }

    @Test func emptyOrMissingFolderAllowed() throws {
        let root = try tempDir()
        #expect(SourceTreeGuard.refusal(root: root, what: "w", variable: "BRAHMA_WORKSPACES", managed: []) == nil)
        #expect(SourceTreeGuard.refusal(root: root.appending(path: "later"), what: "w", variable: "BRAHMA_WORKSPACES", managed: []) == nil)
        try SourceTreeGuard.validate(paths: BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws")),
                                     workspacePaths: [])
    }

    /// `~/Brahma` and `~/brahma` are one folder on a case-insensitive volume.
    @Test func caseAliasOfCheckoutRefused() throws {
        let dir = try tempDir()
        guard pathconf(dir.path, _PC_CASE_SENSITIVE) == 0 else { return }
        _ = try checkout(dir.appending(path: "brahma"))
        #expect(SourceTreeGuard.refusal(root: dir.appending(path: "Brahma"), what: "w", variable: "BRAHMA_WORKSPACES", managed: []) != nil)
    }

    @Test func linkToCheckoutRefused() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "repo"))
        let link = dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        #expect(SourceTreeGuard.refusal(root: link, what: "w", variable: "BRAHMA_WORKSPACES", managed: []) != nil)
    }

    @Test func dataHomeInCheckoutRefusedNamingBrahmaHome() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "repo"))
        let paths = BrahmaPaths(home: repo.appending(path: "home"), workspaces: dir.appending(path: "ws"))
        #expect { try SourceTreeGuard.validate(paths: paths, workspacePaths: []) } throws: { error in
            "\(error)".contains("BRAHMA_HOME") && "\(error)".contains(paths.home.path)
        }
    }

    @Test func createCompanyRefusesCheckoutRootAndCreatesNothing() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "brahma"))
        let store = try Store(path: dir.appending(path: "db.sqlite").path)
        #expect(throws: SourceTreeError.self) { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: repo) }
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: "acme").path))
        #expect(try store.companies().isEmpty)
        // A clean root works, and the company's own workspace (a checkout) does not refuse the next company.
        let ws = dir.appending(path: "ws")
        _ = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: ws)
        _ = try store.createCompany(name: "Beta", goal: "g", workspacesRoot: ws)
    }
}
