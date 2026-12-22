import Testing
import Foundation
@testable import BrahmaSafety

/// Plan R Task 18 (SVC-8, ruling R-R1, kernel): every open (allow-default) profile ends with the engine-socket denies, for
/// each engine home's run directory: no sandboxed command connects to the engine's control socket (or anything else in
/// `<engine home>/run`), and none replaces, renames, moves or re-creates the socket or its directory, whatever an allow
/// before them says (SBPL: the last matching rule wins). The live proof under `sandbox-exec` is
/// `SeatbeltProfileProcessTests` (process tier).
@Suite(.scratch) struct SeatbeltProfileTests {
    static let home = "/private/tmp/brahma-svc8/data"
    static let run = home + "/run"
    static let socket = run + "/engine.sock"

    static func baseline(engineHomes: [String] = [home]) -> SandboxBaseline {
        var b = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                darwinUserTemp: URL(fileURLWithPath: "/private/var/folders/zz/q/T"),
                                darwinUserCache: URL(fileURLWithPath: "/private/var/folders/zz/q/C"),
                                darwinUserDir: URL(fileURLWithPath: "/private/var/folders/zz/q"),
                                engineHomes: engineHomes.map { URL(fileURLWithPath: $0) })
        b.companyWorkspaces = [URL(fileURLWithPath: "/private/tmp/brahma-svc8/ws/mine"), URL(fileURLWithPath: "/private/tmp/brahma-svc8/ws/other")]
        return b
    }

    /// The R-R1 lines for `home` (`/private/tmp/brahma-svc8/data` by default), as the render writes them: the run
    /// directory unwritable except inside the policy's writable entries (all named, so the form never depends on where they
    /// lie); the run directory, the socket, the home and each of its ancestors named as literals.
    static func expected(home: String = SeatbeltProfileTests.home, writable: [String]) -> [String] {
        let run = home + "/run"
        let area = writable.isEmpty ? #"(subpath "\#(run)")"#
            : #"(require-all (subpath "\#(run)") (require-not (require-any "# + writable.map { #"(subpath "\#($0)")"# }.joined(separator: " ") + ")))"
        var ancestors: [String] = []
        var parent = home
        while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex { parent = String(parent[..<slash]); ancestors.append(parent) }
        let literals = ([run, run + "/engine.sock", home] + ancestors).map { #"(literal "\#($0)")"# }
        return [#"(deny network-outbound (remote unix-socket (subpath "\#(run)")) (subpath "\#(run)"))"#,
                "(deny file-write* " + ([area] + literals).joined(separator: " ") + ")"]
    }

    /// The expected lines for `policy`: its writable entries are the exceptions.
    static func expected(_ policy: ValidatedPolicy, home: String = SeatbeltProfileTests.home) -> [String] {
        expected(home: home, writable: policy.writable)
    }

    static let networks: [SandboxNetwork] = [.none, .outbound(allow: ["example.com"]),
                                             .loopbackListen(allow: ["example.com"], ports: [47_123, 47_124]),
                                             .loopbackConnect(port: 47_125)]

    /// Every open-profile shape the renderer has: each network, with and without the toolchain, a marker or not, the proxy
    /// port given or not, and the layouts (a plain checkout; a workspace with hidden `.brahma` parts, a read deny and a
    /// hidden read; a writable entry inside the data home, as a check's checkout under `<home>/run/checkouts` is).
    static func everyShape(home: String = SeatbeltProfileTests.home) -> [(name: String, policy: ValidatedPolicy, proxy: UInt16?, marker: String?)] {
        let mine = "/private/tmp/brahma-svc8/ws/mine"
        let layouts: [(String, [String], [String], [String], [String])] = [
            ("checkout", ["/private/tmp/brahma-svc8/co"], ["/private/tmp/brahma-svc8/ro"], [], []),
            ("workspace", [mine + "/.brahma/labs/a"], [mine + "/.brahma/wt", mine + "/src"], [mine + "/.brahma/wt/K-2"], [mine + "/.git/worktrees"]),
            ("in-run", [home + "/run/checkouts/r1"], [mine + "/src"], [], []),
        ]
        var out: [(String, ValidatedPolicy, UInt16?, String?)] = []
        for network in networks {
            for toolchain in [false, true] {
                for (layout, writable, readable, denyRead, hidden) in layouts {
                    for marker in [nil, "dev.brahma.sandbox.run-x"] as [String?] {
                        for proxy in [nil, 47_001] as [UInt16?] {
                            let policy = ValidatedPolicy(writable: writable, readable: readable, network: network, toolchain: toolchain,
                                                         memoryLimit: nil, confined: nil, denyRead: denyRead, hiddenReads: hidden)
                            out.append(("\(network) toolchain=\(toolchain) \(layout) marker=\(marker != nil) proxy=\(proxy != nil)", policy, proxy, marker))
                        }
                    }
                }
            }
        }
        return out
    }

    static func lines(_ profile: String) -> [String] { profile.split(separator: "\n").map(String.init) }

    /// xcrun's lookup cache in the owner's temp folder: a run with the toolchain may read it and never write it, under any name
    /// that begins like it; one without the toolchain has neither. What Foundation stages there for a build stays writable.
    @Test func lookupCacheIsReadOnly() throws {
        let cache = #"(regex #"^/private/var/folders/zz/q/T/xcrun_db")"#
        for shape in Self.everyShape() {
            let lines = SeatbeltProfile.render(shape.policy, baseline: Self.baseline(), proxyPort: shape.proxy, marker: shape.marker)
                .split(separator: "\n").map(String.init)
            let naming = lines.filter { $0.contains("xcrun_db") }
            guard shape.policy.toolchain else {
                #expect(naming.isEmpty, "\(shape.name)")
                continue
            }
            // The read allowance, and the clone rule that names what may be read as its exceptions.
            #expect(naming.count == 2 && naming.allSatisfy { $0.contains(cache) }, "\(shape.name): \(naming)")
            #expect(naming.first?.hasPrefix("(allow file-read-data ") == true && naming.last?.hasPrefix("(deny file-clone (require-not ") == true, "\(shape.name): \(naming)")
            let write = try #require(lines.first { $0.hasPrefix("(deny file-write* (require-not ") })
            #expect(write.contains("/T/TemporaryItems/NSIRD_"), "\(shape.name): \(write)")
        }
    }

    @Test func rendersSocketDeny() {
        let policy = ValidatedPolicy(writable: ["/private/tmp/brahma-svc8/co"], readable: [], network: .none, toolchain: false,
                                     memoryLimit: nil, confined: nil)
        let profile = SeatbeltProfile.render(policy, baseline: Self.baseline(), proxyPort: nil)
        let written: [String] = [
            #"(deny network-outbound (remote unix-socket (subpath "/private/tmp/brahma-svc8/data/run")) (subpath "/private/tmp/brahma-svc8/data/run"))"#,
            #"(deny file-write* (require-all (subpath "/private/tmp/brahma-svc8/data/run") (require-not (require-any "#
                + #"(subpath "/private/tmp/brahma-svc8/co")))) (literal "/private/tmp/brahma-svc8/data/run") "#
                + #"(literal "/private/tmp/brahma-svc8/data/run/engine.sock") (literal "/private/tmp/brahma-svc8/data") "#
                + #"(literal "/private/tmp/brahma-svc8") (literal "/private/tmp") (literal "/private"))"#,
        ]
        #expect(Array(Self.lines(profile).suffix(2)) == written, "\(profile)")
        #expect(Array(Self.lines(profile).suffix(2)) == Self.expected(policy))
        // A check's own checkout inside the run directory stays writable: an exception, by its own subpath.
        let checkout = ValidatedPolicy(writable: [Self.run + "/checkouts/r1", "/private/tmp/brahma-svc8/co"], readable: [], network: .none,
                                       toolchain: false, memoryLimit: nil, confined: nil)
        let excepted: String = #"(deny file-write* (require-all (subpath "/private/tmp/brahma-svc8/data/run") (require-not (require-any "#
            + #"(subpath "/private/tmp/brahma-svc8/data/run/checkouts/r1") (subpath "/private/tmp/brahma-svc8/co")))) (literal "/private/tmp/brahma-svc8/data/run") "#
            + #"(literal "/private/tmp/brahma-svc8/data/run/engine.sock") (literal "/private/tmp/brahma-svc8/data") "#
            + #"(literal "/private/tmp/brahma-svc8") (literal "/private/tmp") (literal "/private"))"#
        let last = Self.lines(SeatbeltProfile.render(checkout, baseline: Self.baseline(), proxyPort: nil)).last
        #expect(last == excepted)
        // Two engine homes (the data home and a store's): one filter pair per run directory, in the baseline's order; each
        // home once.
        let two = SeatbeltProfile.render(policy, baseline: Self.baseline(engineHomes: [Self.home, "/private/tmp/brahma-svc8/data2", Self.home]),
                                         proxyPort: nil)
        let other = "/private/tmp/brahma-svc8/data2/run"
        let twoWritten: [String] = [
            #"(deny network-outbound (remote unix-socket (subpath "\#(Self.run)")) (subpath "\#(Self.run)") (remote unix-socket (subpath "\#(other)")) (subpath "\#(other)"))"#,
            #"(deny file-write* (require-all (subpath "\#(Self.run)") (require-not (require-any (subpath "/private/tmp/brahma-svc8/co")))) "#
                + #"(require-all (subpath "\#(other)") (require-not (require-any (subpath "/private/tmp/brahma-svc8/co")))) (literal "\#(Self.run)") (literal "\#(Self.socket)") "#
                + #"(literal "\#(Self.home)") (literal "/private/tmp/brahma-svc8") (literal "/private/tmp") (literal "/private") "#
                + #"(literal "\#(other)") (literal "\#(other)/engine.sock") (literal "/private/tmp/brahma-svc8/data2"))"#,
        ]
        #expect(Array(Self.lines(two).suffix(2)) == twoWritten, "\(two)")
    }

    /// The kernel's names are the engine's (`BrahmaPaths.runDir`, `serviceSocket`; pinned against them in
    /// `CanaryProbeTests.kernelNamesAreTheEnginePaths`, which sees both modules).
    @Test func namesTheEngineRunDirectoryAndSocket() {
        #expect(SeatbeltProfile.engineRunDirectory == "run")
        #expect(SeatbeltProfile.engineSocketName == "engine.sock")
        #expect(SeatbeltProfile.engineSocketRules(engineHomes: [Self.home], writable: []) == Self.expected(writable: []))
        #expect(SeatbeltProfile.engineSocketRules(engineHomes: [], writable: [Self.run + "/checkouts/r1"]) == [])
        // The form is the same wherever the writable entries lie (the profile's shape ignores paths only).
        let inRun = SeatbeltProfile.engineSocketRules(engineHomes: [Self.home], writable: [Self.run + "/checkouts/r1"])
        let outside = SeatbeltProfile.engineSocketRules(engineHomes: [Self.home], writable: ["/private/tmp/brahma-svc8/co"])
        func form(_ rules: [String]) -> [String] { rules.map { $0.replacingOccurrences(of: #""[^"]*""#, with: "P", options: .regularExpression) } }
        #expect(form(inRun) == form(outside), "\(inRun) / \(outside)")
    }

    /// A path is escaped like every other profile string (`quote`): a quote or backslash in a data home cannot end the
    /// string early. (`SandboxPolicyCheck` refuses such a baseline before any render; the render is safe regardless.)
    @Test func socketDenyQuotesItsPath() {
        let odd = #"/private/tmp/brahma "svc8"\x"#
        let rules = SeatbeltProfile.engineSocketRules(engineHomes: [odd], writable: [odd + "/run/c\"o"])
        let quoted: [String] = [#"(deny network-outbound (remote unix-socket (subpath "/private/tmp/brahma \"svc8\"\\x/run")) (subpath "/private/tmp/brahma \"svc8\"\\x/run"))"#,
                          #"(deny file-write* (require-all (subpath "/private/tmp/brahma \"svc8\"\\x/run") (require-not (require-any (subpath "/private/tmp/brahma \"svc8\"\\x/run/c\"o")))) "#
                            + #"(literal "/private/tmp/brahma \"svc8\"\\x/run") (literal "/private/tmp/brahma \"svc8\"\\x/run/engine.sock") "#
                            + #"(literal "/private/tmp/brahma \"svc8\"\\x") (literal "/private/tmp") (literal "/private"))"#]
        #expect(rules == quoted)
    }

    /// The R-R1 lines are the profile's last lines in every shape: no rule after them, so no allow can re-open what they
    /// deny (last match wins).
    @Test func denyRuleIsLast() {
        for shape in Self.everyShape() {
            let profile = SeatbeltProfile.render(shape.policy, baseline: Self.baseline(), proxyPort: shape.proxy, marker: shape.marker)
            let all = Self.lines(profile)
            #expect(Array(all.suffix(2)) == Self.expected(shape.policy), "\(shape.name)")
            #expect(all.filter { $0.contains("unix-socket") || $0.contains(#"(literal "\#(Self.socket)")"#) }.count == 2, "\(shape.name)")
            #expect(all.firstIndex(of: "(deny network*)").map { $0 < all.count - 2 } == true, "\(shape.name): the socket deny follows the network rules")
        }
    }

    /// No shape allows a Unix socket, or anything network-wide: every network allowance is a loopback IP filter (`remote ip`
    /// / `local ip "localhost:<port>"`), so the socket deny is defense in depth behind `(deny network*)`, the real wall
    /// (ruling 20).
    @Test func noUnixSocketAllow() {
        for shape in Self.everyShape() {
            let profile = SeatbeltProfile.render(shape.policy, baseline: Self.baseline(), proxyPort: shape.proxy, marker: shape.marker)
            for line in Self.lines(profile) where line.hasPrefix("(allow network") {
                #expect(!line.contains("unix-socket") && !line.contains("subpath") && !line.contains("literal"), "\(shape.name): \(line)")
                let filters = line.components(separatedBy: "(remote ip ").count + line.components(separatedBy: "(local ip ").count - 2
                #expect(filters > 0 && !line.hasPrefix("(allow network*") && !line.hasPrefix("(allow network-outbound)"), "\(shape.name): \(line)")
                #expect(!line.contains(#""*:"#) && !line.contains(#":*""#), "\(shape.name): \(line)")
            }
            #expect(!profile.contains("(allow network*"), "\(shape.name)")
        }
    }

    /// With no engine home in the baseline (a runner with no data home of its own) there is nothing to name: no line.
    @Test func noEngineHomeNoSocketLine() {
        let policy = ValidatedPolicy(writable: ["/private/tmp/brahma-svc8/co"], readable: [], network: .none, toolchain: false,
                                     memoryLimit: nil, confined: nil)
        let profile = SeatbeltProfile.render(policy, baseline: Self.baseline(engineHomes: []), proxyPort: nil)
        #expect(!profile.contains("unix-socket") && !profile.contains("engine.sock"))
        #expect(Self.lines(profile).last == "(deny network*)")
    }

    /// The engine-socket rules hold only as rendered: `SandboxPolicyCheck.recheck` refuses an engine home spelled under an
    /// alias prefix (Seatbelt matches the firmlink-resolved path, so the rules would name nothing; live in
    /// `SeatbeltProfileProcessTests.aliasSpelledHomeIsInertAndRefused`), and a writable entry that is or contains a run
    /// directory (the rules' exceptions are the policy's writable entries inside it). One inside it is a check's checkout.
    @Test func recheckRefusesWhatWouldUndoTheRules() throws {
        func check(_ writable: [String], homes: [String] = [Self.home]) throws {
            let policy = ValidatedPolicy(writable: writable, readable: [], network: .none, toolchain: false, memoryLimit: nil, confined: nil)
            try SandboxPolicyCheck.recheck(policy, baseline: Self.baseline(engineHomes: homes))
        }
        try check([Self.run + "/checkouts/r1"])
        try check(["/private/tmp/brahma-svc8/co"])
        for writable in [Self.run, Self.run + "/", Self.home, "/private/tmp/brahma-svc8"] {
            #expect(throws: SandboxError.self, "\(writable)") { try check([writable]) }
        }
        let alias = "/System/Volumes/Data" + Self.home
        #expect { try check(["/private/tmp/brahma-svc8/co"], homes: [alias]) } throws: { "\($0)".contains("alias spelling") }
        #expect { try check(["/private/tmp/brahma-svc8/co"], homes: [Self.home, "/.vol/1/2"]) } throws: { "\($0)".contains("alias spelling") }
    }

    /// The confined (deny-default) render is not edited (ruling R-R1): it allows no Unix socket and no network path, only
    /// a loopback IP port (`.loopbackConnect`) or the proxy's (`.outbound`), so it denies the socket by its default.
    @Test func confinedRenderReachesNoSocket() {
        let helper = URL(fileURLWithPath: "/private/tmp/brahma-svc8/bin/brahma-helper")
        let call = URL(fileURLWithPath: "/private/tmp/brahma-svc8/calls/c1")
        for network in [SandboxNetwork.none, .outbound(allow: []), .loopbackConnect(port: 47_125)] {
            let confinement = SandboxConfinement(executables: [helper], readableFiles: [], listableDirectories: [], writableFiles: [],
                                                 writableTrees: [call])
            let policy = ValidatedPolicy(writable: [call.path], readable: [Self.home, Self.run], network: network, toolchain: false,
                                         memoryLimit: nil, confined: confinement)
            let profile = SeatbeltProfile.render(policy, baseline: Self.baseline(), proxyPort: 47_001)
            let all = Self.lines(profile)
            #expect(all.prefix(2) == ["(version 1)", "(deny default)"])
            #expect(!profile.contains("unix-socket"), "\(network)")
            for line in all where line.hasPrefix("(allow network") {
                #expect(line.hasPrefix(#"(allow network-outbound (remote ip "localhost:"#) && line.components(separatedBy: "(").count == 3, "\(network): \(line)")
            }
        }
    }
}
