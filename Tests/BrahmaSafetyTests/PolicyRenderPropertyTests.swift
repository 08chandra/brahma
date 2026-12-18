import Testing
import Foundation
@testable import BrahmaSafety

/// Plan S Task S7, spec §10.1 (property tests, deterministic seed, `FuzzConfig.cases` each):
/// - **Policy render ≡ validate.** For random policies built from real temp trees with random links, the profile
///   `SeatbeltRunner.prepare` renders holds exactly the strings `SandboxPolicyCheck.validate` accepted, and a link swapped in
///   between the check and the render (the runner's test hook) cannot change the profile text (spec §6.3.3).
/// - **Reach.** For random principal sets and places, `SandboxPolicyFactory.decide` never returns a policy whose places
///   exceed the subjects' reach (plus the call and helper directories), never Full with an unknown, external or engine
///   member, and decides the same for any member order. Reach is judged by an oracle of the test's own (S7 fix round 1,
///   I1), never by `Reach.admits`: a granted place's whole subtree must lie in every member's reach (it lies inside an
///   allowance, and no denied place lies at, above or inside it unless it is inside the member's own places), with the
///   engine spelling each reach's denies and own places through a link above the workspace half the time (I2).
@Suite(.scratch) struct PolicyRenderPropertyTests {
    static let baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                          darwinUserTemp: nil, darwinUserCache: nil)

    final class Hook: @unchecked Sendable {
        private let lock = NSLock()
        private var action: (() -> Void)?
        func set(_ a: @escaping () -> Void) { lock.withLock { action = a } }
        func fire() { let a = lock.withLock { () -> (() -> Void)? in let a = action; action = nil; return a }; a?() }
    }

    /// Every `"…"` string of a profile.
    static func quoted(_ profile: String) -> [String] {
        var out: [String] = [], current = "", inside = false, escaped = false
        for ch in profile {
            if inside {
                if escaped { current.append(ch); escaped = false } else if ch == "\\" { escaped = true }
                else if ch == "\"" { out.append(current); current = ""; inside = false } else { current.append(ch) }
            } else if ch == "\"" { inside = true }
        }
        return out
    }

    @Test func renderUsesValidatedStringsOnly() throws {
        var rng = FuzzConfig.generator()
        let top = try tempDir().resolvedForSandbox
        let fm = FileManager.default
        let hook = Hook()
        let runner = SeatbeltRunner(baseline: { Self.baseline }, proxies: EgressProxyPool(), termGrace: 1, afterValidate: { hook.fire() })
        for n in 0..<FuzzConfig.cases {
            let dir = top.appending(path: "c\(n)", directoryHint: .notDirectory)
            let outside = dir.appending(path: "outside", directoryHint: .notDirectory)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data("secret".utf8).write(to: outside.appending(path: "s"))
            // Real directories, some nested, and links among them (never policy entries themselves).
            var real: [URL] = []
            for i in 0..<Int.random(in: 3...6, using: &rng) {
                let parent = real.isEmpty || Bool.random(using: &rng) ? dir : real.randomElement(using: &rng)!
                let d = parent.appending(path: "d\(i)", directoryHint: .notDirectory)
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
                real.append(URL(fileURLWithPath: d.path, isDirectory: false))
            }
            for i in 0..<Int.random(in: 0...3, using: &rng) {
                let at = (real.randomElement(using: &rng) ?? dir).appending(path: "l\(i)")
                try fm.createSymbolicLink(at: at, withDestinationURL: Bool.random(using: &rng) ? outside : real.randomElement(using: &rng)!)
            }
            // Distinct, non-nested entries: the first writable keeps TMPDIR; the rest may be swapped.
            var pool = real.shuffled(using: &rng).filter { d in !real.contains { $0 != d && (SandboxPath.isInside(d.path, $0.path)) } }
            if pool.count < 2 { pool = [real[0]] + (real.count > 1 ? [real.last!] : []) }
            let writable = [pool[0]] + (pool.count > 2 && Bool.random(using: &rng) ? [pool[2]] : [])
            let readable = Array(pool.dropFirst().filter { !writable.contains($0) }.prefix(Int.random(in: 1...3, using: &rng)))
            guard !readable.isEmpty else { continue }
            let policy = SandboxPolicy(writable: writable, readable: readable, network: .none, toolchain: false)
            let v: ValidatedPolicy
            do { v = try SandboxPolicyCheck.validate(policy, baseline: Self.baseline) } catch {
                Issue.record("seed \(FuzzConfig.seed) case \(n): a real tree was refused: \(error)"); continue
            }
            let expected = SeatbeltProfile.render(v, baseline: Self.baseline, proxyPort: nil)
            // Between the runner's check and its render: a readable (or a later writable) entry becomes a link out.
            let victim = (readable + writable.dropFirst()).randomElement(using: &rng)!
            hook.set {
                try? fm.removeItem(at: victim)
                try? fm.createSymbolicLink(at: victim, withDestinationURL: outside)
            }
            let prepared = try runner.prepare(command: "true", environment: [:], policy: v, proxyPort: nil, marker: nil)
            SeatbeltRunner.removeTemp(v)
            let profile = prepared.arguments[2]
            #expect(SandboxPath.kind(victim.path) == .link, "seed \(FuzzConfig.seed) case \(n): the hook did not swap")
            #expect(profile == expected, "seed \(FuzzConfig.seed) case \(n): the swap changed the profile")
            let mine = Self.quoted(profile).filter { $0.hasPrefix(dir.path) }
            #expect(Set(mine) == Set(v.writable + v.readable), "seed \(FuzzConfig.seed) case \(n): \(mine) vs \(v.writable + v.readable)")
            #expect(!profile.contains(outside.path), "seed \(FuzzConfig.seed) case \(n): the link's target reached the profile")
            try? fm.removeItem(at: dir)
        }
    }

    /// S7 fix round 1 (M2, Ruling S7-R3): the baseline's paths are resolved when the baseline is BUILT (on `init` and on every
    /// later assignment), and the render resolves nothing: a link under a baseline path repointed after the build does not
    /// change the rendered text, which names what the link named at build time.
    @Test func renderResolvesNothingOfTheBaseline() throws {
        let root = try tempDir().resolvedForSandbox
        let fm = FileManager.default
        func dir(_ p: String) throws -> URL {
            let u = root.appending(path: p, directoryHint: .notDirectory)
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            return URL(fileURLWithPath: u.path, isDirectory: false)
        }
        let a = try dir("a"), b = try dir("b"), w = try dir("w"), r = try dir("r")
        for target in [a, b] { for name in ["secret", "home", "ws", "ws2", "p2"] { _ = try dir("\(target.lastPathComponent)/\(name)") } }
        let link = root.appending(path: "link", directoryHint: .notDirectory)
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        func viaLink(_ name: String) -> URL { URL(fileURLWithPath: link.path + "/" + name, isDirectory: false) }
        var baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [viaLink("secret")],
                                       darwinUserTemp: nil, darwinUserCache: nil, engineHomes: [viaLink("home")], companyWorkspaces: [viaLink("ws")])
        // Built resolved: both spellings of a protected path, the resolved one of the rest.
        #expect(baseline.protected.map(\.path) == [link.path + "/secret", a.path + "/secret"])
        #expect(baseline.engineHomes.map(\.path) == [a.path + "/home"])
        #expect(baseline.companyWorkspaces.map(\.path) == [a.path + "/ws"])
        #expect(baseline.dotBrahma[a.path + "/ws"] == [a.path + "/ws/.brahma"])
        let policy = try SandboxPolicyCheck.validate(SandboxPolicy(writable: [w], readable: [r], network: .none, toolchain: true), baseline: baseline)
        let before = SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil)
        // The link now names `b`: a render after the swap is the same text, naming `a` and nothing of `b`.
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: b)
        let after = SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil)
        #expect(before == after)
        #expect(after.contains(a.path + "/secret") && after.contains(a.path + "/home") && after.contains(a.path + "/ws"))
        #expect(!after.contains(b.path + "/"), "the swapped link's target reached the profile")
        // A later assignment is resolved as it is made (now through the link's new target).
        baseline.companyWorkspaces = [viaLink("ws2")]
        #expect(baseline.companyWorkspaces.map(\.path) == [b.path + "/ws2"])
        #expect(baseline.dotBrahma[b.path + "/ws2"] == [b.path + "/ws2/.brahma"])
        baseline.protected += [viaLink("p2")]
        #expect(baseline.protected.map(\.path).contains(b.path + "/p2"))
        baseline.engineHomes.append(viaLink("home"))
        #expect(baseline.engineHomes.map(\.path) == [a.path + "/home", b.path + "/home"])
    }

    /// The render's source resolves nothing (M2's literal rule): no `SandboxPath.resolve`, `resolvedForSandbox` or `realpath`.
    @Test func renderSourceResolvesNothing() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        for needle in ["SandboxPath.resolve(", "resolvedForSandbox", "realpath"] {
            #expect(!text.contains(needle), "SeatbeltProfile.swift resolves a path at render time: \(needle)")
        }
    }

    /// Plan R Task 18 (SVC-8, ruling R-R1): whatever the factory decides, for every purpose and subject set, the profile
    /// rendered over a baseline with the data home as its engine home either ends with the engine-socket denies of that
    /// home's run directory (an open profile: nothing after them) or is deny-default with no Unix-socket allowance (a confined
    /// helper or PDF reader).
    @Test func everyPurposeDeniesEngineSocket() throws {
        let t = try SandboxPolicyFactoryTests.Tree()
        var baseline = Self.baseline
        baseline.engineHomes = [t.root.appending(path: "home")]
        let run = t.root.appending(path: "home").path + "/run"
        let expected = [#"(deny network-outbound (remote unix-socket (subpath "\#(run)")) (subpath "\#(run)"))"#,
                        #"(deny file-write* (literal "\#(run)") (literal "\#(run)/engine.sock"))"#]
        let ws = try t.place(t.workspace)
        var rendered = 0
        for purpose in SandboxPolicyFactoryTests.everyPurpose {
            for (principals, reach) in [(SandboxPolicyFactoryTests.sandboxedSet, Reach.owner(workspace: ws)),
                                        (SandboxPolicyFactoryTests.engineSet, nil)] as [(PrincipalSet, Reach?)] {
                let decided = SandboxPolicyFactoryTests.decide(purpose, try SandboxPolicyFactoryTests.places(purpose, t),
                                                               principals: principals, reach: reach)
                guard case .sandboxed(let policy) = decided else { continue }
                rendered += 1
                let lines = SeatbeltProfile.render(policy, baseline: baseline, proxyPort: 47_001, marker: "dev.brahma.sandbox.run-x")
                    .split(separator: "\n").map(String.init)
                if policy.confined != nil {
                    #expect(lines.prefix(2) == ["(version 1)", "(deny default)"], "\(purpose)")
                    #expect(!lines.contains { $0.contains("unix-socket") || ($0.hasPrefix("(allow network") && !$0.contains("(remote ip \"localhost:")) },
                            "\(purpose): \(lines)")
                } else {
                    #expect(Array(lines.suffix(2)) == expected, "\(purpose)")
                    #expect(!lines.contains { $0.hasPrefix("(allow network") && $0.contains("unix-socket") }, "\(purpose)")
                }
            }
        }
        #expect(rendered >= SandboxPolicyFactoryTests.everyPurpose.count, "\(rendered) profiles rendered")
    }

    @Test func reachIsNeverExceeded() throws {
        var rng = FuzzConfig.generator()
        let root = try tempDir().resolvedForSandbox
        func dir(_ p: String) throws -> URL {
            let u = root.appending(path: p, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return URL(fileURLWithPath: u.path, isDirectory: false)
        }
        let ws = try dir("ws")
        // The directories above the denied places (the workspace, `.brahma`, `labs`, `notes`, `.git`) are drawn too: each is
        // no denied place itself, but its subtree holds one.
        let tree = [ws, try dir("ws/src"), try dir("ws/.git/objects"), try dir("ws/.brahma/labs/a"), try dir("ws/.brahma/labs/b"),
                    try dir("ws/.brahma/notes/a"), try dir("ws/.brahma/notes/b"), try dir("ws/.brahma/trash"), try dir("outside"),
                    try dir("ws/.brahma/wt/K-1"), try dir("ws/.brahma"), try dir("ws/.brahma/labs"), try dir("ws/.brahma/notes"),
                    try dir("ws/.git"), try dir("ws/.brahma/labs/a/sub")]
        let call = try dir("calls/c"), helperDir = try dir("bin/helper")
        // `alias` names the root through a link, as `/var` names `/private/var`: a reach spelled through it must deny the same.
        let alias = root.appending(path: "alias", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        func place(_ u: URL) throws -> Place { try Place.verify(u, kind: .directory, under: root) }
        let wsPlace = try place(ws)
        // Ruling S8-R4: the reach's workspace is one of the engine's company workspaces.
        var baseline = Self.baseline
        baseline.companyWorkspaces = [ws]
        let denied = [ws.path + "/.git", ws.path + "/.brahma/labs", ws.path + "/.brahma/notes", ws.path + "/.brahma/trash"]
        func own(_ id: String) -> [String] { [ws.path + "/.brahma/labs/\(id)", ws.path + "/.brahma/notes/\(id)"] }
        func reach(of member: Principal, aliased: Bool) -> Reach? {
            func spell(_ p: String) -> String { aliased ? alias.path + String(p.dropFirst(root.path.count)) : p }
            switch member {
            case .owner: return .owner(workspace: wsPlace)
            case .agent(let a): return .agent(workspace: wsPlace, denied: denied.map(spell), own: own(a.agentId).map(spell))
            case .engine, .external, .unknown: return nil
            }
        }
        // The oracle (the test's own, spec §6.4.4 and §10.1, `readable ∪ writable ⊆ reach`), on resolved path strings:
        // `inside(p, q)` is p at or under q. The owner reaches the workspace's subtree. An agent reaches its own lab's and
        // notes' subtrees, and a workspace path whose subtree meets no denied place (it is not at or under one, and none lies
        // inside it).
        func inside(_ p: String, _ q: String) -> Bool { p == q || p.hasPrefix(q + "/") }
        func subtreeInReach(_ g: String, of member: Principal) -> Bool {
            switch member {
            case .owner: return inside(g, ws.path)
            case .agent(let a):
                if own(a.agentId).contains(where: { inside(g, $0) }) { return true }
                return inside(g, ws.path) && denied.allSatisfy { d in !inside(g, d) && !inside(d, g) }
            case .engine, .external, .unknown: return true
            }
        }
        func agent(_ id: String, _ profile: PermissionProfile) -> Principal {
            .agent(AgentPrincipal(agentId: id, companyId: "c1", role: "engineer", profile: profile, grantDomains: ["g.example"]))
        }
        let pool: [Principal] = [agent("a", .full), agent("a", .workspace), agent("b", .full), .owner(companyId: "c1"), .engine,
                                 .external(source: "zip"), .unknown(reason: "no holder")]
        let purposes: [Purpose] = HelperOp.allCases.map { .helper($0) } + [.check(.submit), .previewServer(port: LoopbackPort(4000)), .previewOneShot,
                                                                         .releaseSmoke, .canary(.localLayer)]
        for n in 0..<FuzzConfig.cases {
            let members = (0..<Int.random(in: 1...4, using: &rng)).map { _ in pool.randomElement(using: &rng)! }
            let set = PrincipalSet(companyId: "c1", members: members, ownerProfile: Bool.random(using: &rng) ? .full : .workspace)
            let aliased = Bool.random(using: &rng)
            let reaches = set.members.compactMap { reach(of: $0, aliased: aliased) }
            // Bound to the set (S8 fix round 2): a reach serves only the set it was made for.
            let given = reaches.dropFirst().reduce(reaches.first) { acc, r in acc?.intersection(r) }?.bound(to: set, workspace: wsPlace.resolvedPath)
            let purpose = purposes.randomElement(using: &rng)!
            let picks = (0..<Int.random(in: 1...3, using: &rng)).map { _ in tree.randomElement(using: &rng)! }
            let places: PurposePlaces
            switch purpose {
            case .helper(let op): places = .helper(op: op, targets: try picks.map(place), call: try place(call), helperDir: try place(helperDir))
            case .check: places = .check(checkout: try place(picks[0]), workspace: wsPlace)
            case .previewServer: places = .previewServer(run: try place(picks[0]))
            case .previewOneShot: places = .previewOneShot(run: try place(picks[0]))
            case .releaseSmoke: places = .releaseSmoke(dir: try place(picks[0]))
            default: places = .canary(writable: [try place(call)], readable: try picks.map(place))
            }
            let decided = SandboxPolicyFactory.decide(purpose, principals: set, places: places, network: .fixed(["x.example"]),
                                                      baseline: baseline, reach: given)
            let spoiled = set.members.contains { m in
                switch m { case .engine, .external, .unknown: return true; case .agent, .owner: return false }
            }
            if case .fullOptOut = decided {
                #expect(!spoiled, "seed \(FuzzConfig.seed) case \(n): Full with \(set.members)")
                if case .helper = purpose { Issue.record("seed \(FuzzConfig.seed) case \(n): a helper call ran Full") }
            }
            if case .helper(let op) = purpose, case .sandboxed(let v) = decided {
                #expect(!v.toolchain, "seed \(FuzzConfig.seed) case \(n): a helper call got the toolchain")
                // Ruling S8-R1: always deny-default, running only the helper, writing only the call dir, no tool (S8) but curl (S9b).
                let confined = v.confined
                #expect(confined?.executables.map(\.path) == [helperDir.path + "/" + HelperBinary.name], "seed \(FuzzConfig.seed) case \(n)")
                #expect(confined?.writableTrees.map(\.path) == [call.path] && v.writable == [call.path], "seed \(FuzzConfig.seed) case \(n)")
                // S9b: `httpsProbe` alone runs a tool of its own, the system curl.
                #expect(confined?.childExecutables.map(\.path) == (op == .httpsProbe ? ["/usr/bin/curl"] : []) && confined?.writableFiles.isEmpty == true,
                        "seed \(FuzzConfig.seed) case \(n)")
                for path in v.readable + v.writable where path != call.path && path != helperDir.path {
                    if given != nil {
                        for member in set.members where !subtreeInReach(path, of: member) {
                            Issue.record("seed \(FuzzConfig.seed) case \(n): \(path) (its subtree) is outside the reach of \(member) in \(set.members)")
                        }
                    } else {
                        #expect(!reaches.isEmpty || picks.map(\.path).contains(path), "seed \(FuzzConfig.seed) case \(n): \(path) is no place of the call")
                        #expect(reaches.isEmpty, "seed \(FuzzConfig.seed) case \(n): an agent or owner subject without a reach ran")
                    }
                }
                if case .loopbackListen(let allow, _) = v.network { #expect(!allow.contains("g.example"), "a helper call got a grant") }
                if case .outbound(let allow) = v.network { #expect(!allow.contains("g.example"), "a helper call got a grant") }
            }
            // Member order never matters.
            let shuffled = PrincipalSet(companyId: "c1", members: members.shuffled(using: &rng), ownerProfile: set.ownerProfile)
            #expect(SandboxPolicyFactory.decide(purpose, principals: shuffled, places: places, network: .fixed(["x.example"]),
                                                baseline: baseline, reach: given) == decided,
                    "seed \(FuzzConfig.seed) case \(n): the order of \(members) changed the decision")
        }
    }
}
