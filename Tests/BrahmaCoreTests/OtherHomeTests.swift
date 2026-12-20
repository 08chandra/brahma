import Testing
import Foundation
import BrahmaTestSupport
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// With two homes (an engine on another data home, started with a home of its own) a turn is denied both, as the checks' baseline
/// is. Both homes are stand-in folders.
@Suite(.scratch) struct OtherHomeTests {
    typealias Homes = EngineUserHomeTests.Homes

    static func rules(_ settings: ClaudeSettings) -> Set<String> { Set(settings.permissions?.deny ?? []) }

    /// What `settings` must deny of `home`: the whole of it to a read, its protected places to a read, a write and the file tools.
    static func expectDenied(_ home: URL, in settings: ClaudeSettings, _ what: String) {
        let fs = settings.sandbox?.filesystem
        let read = Set(fs?.denyRead ?? []), write = Set(fs?.denyWrite ?? []), deny = rules(settings)
        for path in [home.path, home.resolvedForSandbox.path] { #expect(read.contains(path), "\(what): reading \(path)") }
        #expect(read.contains(home.appending(path: ".ssh").path), "\(what)")
        for place in ProtectedPaths.defaults(userHome: home) {
            for path in [place.path, place.resolvedForSandbox.path] {
                #expect(read.contains(path) && write.contains(path), "\(what): \(path)")
                #expect(deny.contains("Read(/\(path)/**)") && deny.contains("Edit(/\(path)/**)"), "\(what): \(path)")
            }
        }
    }

    @Test func anEngineKnowsTheOtherHomeOnlyWhenThereAreTwo() throws {
        let h = try Homes()
        let other = h.paths(h.root.appending(path: "data")), standard = h.paths(h.dataHome)
        #expect(SandboxEnvironment.engine(paths: standard, home: h.decided).otherHome == h.named)
        #expect(SandboxEnvironment.engine(paths: other, home: h.decided).otherHome == h.account)
        // One home, however it is spelled, and no home at all.
        let link = h.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: h.account)
        for named in [h.account, link, URL(fileURLWithPath: h.account.path.uppercased())] {
            for paths in [standard, other] {
                #expect(SandboxEnvironment.engine(paths: paths, home: EngineUserHome(account: h.account, named: named)).otherHome == nil, "\(named.path)")
            }
        }
        #expect(SandboxEnvironment.engine(paths: other, home: EngineUserHome(account: nil, named: h.named)).otherHome == nil)
        #expect(SandboxEnvironment.owner.otherHome == nil && SandboxEnvironment.current.otherHome == nil)
    }

    /// The engine's own turns: a sandboxed one is denied both homes, a Workspace one the protected places of both.
    @Test func turnsAreDeniedBothHomes() async throws {
        let account = try tempDir()
        let w = try World(otherHome: account)
        let boxed = try w.company("Acme", profile: .sandboxed), open = try w.company("Bolt", profile: .workspace)
        for company in [boxed, open] {
            let agent = try w.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
            try w.dm(company, agent)
        }
        try await w.cycle()
        let sandboxed = try #require(w.fake.requests.last { $0.company.id == boxed.id })
        let settings = TurnProfileCompiler.profile(for: sandboxed).settings
        for home in [w.userHome, account] { Self.expectDenied(home, in: settings, "sandboxed turn") }
        let workspace = try #require(w.fake.requests.last { $0.company.id == open.id })
        let denied = Self.rules(TurnProfileCompiler.profile(for: workspace).settings)
        for home in [w.userHome, account] {
            for place in ProtectedPaths.defaults(userHome: home) {
                for path in [place.path, place.resolvedForSandbox.path] {
                    #expect(denied.contains("Read(/\(path)/**)") && denied.contains("Edit(/\(path)/**)"), "workspace turn: \(path)")
                }
            }
        }
    }

    /// The canary's turn likewise, and its own look at the compiled settings misses a deny of the other home. Its key's shape is
    /// the one it has with one home, and nothing is planted in the other home.
    @Test func theCanarysTurnIsDeniedBothHomes() throws {
        let w = try CanaryWorld()
        let account = try tempDir()
        var env = w.env
        env.otherHome = account
        let p = try SandboxCanary.prepare(paths: w.paths, environment: env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        for home in [w.userHome, account] { Self.expectDenied(home, in: p.settings, "canary") }
        #expect(SandboxCanary.missingDenies(p, paths: w.paths, environment: env).isEmpty)
        var stripped = p
        stripped.settings.sandbox?.filesystem?.denyRead?.removeAll { $0 == account.path || $0 == account.resolvedForSandbox.path }
        #expect(SandboxCanary.missingDenies(stripped, paths: w.paths, environment: env) == ["the owner's other home"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: account.path).isEmpty)
        let alone = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { alone.cleanup() }
        #expect(p.settings.shape() == alone.settings.shape())
    }

    /// A scope with one home is the one it was: the other home only ever adds entries after those there were.
    @Test func theOtherHomeOnlyAddsDenies() throws {
        let t = try Turn()
        let one = try t.scope(home: t.named, other: nil), two = try t.scope(home: t.named, other: t.account)
        #expect(one.denyRead.allSatisfy { !SandboxPath.isInside($0.path, t.account.path) })
        #expect(two.denyRead.filter(one.denyRead.contains) == one.denyRead)
        #expect(Array(two.protected.prefix(one.protected.count)) == one.protected)
        #expect(two.denyWrite.filter(one.denyWrite.contains) == one.denyWrite)
        for list in [two.denyRead.filter { !one.denyRead.contains($0) }, two.denyWrite.filter { !one.denyWrite.contains($0) }] {
            #expect(!list.isEmpty && list.allSatisfy { SandboxPath.isInside($0.path, t.account.path) })
        }
        #expect(two.readable == one.readable && two.writable == one.writable && two.cwd == one.cwd && two.readOnlyDirs == one.readOnlyDirs)
        // The other home named a second time adds nothing.
        #expect(try t.scope(home: t.named, other: t.named) == one)
    }

    /// What may be mounted from inside one home may be from inside the other, and what is refused in one is refused in the other:
    /// a claude's or a toolchain's folder is read, a credential, the home itself or what contains it is not.
    @Test func aToolUnderEitherHomeIsReadable() throws {
        let t = try Turn()
        let tools = [".local/share/claude/versions", ".rustup/toolchains/stable", "Library/Developer"]
        let refused = [".ssh", ".ssh/keys", ".claude", ".cargo", "Library", "Library/Caches", ""]
        for (home, other) in [(t.named, t.account), (t.account, t.named)] {
            for place in [home, other] {
                for tool in tools {
                    let dir = place.appending(path: tool)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for scope in [try t.scope(home: home, other: other, toolchain: [dir.path]),
                                  try t.scope(home: home, other: other, grants: [dir.resolvedForSandbox])] {
                        let fs = ClaudeSettingsCompiler.compile(scope: scope, profile: .sandboxed, mode: nil, mounts: [], postToolHook: nil,
                                                                preToolHook: nil).sandbox?.filesystem
                        #expect(fs?.allowRead?.contains(dir.resolvedForSandbox.path) == true, "\(dir.path)")
                        #expect(fs?.denyRead?.contains(place.path) == true && fs?.allowWrite?.contains(dir.resolvedForSandbox.path) == false)
                    }
                }
                for path in refused {
                    let dir = path.isEmpty ? place : place.appending(path: path)
                    #expect(throws: SandboxError.self, "\(dir.path)") { try t.scope(home: home, other: other, toolchain: [dir.path]) }
                }
            }
            // `~` is the home the engine plants in.
            let scope = try t.scope(home: home, other: other, toolchain: ["~/.rustup/toolchains/stable"])
            #expect(scope.readable.contains(home.appending(path: ".rustup/toolchains/stable").resolvedForSandbox))
        }
    }

    /// Claude Code writes `~/.npm` of its own accord: a grant of it is refused in either home, as is a credential folder.
    @Test func grantsTreatBothHomesAlike() throws {
        let t = try Turn()
        var env = SandboxEnvironment(userHome: t.named, darwinUserTemp: nil, shell: "/bin/zsh")
        env.otherHome = t.account
        for place in [t.named, t.account] {
            for (name, allowed) in [(".npm", false), (".ssh", false), ("src", true)] {
                let dir = place.appending(path: name).resolvedForSandbox
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let value = try? Grants.validate(kind: .readPath, value: dir.path, company: t.company, paths: t.paths, environment: env)
                #expect((value == dir.path) == allowed, "\(dir.path)")
            }
        }
    }

    /// The checks that read the CLI's own folder (extension validation, the doctor's) take a claude under either home.
    @Test func aClaudeUnderEitherHomeCanBeChecked() throws {
        let h = try Homes()
        let scratch = h.root.appending(path: "scratch").resolvedForSandbox
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        for dataHome in [h.dataHome, h.root.appending(path: "data")] {
            let baseline = h.decided.baseline(paths: h.paths(dataHome))
            for home in [h.account, h.named] {
                let claude = home.appending(path: ".local/share/claude/versions/claude")
                try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
                let readable = try #require(ExtensionValidator.readableClaudeDirectory(claude.path, userHome: h.account))
                #expect(readable.map(\.path) == [claude.deletingLastPathComponent().resolvedForSandbox.path])
                let decision = SandboxPolicyFactory.decide(
                    .extensionValidate, principals: PrincipalSet(companyId: "", members: [.external(source: "x")], ownerProfile: .sandboxed),
                    places: .extensionValidate(scratch: try Place.atResolvedParent(scratch, kind: .directory),
                                               readable: try readable.map { try Place.resolved($0, kind: .directory) }),
                    network: .none, baseline: baseline)
                guard case .sandboxed(let policy) = decision else { Issue.record("\(home.path) on \(dataHome.path): \(decision)"); continue }
                #expect(policy.readable.contains(readable[0].path))
            }
        }
    }

    /// A company, its agent's layout and two stand-in homes, with the engine's places outside both.
    struct Turn {
        let account: URL, named: URL, paths: BrahmaPaths, store: Store, company: Company, layout: SandboxLayout

        init() throws {
            let root = try tempDir().resolvedForSandbox
            account = root.appending(path: "account"); named = root.appending(path: "named")
            paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "ws"))
            for dir in [account, named, paths.home, paths.workspaces] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            store = try Store(path: paths.database.path, migrations: .apply)
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
            layout = SandboxLayout(paths: paths, company: company, agentHandle: "eng-1")
            try layout.ensure()
        }

        func scope(home: URL, other: URL?, toolchain: [String] = [], grants: [URL] = []) throws -> SandboxScope {
            var company = company
            company.toolchainReadPaths = toolchain
            return try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: .work, item: nil,
                                            company: company, grants: GrantInputs(readPaths: grants), darwinUserTemp: nil, userHome: home,
                                            otherHome: other)
        }
    }
}
