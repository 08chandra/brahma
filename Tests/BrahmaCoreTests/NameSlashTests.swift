import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety
@testable import BrahmaKeychain

/// A Character look for `/` (`contains("/")`, `firstIndex(of: "/")`, `lastIndex(of: "/")`) misses `/\u{301}`, a slash that
/// a combining mark follows: a name check passed `a/\u{301}b` as one name and an index split kept it whole. Every such look
/// is on the byte (`PathBytes`); one test per shape of check.
@Suite(.scratch) struct NameSlashTests {
    static let fused = "a/\u{301}b"

    /// A single-name validator refuses a name holding the byte `/`.
    @Test func nameValidatorsRefuseTheByte() throws {
        #expect(!ExtensionLimits.isSafeName(Self.fused))
        // A company id is one path part: never a vault directory two levels down.
        let home = try tempDir()
        let vault = ContentVault(paths: BrahmaPaths(home: home, workspaces: home.appending(path: "ws")))
        #expect(throws: ResourceError.self) { try vault.companyRoot(Self.fused) }
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "vault/a").path))
        // A part opened beneath a descriptor is one name: `a/\u{301}b` is refused, not opened through `a`.
        let dir = try tempDir()
        try FileManager.default.createDirectory(at: dir.appending(path: "a"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appending(path: Self.fused))
        let dfd = open(dir.path, O_RDONLY | O_DIRECTORY)
        defer { close(dfd) }
        let fd = ResourceIntake.openBeneath(dfd, [Self.fused])
        if fd >= 0 { close(fd) }
        #expect(fd == -1)
        #expect(ResourceIntake.openBeneath(dfd, ["a", "\u{301}b"]) >= 0)
    }

    /// A path-or-bare-name switch sees the byte `/`.
    @Test func pathOrNameSeesTheByte() {
        #expect(RefGrammar.looksLikePath(Self.fused))
        #expect(!RefGrammar.looksLikePath("plain"))
    }

    /// An index split cuts at the byte `/`.
    @Test func indexSplitsCutAtTheByte() {
        #expect(ToolPaths.parent(of: "/x/" + Self.fused) == "/x/a")
        #expect(ToolPaths.parent(of: "/\u{301}b") == "/")
        #expect(PathBytes.splitAtLastSlash(Self.fused)! == ("a", "\u{301}b"))
        #expect(PathBytes.splitAtFirstSlash("p/" + Self.fused)! == ("p", Self.fused))
        #expect(PathBytes.splitAtFirstSlash("none") == nil)
    }

    /// A direct-child check sees a second `/` behind a combining mark.
    @Test func directChildSeesTheByte() {
        #expect(PathBytes.directChild(".brahma/progress/K-1.md", of: ".brahma/progress") == "K-1.md")
        #expect(PathBytes.directChild(".brahma/progress/" + Self.fused, of: ".brahma/progress") == nil)
        #expect(PathBytes.directChild(".brahma/progress\u{301}/x", of: ".brahma/progress") == nil)
        #expect(PathBytes.directChild(".brahma/progress/", of: ".brahma/progress") == nil)
        #expect(PathBytes.hasSlash(Self.fused) && !PathBytes.hasSlash("a\u{301}b"))
    }

    /// A direct-child check at its call site: `.brahma/progress/\u{301}ENG-1.md` is not the progress file of ENG-1 (a
    /// Character-count `dropFirst` dropped the fused `/\u{301}` and found the item).
    @Test func progressFileIsADirectChildByBytes() throws {
        let s = try Store.inMemory()
        let c = try s.createCompany(name: "Eng", goal: "g", workspacesRoot: try tempDir())
        let item = try s.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "T"))
        #expect(item.key == "ENG-1")
        let cid = c.id
        #expect(try s.writer.read { db in try RefAccess.progressItem(db, cid, path: ".brahma/progress/ENG-1.md") }?.key == "ENG-1")
        #expect(try s.writer.read { db in try RefAccess.progressItem(db, cid, path: ".brahma/progress/\u{301}ENG-1.md") } == nil)
    }

    /// `hasPrefix("/")` at its call site: a check path starting with the byte `/` is absolute, whatever follows it.
    @Test func absoluteIsTheLeadingByte() {
        #expect(PathBytes.isAbsolute("/\u{301}etc") && !"/\u{301}etc".hasPrefix("/"))
        #expect(throws: WorkError.self) { try CheckSpec.validatePaths(["/\u{301}etc/passwd"], what: "check") }
        #expect(throws: Never.self) { try CheckSpec.validatePaths(["src/a.ts"], what: "check") }
    }

    /// `hasPrefix("//")` at its call site: a smoke path must start with exactly one byte `/`.
    @Test func doubleSlashIsTheLeadingBytes() {
        #expect(!SmokeRequest.isSmokePath("//\u{301}evil.example"))
        #expect(SmokeRequest.isSmokePath("/health") && !SmokeRequest.isSmokePath("//x"))
    }

    /// `hasSuffix("/")` at its call site: a prefix ending in the byte `/` is a directory as given (a Prepend mark before `/`
    /// makes one Character that `hasSuffix("/")` misses, and the prefix then got a second `/`).
    @Test func trailingSlashIsTheLastByte() {
        #expect(PathBytes.hasTrailingSlash("docs\u{600}/") && !"docs\u{600}/".hasSuffix("/"))
        #expect(ReviewPolicy.isAllowed("docs\u{600}/a.md", under: ["docs\u{600}/"]))
        #expect(PathBytes.trimmingTrailingSlashes("a//") == "a" && PathBytes.trimmingTrailingSlashes("//") == "/")
        #expect(PathBytes.trimmingTrailingSlashes("//", keepingRoot: false) == "" && PathBytes.trimmingLeadingSlashes("//a/") == "a/")
    }

    /// `contains("//")` at its call site: a loopback path holding `//` behind a combining mark is refused.
    @Test func doubleSlashInsideIsTheBytes() throws {
        let base = URL(string: "http://127.0.0.1:4100")!
        #expect(throws: (any Error).self) { try LoopbackURL.withPath(base, path: "/a//\u{301}b", port: 4100) }
        #expect(throws: Never.self) { try LoopbackURL.withPath(base, path: "/a/b", port: 4100) }
    }

    /// `contains("/../")` at its call site: a deploy place spelled with `..` behind a combining mark is refused.
    @Test func dotDotInsideIsTheBytes() throws {
        let root = URL(fileURLWithPath: "/tmp/brahma-releases-root", isDirectory: true)
        func input(_ releaseDir: URL) -> DeployInput {
            DeployInput(settings: HostingTests.settings(), commit: HostingTests.sha, version: "0.1.0", releaseRoot: root,
                        releaseDir: releaseDir, deployTools: root.appending(path: "tools"), placeholderDir: root.appending(path: "ph"))
        }
        #expect(throws: WorkError.self) { try input(URL(fileURLWithPath: root.path + "/a/x/../\u{301}y")).validate() }
        #expect(throws: Never.self) { try input(root.appending(path: "a/\u{301}y")).validate() }
    }

    /// `hasPrefix(root + "/")` at its call site: a vault under the workspaces folder through a combining-mark name is refused.
    @Test func dirPrefixIsTheBytes() throws {
        let ws = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
        let home = URL(fileURLWithPath: ws.path + "/\u{301}home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let vault = ContentVault(paths: BrahmaPaths(home: home, workspaces: ws))
        #expect(throws: ResourceError.self) { try vault.companyRoot("c1") }
        #expect(!FileManager.default.fileExists(atPath: ws.path + "/\u{301}home/vault"))
        #expect(PathBytes.hasPrefix("/r/x", dir: "/r") && PathBytes.hasPrefix("/r/x", dir: "/r/") && !PathBytes.hasPrefix("/rx", dir: "/r"))
        #expect(PathBytes.contains("a//\u{301}b", "//") && !"a//\u{301}b".contains("//"))
        #expect(PathBytes.around("a/.brahma/checks/b/.brahma/checks/c", "/.brahma/checks/", last: true)! == ("a/.brahma/checks/b", "c"))
        #expect(PathBytes.replacing("a/b/c", "/", with: "_") == "a_b_c" && PathBytes.dropping("item/\u{301}K", prefix: "item/") == "\u{301}K")
        #expect(!PathBytes.equal("\u{212A}", "K") && "\u{212A}" == "K")
    }

    // MARK: Slash sweep fix round 1 (each at its call site)

    /// `SandboxPath.isInside` is a union: by bytes (a part under the root that starts with a combining mark is inside) and by
    /// Characters (an NFC and an NFD spelling of one APFS name overlap; the byte check alone dropped that).
    @Test func sandboxOverlapIsBytesOrCharacters() {
        #expect(SandboxPath.isInside("/x/caf\u{E9}/y", "/x/cafe\u{301}") && SandboxPath.isInside("/x/cafe\u{301}/y", "/x/caf\u{E9}"))
        #expect(SandboxPath.isInside("/x/caf\u{E9}", "/x/cafe\u{301}"), "the same name, NFC and NFD")
        #expect(SandboxPath.overlaps("/x/caf\u{E9}", "/x/cafe\u{301}/y"))
        #expect(SandboxPath.isInside("/x/r/\u{301}y", "/x/r"), "a fused slash is still a slash")
        #expect(SandboxPath.isInside("/x/r/y", "/x/r/") && SandboxPath.isInside("/x/r/", "/x/r") && SandboxPath.isInside("/a", "/"))
        #expect(!SandboxPath.isInside("/x/ry", "/x/r") && !SandboxPath.isInside("/x/r\u{301}/y", "/x/r") && !SandboxPath.isInside("/x", "/x/r"))
    }

    /// `branchHeads(prefix:)` lists `item/\u{301}K` (a Character `hasPrefix("item/")` left it out), and its key is `\u{301}K`.
    @Test func branchUnderTheItemPrefixIsListed() throws {
        let cf = try CollabFixture()
        try cf.fx.git.git(["branch", "item/\u{301}K", "main"])
        let heads = try SafeGit(workspace: cf.workspace).branchHeads(prefix: "item/")
        #expect(heads.keys.contains { PathBytes.equal($0, "item/\u{301}K") }, "\(heads.keys.sorted())")
        #expect(heads.keys.allSatisfy { PathBytes.hasPrefix($0, "item/") })
        #expect(heads.keys.compactMap { PathBytes.dropping($0, prefix: "item/") }.contains { PathBytes.equal($0, "\u{301}K") })
    }

    /// A git name `b/\u{301}x` is the file `\u{301}x` (a Character `hasPrefix("b/")` refused it and the name was lost).
    @Test func gitPrefixedNameIsCutByBytes() {
        #expect(ChangesPatch.prefixedPath("b/\u{301}x", "b/").map { PathBytes.equal($0, "\u{301}x") } == true)
        #expect(ChangesPatch.prefixedPath("b/x", "b/") == "x" && ChangesPatch.prefixedPath("c/x", "b/") == nil)
    }

    /// A Keychain trusted path starting with the byte `/` is absolute (a Character `hasPrefix("/")` refused `/\u{301}opt/…`).
    @Test func keychainTrustSeesTheLeadingByte() {
        let exe = "/\u{301}opt/brahma"
        #expect(KeychainTrust.trustedApplicationPaths(executable: exe, isExecutable: { _ in false }, resolve: { $0 }).map { Array($0.utf8) } == [Array(exe.utf8)])
        #expect(KeychainTrust.trustedApplicationPaths(executable: "opt/brahma", isExecutable: { _ in false }, resolve: { $0 }).isEmpty)
    }

    /// Plan S combine (`://` call site, `RepoSource.parse`): a typed source is split at the bytes `://`. `https://\u{301}host/…`
    /// is a URL with no usable host (refused), never a folder; a plain https URL and an absolute folder still parse.
    @Test func repoSourceSplitsTheSchemeByBytes() throws {
        #expect(throws: RepoImportError.self) { _ = try RepoSource.parse("https://\u{301}host/o/r") }
        #expect(throws: RepoImportError.self) { _ = try RepoSource.parse("git://\u{301}host/o/r") }
        guard case .url(let url) = try RepoSource.parse("https://github.com/o/r") else { Issue.record("not a URL"); return }
        #expect(url.host == "github.com")
    }

    /// A URL scheme is split at the bytes `://` (a Character `range(of: "://")` misses `s3://\u{301}host`).
    @Test func schemeIsSplitByBytes() {
        #expect(PathBytes.splitScheme("s3://\u{301}host/p").map { $0.scheme == "s3" && PathBytes.equal($0.rest, "\u{301}host/p") } == true)
        #expect(PathBytes.splitScheme("/a/b") == nil && PathBytes.splitScheme("file:///x")?.rest == "/x")
        #expect(PathBytes.dropping("/r/\u{301}x", dir: "/r").map { PathBytes.equal($0, "\u{301}x") } == true)
        #expect(PathBytes.dropping("/r/x", dir: "/r/") == "x" && PathBytes.dropping("/rx", dir: "/r") == nil)
    }
}
