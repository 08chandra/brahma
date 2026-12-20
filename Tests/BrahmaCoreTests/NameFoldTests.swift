import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore

/// Every engine check on a file name an agent or a package chose compares it as the volume does (`PathFold`), so another
/// spelling of a listed name is the listed name, and two names that are one file are one.
@Suite(.scratch) struct NameFoldTests {
    static let volumeFolds: Bool = {
        #if canImport(Darwin)
        return pathconf(FileManager.default.temporaryDirectory.path, _PC_CASE_SENSITIVE) == 0   // raw-temp-api: read-only, asks the volume
        #else
        return false
        #endif
    }()

    @Test func testFilesAndRiskTags() {
        for p in ["te\u{17F}ts/a.py", "src/\u{17F}pecs/a.rb", "te\u{FB05}_x.py", "src/a.te\u{17F}t.ts", "FooTe\u{FB06}s.swift"] { #expect(PathRules.isTestFile(p), "\(p)") }
        func tags(_ paths: [String]) -> Set<String> {
            WorkPolicy.riskTags(WorkItem(id: "i", companyId: "c", number: 1, key: "A-1", type: .task, title: "t", checkSpec: CheckSpec(command: "make", paths: paths),
                                         status: .ready, authorId: "a", ownerId: "b", reviewerId: "r", createdAt: Date(), updatedAt: Date()))
        }
        #expect(tags(["src/\u{17F}ecret.txt"]) == ["sensitivePath"] && tags(["src/pa\u{DF}word.txt"]) == ["sensitivePath"] && tags(["src/Straße.txt"]).isEmpty)
        #expect(!PathRules.isTestFile("src/Straße.ts") && !PathRules.isTestFile("src/testing.md"))
        #expect(WorkPolicy.globMatches("package.json", "web/pac\u{212A}age.j\u{17F}on"))
        #expect(WorkPolicy.globMatches("**/migrations/**", "db/migration\u{17F}/1.sql") && WorkPolicy.globMatches("**/routes*", "app/Route\u{17F}.rb"))
        #expect(WorkPolicy.globMatches("caf?.md", "cafe\u{301}.md") && !WorkPolicy.globMatches("package.json", "packages.json"))
    }

    @Test func claimsOfOneFileOverlap() {
        #expect(PathOverlap.overlaps(["src/Straße"], ["src/STRASSE/a.swift"]))
        #expect(PathOverlap.overlaps(["\u{17F}rc/a.swift"], ["src"]) && PathOverlap.overlaps(["Docs"], ["docs/x.md"]))
        #expect(PathOverlap.overlaps(["src/caf\u{E9}"], ["src/cafe\u{301}/x"]))
        #expect(!PathOverlap.overlaps(["src/ı"], ["src/i"]) && !PathOverlap.overlaps(["src/a"], ["src/ab"]))
        // The path shown is the claim as written.
        #expect(PathOverlap.firstOverlap(["src"], ["\u{17F}rc/A"]) == "\u{17F}rc/A")
    }

    @Test func clientConfigIsHeldInAnySpelling() {
        #expect(ClientConfigWatch.heldPaths([".mcp.j\u{17F}on", "a/.MCP.J\u{17F}ON", ".claude/x", "Straße/.mcp.json"]).count == 4)
        #expect(ClientConfigWatch.alertPaths(["AGENT\u{17F}.md", "docs/agent\u{17F}.MD"]).count == 2)
        #expect(ClientConfigWatch.heldPaths(["Straße/mcp.json", "claude"]).isEmpty)
        // A path longer than the volume can hold is not folded: it overlaps everything, and its landing is held.
        let long = String(repeating: "\u{DF}", count: 513), fits = String(repeating: "\u{DF}", count: 512)
        #expect(PathOverlap.overlaps([long], ["src"]) && PathOverlap.overlaps(["src"], [long]) && !PathOverlap.overlaps([fits], ["src"]))
        #expect(ClientConfigWatch.heldPaths([long, fits]) == [long] && ClientConfigWatch.alertPaths([long, fits, long + "/AGENTS.md"]).isEmpty)
        var links = ChangeStats(); links.linkPaths = [long, fits]
        #expect(ClientConfigWatch.refusedLinks(links) == [long])
    }

    // MARK: Trees

    /// A commit on `main`'s tip whose tree holds `paths` besides main's own, written without a checkout: two spellings of one
    /// name cannot both be files on this volume.
    private func commit(_ f: GitFixture, _ paths: [String]) throws -> String {
        let scratch = try tempDir()
        let env = ["GIT_INDEX_FILE": scratch.appending(path: "index").path]
        try f.git(["read-tree", "refs/heads/main"], env: env)
        var info = ""
        for (n, path) in paths.enumerated() {
            info += "100644 \(try f.git(["hash-object", "-w", try f.write("blob-\(n)", "text \(n)\n", in: scratch).path]))\t\(path)\n"
        }
        // By a file, not arguments: Foundation hands a process its arguments in one Unicode form.
        let list = scratch.appending(path: "index-info")
        try Data(info.utf8).write(to: list)
        try f.git(["-c", "core.precomposeunicode=false", "update-index", "--index-info"], env: env, input: list)
        let commit = try f.git(["commit-tree", try f.git(["write-tree"], env: env), "-p", "refs/heads/main", "-m", "paths"])
        try f.git(["update-ref", "refs/heads/item/V-1", commit])
        return commit
    }

    @Test(.enabled(if: volumeFolds, "the test volume is case-sensitive: the two names are two places on it"))
    func twoSpellingsOfOneNameAreNotExported() throws {
        let home = try tempDir()
        let f = try GitFixture(files: ["a.txt": "one"])
        let ws = GitWorkspace(root: f.root, mergeDirectory: home.appending(path: "run/merge/c1"), exportHome: home)
        // Two directories with nothing in common but their folded name (a lookalike letter, another Unicode form, with a case
        // difference too, below two that differ only in case); two files, also in two such directories; a file and a directory.
        for (n, paths) in [["tests/a.py", "te\u{17F}ts/b.py"], ["te\u{17F}ts/a.py", "tests/b.py"], ["x/stra\u{DF}e/a", "x/strasse/b"],
                           ["caf\u{E9}/a", "cafe\u{301}/b"], ["Caf\u{E9}/a", "caf\u{C9}/b"], ["Tests/a", "te\u{17F}ts/b"],
                           ["Docs/a", "docs/b", "doc\u{17F}/c"], ["Docs/tests/a", "docs/te\u{17F}ts/b"],
                           ["pytest.ini", "pyte\u{17F}t.ini"], ["Docs/a.md", "docs/A.md"], ["docs/a.md", "Docs/a.md"], ["Docs/pytest.ini", "docs/pyte\u{17F}t.ini"],
                           ["tools", "tool\u{17F}/a"], ["Docs", "docs/a"], ["docs", "Docs/a"]].enumerated() {
            let c = try commit(f, paths)
            let error = try #require(throws: UnexportableTree.self, "\(paths)") { try ws.addEngineExport(runId: "run-\(n)", commit: c) }
            #expect(error.reason.contains("collide"), "\(error)")
        }
        // A path longer than the volume can hold is refused before it is folded.
        let long = (0..<8).map { _ in String(repeating: "\u{DF}", count: 70) }.joined(separator: "/")
        let refused = try #require(throws: UnexportableTree.self) { try ws.addEngineExport(runId: "run-long", commit: try commit(f, [long])) }
        #expect(refused.reason.contains("longer than 1024 bytes"), "\(refused)")
        // Names that are distinct on disk are exported, every one.
        let paths = ["\u{131}/a", "i/b", "\u{130}/c", "Straße/a.md", "strase/a.md", "資料/a", "👩‍💻/a", "οδός/a", "οδος/a", "tests/a", "tests/b", "test/a"]
        let out = try ws.addEngineExport(runId: "run-ok", commit: try commit(f, paths))
        for (n, path) in paths.enumerated() {
            #expect(try String(contentsOf: out.appending(path: path), encoding: .utf8) == "text \(n)\n", "\(path)")
        }
    }

    /// Two directories that differ only in ASCII case, as real repositories hold: exported as one directory with the files of both.
    @Test func directoriesThatDifferOnlyInASCIICaseAreExported() throws {
        let home = try tempDir()
        let f = try GitFixture(files: ["a.txt": "one"])
        let ws = GitWorkspace(root: f.root, mergeDirectory: home.appending(path: "run/merge/c1"), exportHome: home)
        for (n, paths) in [["Docs/x", "docs/y"], ["docs/x", "Docs/y"], ["Docs/API/x", "docs/api/y", "DOCS/Api/z"], ["Straße/Img/x", "straße/img/y"]].enumerated() {
            let out = try ws.addEngineExport(runId: "run-\(n)", commit: try commit(f, paths))
            for (k, path) in paths.enumerated() {
                #expect(try String(contentsOf: out.appending(path: path), encoding: .utf8) == "text \(k)\n", "\(path)")
            }
        }
    }

    // MARK: Extensions

    @Test func anExtensionIsCheckedFolded() throws {
        func codes(_ files: [String: String]) throws -> Set<String> {
            Set(ExtensionValidator.validate(staged: try PluginFixture(files: files).root).errors.map(\.code))
        }
        #expect(try codes([:]).isEmpty)
        for (bad, plain) in [("skills/demo/hook\u{17F}/x.txt", "skills/demo/hooks/x.txt"), ("skills/demo/.mcp.j\u{17F}on", "skills/demo/.mcp.json"),
                             ("skills/demo/.l\u{17F}p.json", "skills/demo/.lsp.json"), ("skills/demo/node_module\u{17F}/x.js", "skills/demo/node_modules/x.js"),
                             ("skills/demo/in\u{17F}tall.sh", "skills/demo/install.sh"), ("skills/demo/ma\u{212A}e\u{FB01}le", "skills/demo/makefile"),
                             ("skills/demo/x.p\u{212A}g", "skills/demo/x.pkg")] {
            let expected = try codes([plain: "{}"])
            #expect(!expected.isEmpty, "\(plain)")
            #expect(try codes([bad: "{}"]) == expected, "\(bad)")
        }
        #expect(try codes(["skills/demo/Straße.md": "text", "commands/größe.md": "---\ndescription: d\n---\nx\n"]).isEmpty)
        let f = try PluginFixture()
        try f.bin("demo-too\u{17F}")
        ScratchScope.current?.allowExecutable(named: "demo-too\u{17F}")
        #expect(ExtensionValidator.validate(staged: f.root, options: ValidationOptions(installedBins: ["demo-toos": "other-ext"])).errors
            .contains { $0.message.contains("collides") })
    }

    /// The copy Claude's own checks read leaves out a refused nested name in any spelling, and the importer copies no
    /// top-level one and says so.
    @Test func refusedNamesAreLeftOutOfACopy() async throws {
        let f = try PluginFixture(files: ["skills/demo/hook\u{17F}/x.txt": "x", "skills/demo/.mcp.j\u{17F}on": "{}", "skills/demo/node_module\u{17F}/x.js": "x",
                                          "skills/demo/Straße.md": "text"])
        let copy = try tempDir().appending(path: "copy", directoryHint: .isDirectory)
        try ExtensionValidator.allowlistedCopy(of: f.root, to: copy)
        let names = try PackageWalk.files(root: copy).filter { $0.kind == .regular }.map(\.relative)
        #expect(names.contains { PathFold.same($0, "skills/demo/Straße.md") } && names.contains("skills/demo/SKILL.md"), "\(names)")
        #expect(!names.contains { $0.contains("\u{17F}") }, "\(names)")

        let g = try PluginFixture(files: [
            "hook\u{17F}/hooks.json": #"{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo x"}]}]}}"#,
            ".mcp.j\u{17F}on": #"{"mcpServers": {"remote": {"type": "http", "url": "https://mcp.example.com"}}}"#, ".l\u{17F}p.json": "{}",
            "\u{17F}ettings.json": "{}", "theme\u{17F}/t.json": "{}"])
        let staged = try await ExtensionImporter.stage(source: .folder(g.root), paths: ownerPaths(try tempDir()), helper: nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: staged.dir.path)
        #expect(!left.contains { $0.contains("\u{17F}") }, "\(left)")
        for name in ["hook\u{17F}", ".mcp.j\u{17F}on", ".l\u{17F}p.json", "\u{17F}ettings.json", "theme\u{17F}"] {
            #expect(staged.notices.contains { $0.contains("\(name) was not imported") }, "\(name): \(staged.notices)")
        }
    }

    /// Every file the validator accepts is on the owner's page: a Markdown part in full whatever the case of its `.md`, anything
    /// else by name.
    @Test func theReviewPageShowsEveryAcceptedFile() async throws {
        let w = try ExtWorld()
        let part = "---\ndescription: d\n---\n"
        let files = ["commands/x.MD": part + "SHOUTED COMMAND\n", "commands/y.md": part + "quiet command\n", "skills/demo/ref.Md": "MIXED REFERENCE\n",
                     "agents/z.mD": "---\nname: z\ndescription: d\n---\nSHOUTED AGENT\n", "skills/demo/data.txt": "x\n", "assets/logo.txt": "y\n"]
        let f = try PluginFixture(files: files)
        let result = ExtensionValidator.validate(staged: f.root)
        #expect(result.errors.isEmpty, "\(result.errors)")
        let ask = try await w.propose(f, roles: ["engineer"])
        let page = try String(contentsOf: w.ws.appending(path: try #require(ask.payload?.documentPath)), encoding: .utf8)
        for text in ["SHOUTED COMMAND", "quiet command", "MIXED REFERENCE", "SHOUTED AGENT"] { #expect(page.contains("    | \(text)"), "\(text)\n\(page)") }
        for file in try PackageWalk.files(root: f.root) where file.kind == .regular { #expect(page.contains(file.relative), "\(file.relative)\n\(page)") }
        #expect(page.contains("- skills/demo/data.txt (2 bytes)"), "\(page)")
    }

    // MARK: Copies, snapshots and exports

    @Test func storedCopiesCompareFolded() throws {
        #expect(HomeSnapshot.excluded("run/x") && HomeSnapshot.excluded("\u{17F}ecrets/x") && HomeSnapshot.excluded("a/x.SQLITE-\u{17F}hm"))
        #expect(!HomeSnapshot.excluded("Straße/x") && HomeSnapshot.foldPath("A/Straße") == "a/strasse")
        #expect(GitWorkspace.isEngineName(Array(".BRAHMA".utf8)) && GitWorkspace.foldedPath("A/\u{17F}") == "a/s")
        #expect(UploadStager.isDependencyTree("node_module\u{17F}") && UploadStager.isDependencyTree("Node_Modules") && !UploadStager.isDependencyTree("modules"))
        #expect(HandbookPath.foldKey("Company/Ro\u{17F}ter") == HandbookPath.foldKey("company/roster"))
        #expect(Handbook.isAutoPath("Company/Ro\u{17F}ter") && Handbook.isAutoPath("Company/Ro\u{FB05}er") && !Handbook.isAutoPath("Company/Rosters"))
        // A dropped folder's repository is left out whatever its case.
        let dir = try tempDir().appending(path: "drop", directoryHint: .isDirectory)
        for (path, text) in [(".GIT/config", "x"), ("notes.md", "# n\n")] {
            let url = dir.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let plan = try ResourceIntake.inspect(urls: [dir], knownValues: [], agentAreas: .none)
        #expect(plan.items.map(\.displayName) == ["notes.md"] && plan.skipped.count == 1, "\(plan)")
        // Dropped as itself, and as a worktree's or submodule's `.git` file.
        let itself = try ResourceIntake.inspect(urls: [dir.appending(path: ".GIT")], knownValues: [], agentAreas: .none)
        #expect(itself.items.isEmpty && itself.skipped == [".GIT"], "\(itself)")
        let sub = try tempDir().appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for (name, text) in [(".Git", "gitdir: /x\n"), ("notes.md", "# n\n")] { try Data(text.utf8).write(to: sub.appending(path: name)) }
        let file = try ResourceIntake.inspect(urls: [sub], knownValues: [], agentAreas: .none)
        #expect(file.items.map(\.displayName) == ["notes.md"] && file.skipped.count == 1, "\(file)")
    }

    @Test func placesCompareFolded() throws {
        for (path, place) in [("/x/STRASSE/ws/p.sh", "/x/stra\u{DF}e/ws"), ("/x/w\u{17F}/p.sh", "/x/ws"), ("/x/caf\u{E9}/p.sh", "/x/cafe\u{301}")] {
            #expect(throws: RuntimeCompileError.self, "\(path)") { try ClaudeGatewayCompile.checkOutsideReachable(path, what: "x", reachable: [place]) }
        }
        try ClaudeGatewayCompile.checkOutsideReachable("/x/ı/p.sh", what: "x", reachable: ["/x/i"])
    }

    #if canImport(Darwin)
    @Test func aVaultInsideTheWorkspaceInAnotherSpellingIsRefused() throws {
        let root = try tempDir(), elsewhere = try tempDir()
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: root.appending(path: "wss"))
        // (The workspaces folder of `paths` is another one: the vault's own check of that folder would answer first.)
        let file = root.appending(path: "notes.md")
        try Data("# n\n".utf8).write(to: file)
        let plan = try ResourceIntake.inspect(urls: [file], knownValues: [], agentAreas: .none)
        #expect(PathBytes.hasSuffix(company.workspacePath, "/wss/acme"))
        // `link/..` is the parent of what the link names, not of the link.
        let inner = URL(fileURLWithPath: company.workspacePath).appending(path: "inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: elsewhere.path + "/link", withDestinationPath: inner.path)
        let unchecked = BrahmaPaths(home: URL(fileURLWithPath: elsewhere.path + "/it's"), workspaces: elsewhere.appending(path: "wss"))
        #expect(throws: ResourceError.invalid("the vault's path or the workspace's can't be checked")) {
            try store.addResources(companyId: company.id, plan: plan, drop: ResourceDrop(trust: .vouched), contentVault: ContentVault(paths: unchecked),
                                   secretVault: MemoryVault(), knownValues: [], paths: unchecked, owner: .test)
        }
        for data in [elsewhere.path + "/link/../data", company.workspacePath + "/data", company.workspacePath.replacingOccurrences(of: "/wss/acme", with: "/w\u{17F}s/ACME/data")] {
            let paths = BrahmaPaths(home: URL(fileURLWithPath: data), workspaces: elsewhere)
            #expect(throws: ResourceError.invalid("the vault can't be inside the company workspace"), "\(data)") {
                try store.addResources(companyId: company.id, plan: plan, drop: ResourceDrop(trust: .vouched), contentVault: ContentVault(paths: paths),
                                       secretVault: MemoryVault(), knownValues: [], paths: paths, owner: .test)
            }
        }
    }
    #endif

    #if canImport(Darwin)
    /// Two files whose cleaned names are one file on the volume are both in the zip.
    @Test func anExportedFolderKeepsBothFiles() throws {
        let cf = try CollabFixture()
        let dir = cf.workspace.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("<p>".utf8).write(to: dir.appending(path: "index.html"))
        let a = try cf.store.publishArtifact(companyId: cf.c.id, by: .owner, sourcePath: "site", title: "Site", itemKey: nil, baseDirectory: cf.workspace)
        let files = [("index.html", "<p>"), ("as\u{202E}.css", "p{}"), ("a\u{17F}.css", "b{}")].map { (path: $0.0, data: Data($0.1.utf8)) }
        let zip = try cf.store.zipArtifact(a, files: files, companyId: cf.c.id, archives: UnavailableArchiveReader(), knownValues: [], paths: cf.paths)
        let url = try tempDir().appending(path: "out.zip")
        try zip.write(to: url)
        let names = try ArchiveRatio.stats(url: url)
        #expect(names.entries >= 3 && String(decoding: zip, as: UTF8.self).contains("-2.css"), "\(names)")
    }

    /// An agent's own place is found under a workspace whose folded name has another length than its own.
    @Test func anOwnPlaceUnderAnAccentedWorkspaceIsRepaired() throws {
        let root = try tempDir()
        let paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "wss"))
        let store = try Store.inMemory()
        var company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        for name in ["Cafe\u{301} Stra\u{1E9E}e", "\u{FB03}x \u{212A}"] {
            let ws = root.appending(path: name, directoryHint: .isDirectory)
            let lab = ws.appending(path: ".brahma/labs/eng-1")
            try FileManager.default.createDirectory(at: lab.deletingLastPathComponent(), withIntermediateDirectories: true)
            try GitFixture.plainGit(["init", "--quiet"], in: ws)
            try FileManager.default.createSymbolicLink(atPath: lab.path, withDestinationPath: "/")
            company.workspacePath = ws.path
            let layout = SandboxLayout(paths: paths, company: company, agentHandle: "eng-1")
            let reported = SandboxPath.resolve(ws.path) + "/.brahma/labs/eng-1"
            #expect(Orchestrator.repairOwnPlace(reported, layout: layout, item: nil), "\(name)")
            #expect(SandboxPath.kind(lab.path) == .directory, "\(name)")
        }
    }
    #endif
}
