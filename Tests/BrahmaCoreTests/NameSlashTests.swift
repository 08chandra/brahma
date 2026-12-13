import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaSafety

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
}
