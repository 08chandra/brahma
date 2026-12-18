import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan X1 Task 12: a `claude` turn compiled for the model gateway (`ClaudeGatewayCompile`, through `ClaudeRuntime.compile`). The
// gateway golden `work-sandboxed-gateway-routed` is recorded and compared by `ClaudeParityGoldenTests` with every subscription
// golden; these tests pin what it must show and what no gateway turn may ever carry (Review Focus 1).

/// The subscription golden of the cell the gateway golden compiles (`ParityShapes.ambientAuthCell`).
private let subscriptionCellName = ParityShapes.ambientAuthCell.name

private func compile(_ r: TurnRequest, world: GoldenWorld, base: [String: String]? = nil) throws -> LaunchSpec {
    try ClaudeRuntime(baseEnvironment: base ?? world.baseEnvironment, userHome: world.userHome)
        .compile(r, RuntimeProbe(runtime: RuntimeCatalog.claude))
}

private func value(after flag: String, in argv: [String]) -> String? {
    argv.firstIndex(of: flag).flatMap { argv.indices.contains($0 + 1) ? argv[$0 + 1] : nil }
}

/// A Workspace work turn for the gateway, with the engine's gateway prefix written fresh for the turn in the engine's area
/// under the owner's home, as the launcher would (Ruling 64(1), X1-40/41/42).
private func workspaceGatewayRequest(_ world: GoldenWorld, turnId: String = "turn-\(UUID().uuidString.prefix(8).lowercased())") throws
    -> TurnRequest {
    let cell = try #require(ParityShapes.enumerate().first { $0.profile == .workspace && $0.kind == .work && $0.mode == .standard })
    var r = try world.request(cell)
    r.gateway = world.gatewayLaunch()
    let established = try GatewayShellPrefix.establish(userHome: world.userHome)
    r.shellPrefix = try GatewayShellPrefix.write(established, agentId: world.eng.id, turnId: turnId, shell: "/bin/zsh").path
    return r
}

private func goldenArgv(_ name: String) throws -> [String] {
    let golden = try #require(try JSONSerialization.jsonObject(with: Data(try Goldens.read(name).utf8)) as? [String: Any])
    return try #require(golden["argv"] as? [String], "\(name) has no argv")
}

@Suite(.scratch) struct ClaudeGatewayCompileTests {
    /// A routed decision class runs as `brahma-<class>`: the argv is the recorded gateway golden's, with `--model` and
    /// `--fallback-model` both the alias; the settings name the routed aliases; the shape is the `+gateway` key.
    @Test func routedClassUsesAlias() throws {
        let world = try GoldenWorld()
        let golden = try capture(name: ParityShapes.workSandboxedGatewayRouted, world: world)
        #expect(world.normalize(golden.argv.joined(separator: "\n"))
                == (try goldenArgv(ParityShapes.workSandboxedGatewayRouted)).joined(separator: "\n"))
        #expect(value(after: "--model", in: golden.argv) == "brahma-standard")
        #expect(value(after: "--fallback-model", in: golden.argv) == "brahma-standard")
        let settings = try #require(golden.settings as? [String: Any])
        #expect(settings["availableModels"] as? [String] == ["haiku", "sonnet", "opus", "brahma-deep", "brahma-standard"])
        #expect(golden.env["ANTHROPIC_DEFAULT_OPUS_MODEL"] == "brahma-deep")
        #expect(golden.env["ANTHROPIC_DEFAULT_SONNET_MODEL"] == "brahma-standard")
        #expect(golden.env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == nil, "fast is not routed")
        let plain = try capture(name: subscriptionCellName, world: world)
        #expect(golden.shape == plain.shape + "+gateway")
        // Only the model flags and the refused WebSearch differ from the subscription argv.
        var expected = plain.argv
        for flag in ["--model", "--fallback-model"] { expected[try #require(expected.firstIndex(of: flag)) + 1] = "brahma-standard" }
        ClaudeGatewayCompile.removeRefusedTools(&expected)
        #expect(golden.argv == expected)
    }

    /// No routed class for the decision: the argv is the subscription golden's, byte for byte (Anthropic pass-through), the
    /// settings and every file are the subscription turn's, and the environment differs only by the gateway's variables.
    @Test func unroutedAnthropicKeepsArgv() throws {
        let world = try GoldenWorld()
        let plainRequest = try world.request(ParityShapes.ambientAuthCell)
        let plain = try compile(plainRequest, world: world)
        for routed in [Set<ModelClass>(), [.deep], [.deep, .fast]] {
            let spec = try compile(try world.gatewayRequest(routed: routed), world: world)
            // The subscription argv but for the refused WebSearch (Ruling 64(2)).
            var expected = try goldenArgv(subscriptionCellName)
            ClaudeGatewayCompile.removeRefusedTools(&expected)
            #expect(world.normalize(spec.arguments.joined(separator: "\n")) == expected.joined(separator: "\n"), "routed \(routed)")
            var plainArgv = plain.arguments
            ClaudeGatewayCompile.removeRefusedTools(&plainArgv)
            #expect(spec.arguments == plainArgv)
            if routed.isEmpty {
                // The settings are the subscription turn's but for the config dir's deny entries (Ruling 63) and the WebFetch
                // preflight switch (Ruling 66).
                let dir = try #require(try world.gatewayRequest().gateway?.configDir)
                func stripped(_ spec: LaunchSpec) throws -> ClaudeSettings {
                    var s = try JSONDecoder().decode(ClaudeSettings.self, from: try #require(spec.files.first?.contents))
                    s.sandbox?.filesystem?.denyWrite?.removeAll { $0 == dir }
                    s.sandbox?.filesystem?.denyRead?.removeAll { $0 == dir }
                    s.permissions?.deny?.removeAll { $0.contains(dir) }
                    s.skipWebFetchPreflight = nil
                    return s
                }
                #expect(try stripped(spec) == (try stripped(plain)))
                #expect(spec.files.map(\.path) == plain.files.map(\.path))
            }
            let gatewayNames = ChildEnvironment.gatewayVariables.union(ChildEnvironment.gatewayOverrides)
                .union([ClaudeGatewayCompile.claudeProxyMarker])
            let changed = Set(spec.environment.keys).union(plain.environment.keys).filter { spec.environment[$0] != plain.environment[$0] }
            #expect(changed.isSubset(of: gatewayNames), "\(changed.subtracting(gatewayNames).sorted())")
            #expect(spec.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:4100/t/")
        }
    }

    /// For every decision class that is routed, `--fallback-model` is the same alias as `--model`: a fallback never changes the
    /// model (spec §8.2.5).
    @Test func fallbackModelIsSameAlias() throws {
        let world = try GoldenWorld()
        for (model, c) in [("opus", ModelClass.deep), ("sonnet", .standard), ("haiku", .fast), ("claude-opus-5-5", .deep)] {
            var r = try world.gatewayRequest(routed: Set(ModelClass.allCases))
            r.mode?.model = model
            let spec = try compile(r, world: world)
            #expect(value(after: "--model", in: spec.arguments) == "brahma-\(c.rawValue)", "\(model)")
            #expect(value(after: "--fallback-model", in: spec.arguments) == "brahma-\(c.rawValue)", "\(model)")
            #expect(spec.arguments.filter { $0.hasPrefix("brahma-") }.count == 2, "\(model): \(spec.arguments)")
        }
    }

    /// The turn token is in the child environment as `ANTHROPIC_API_KEY` and nowhere else: not in the argv, the settings file,
    /// the MCP config, any other variable or the golden. A launch that would carry it elsewhere is refused.
    @Test func tokenNeverInArgvOrSettings() throws {
        let world = try GoldenWorld()
        let r = try world.gatewayRequest()
        let token = try #require(r.gateway?.token.value)
        let spec = try compile(r, world: world)
        #expect(spec.environment["ANTHROPIC_API_KEY"] == token)
        #expect(spec.environment.filter { $0.value.contains(token) }.keys.sorted() == ["ANTHROPIC_API_KEY"])
        #expect(!spec.arguments.contains { $0.contains(token) })
        for file in spec.files { #expect(!String(decoding: file.contents, as: UTF8.self).contains(token), "\(file.path)") }
        let settingsPath = try #require(value(after: "--settings", in: spec.arguments))
        #expect(spec.files.contains { $0.path == settingsPath })
        let mcp = try String(contentsOfFile: try #require(value(after: "--mcp-config", in: spec.arguments)), encoding: .utf8)
        #expect(!mcp.contains(token))
        #expect(!(try Goldens.read(ParityShapes.workSandboxedGatewayRouted)).contains(token))
        // Fail closed: the token in a file, in the argv or in another variable is refused.
        let g = try #require(r.gateway)
        var inFile = spec
        inFile.files.append(LaunchFile(path: "/x/notes", contents: Data("k=\(token)".utf8)))
        #expect(throws: RuntimeCompileError.self) { try ClaudeGatewayCompile.apply(&inFile, g, decisionModel: "sonnet") }
        var inArgv = spec
        inArgv.arguments.append(token)
        #expect(throws: RuntimeCompileError.self) { try ClaudeGatewayCompile.apply(&inArgv, g, decisionModel: "sonnet") }
        var inEnv = spec
        inEnv.environment["BRAHMA_X"] = token
        #expect(throws: RuntimeCompileError.self) { try ClaudeGatewayCompile.apply(&inEnv, g, decisionModel: "sonnet") }
    }

    /// The four proxy variables name the turn's claude proxy and `NO_PROXY` only the loopback names, over whatever the owner
    /// set (lower-case names included); with the traffic switch, the base URL and the agent's config dir. The claude proxy is
    /// the pool's proxy for the turn's web domains: it refuses every vendor host (before any lookup) and logs it.
    @Test func gatewayTurnHasClaudeProxy() async throws {
        let world = try GoldenWorld()
        var r = try world.gatewayRequest()
        let domains = ClaudeGatewayCompile.claudeProxyDomains(r)
        #expect(domains == (try #require(r.sandbox)).network.webDomains, "exactly the subscription turn's WebFetch domains")
        let pool = EgressProxyPool()
        let proxy = try await pool.proxy(for: domains)
        r.gateway?.claudeProxy = "http://127.0.0.1:\(proxy.port)"
        var owner = world.baseEnvironment
        for name in ClaudeGatewayCompile.proxyNames { owner[name] = "http://owner-proxy.example.com:3128" }
        for name in ClaudeGatewayCompile.noProxyNames { owner[name] = "*" }
        owner["CLAUDE_CONFIG_DIR"] = world.userHome.appending(path: "cc").path
        let spec = try compile(r, world: world, base: owner)
        for name in ClaudeGatewayCompile.proxyNames { #expect(spec.environment[name] == "http://127.0.0.1:\(proxy.port)", "\(name)") }
        for name in ClaudeGatewayCompile.noProxyNames { #expect(spec.environment[name] == "127.0.0.1,localhost", "\(name)") }
        #expect(spec.environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] == "1")
        #expect(spec.environment["CLAUDE_CONFIG_DIR"] == world.gatewayLaunch().configDir)
        #expect(spec.environment["CLAUDE_CODE_OAUTH_TOKEN"] == nil && spec.environment["ANTHROPIC_AUTH_TOKEN"] == nil)
        #expect(spec.environment[ClaudeGatewayCompile.claudeProxyMarker] == "http://127.0.0.1:\(proxy.port)")
        for name in ClaudeGatewayCompile.proxyNames + ClaudeGatewayCompile.noProxyNames {
            #expect(spec.environment[ClaudeGatewayCompile.baseProxyPrefix + name] == owner[name], "\(name): the owner's value rides along")
        }
        for vendor in ["api.anthropic.com", "claude.ai", "statsig.anthropic.com", "api.claude.com"] {
            let reply = try connectThrough(proxy.port, "CONNECT \(vendor):443 HTTP/1.1\r\nHost: \(vendor):443\r\n\r\n")
            #expect(reply.hasPrefix("HTTP/1.1 403"), "\(vendor): \(reply)")
            #expect(proxy.deniedHosts.contains(vendor))
        }
        #expect(proxy.allowedHosts.isEmpty)
        await pool.stopAll()
    }

    /// Ruling 64(2): the claude proxy lets a web domain through (WebFetch keeps working) and nothing else; with no web domains
    /// it is deny-all; a vendor root never joins its list, whatever the company says.
    @Test func claudeProxyAllowsOnlyWebDomains() throws {
        let world = try GoldenWorld()
        let domains = ClaudeGatewayCompile.claudeProxyDomains(try world.gatewayRequest())
        let web = try #require(domains.first { !$0.hasPrefix("*.") })
        // An echo listener on loopback stands in for the web host (the proxy's resolver and address vetting are test seams).
        let listener = socket(AF_INET, Int32(SOCK_STREAM), 0)
        defer { close(listener) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = 0; addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, len) } }
        _ = listen(listener, 4)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &len) } }
        let port = UInt16(bigEndian: addr.sin_port)
        DispatchQueue.global().async { // scope-escape: a one-shot loopback echo peer for the proxy under test; closes itself
            let c = accept(listener, nil, nil)
            guard c >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 256)
            let n = read(c, &buffer, buffer.count)
            if n > 0 { _ = write(c, buffer, n) }
            close(c)
        }
        var loopback = sockaddr_storage()
        withUnsafeMutableBytes(of: &loopback) { raw in
            let sin = raw.baseAddress!.assumingMemoryBound(to: sockaddr_in.self)
            sin.pointee.sin_family = sa_family_t(AF_INET)
            sin.pointee.sin_addr.s_addr = inet_addr("127.0.0.1")
        }
        let target = loopback
        let proxy = try EgressProxy(allow: domains, resolver: { _ in [target] }, vet: { _ in true }, dialPort: port)
        defer { proxy.stop() }
        let ok = try connectThrough(proxy.port, "CONNECT \(web):443 HTTP/1.1\r\nHost: \(web):443\r\n\r\n")
        #expect(ok.hasPrefix("HTTP/1.1 200 Connection established"), "\(web): \(ok)")
        #expect(proxy.allowedHosts == [web])
        for refused in ["api.anthropic.com", "claude.ai", "not-allowed.example.org"] {
            let reply = try connectThrough(proxy.port, "CONNECT \(refused):443 HTTP/1.1\r\n\r\n")
            #expect(reply.hasPrefix("HTTP/1.1 403"), "\(refused): \(reply)")
        }
        let denyAll = try EgressProxy(allow: [], resolver: { _ in [target] }, vet: { _ in true }, dialPort: port)
        defer { denyAll.stop() }
        #expect(try connectThrough(denyAll.port, "CONNECT \(web):443 HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 403"))
        // A vendor root in the company's list never reaches the proxy's (Workspace/Full take the company's web domains).
        var workspace = try world.request(try #require(ParityShapes.enumerate().first { $0.profile == .workspace && $0.kind == .work }))
        workspace.company.webDomains = ["claude.ai", "*.anthropic.com", "docs.example.com"]
        let listed = ClaudeGatewayCompile.claudeProxyDomains(workspace)
        #expect(listed.contains("docs.example.com") && !listed.contains { SandboxDomains.isForbidden($0) }, "\(listed)")
    }

    /// WebSearch is a server tool the gateway refuses (X1-34): a gateway turn never offers it, on any profile.
    @Test func webSearchNeverOffered() throws {
        let world = try GoldenWorld()
        let sandboxed = try compile(try world.gatewayRequest(), world: world)
        let workspace = try compile(try workspaceGatewayRequest(world), world: world)
        for spec in [sandboxed, workspace] {
            let tools = value(after: "--tools", in: spec.arguments)?.split(separator: ",").map(String.init) ?? []
            #expect(!tools.contains("WebSearch"), "\(tools)")
            let disallowed = try #require(value(after: "--disallowed-tools", in: spec.arguments)).split(separator: ",").map(String.init)
            #expect(disallowed.contains("WebSearch"))
            #expect(spec.arguments.filter { $0 == "--disallowed-tools" }.count == 1)
        }
        #expect(try goldenArgv(subscriptionCellName).joined().contains("WebSearch"), "a subscription turn keeps it")
    }

    /// Ruling 64(1): a Workspace gateway turn's Bash runs through the engine's minimal gateway prefix. It gets the owner's
    /// proxy values back (none when the owner set none), and no `ANTHROPIC_*`, marker or carrier; without that prefix the
    /// turn never compiles.
    @Test func workspaceGatewayBashKeepsBaseProxy() throws {
        let world = try GoldenWorld()
        let r = try workspaceGatewayRequest(world)
        let prefix = try #require(r.shellPrefix)
        var owner = world.baseEnvironment
        let ownerProxy = "http://owner-proxy.example.com:3128"
        for name in ClaudeGatewayCompile.proxyNames { owner[name] = ownerProxy }
        owner["NO_PROXY"] = "*.corp"
        for (base, expected) in [(owner, ownerProxy), (world.baseEnvironment, nil)] as [([String: String], String?)] {
            let spec = try compile(r, world: world, base: base)
            #expect(spec.environment["CLAUDE_CODE_SHELL_PREFIX"] == prefix)
            #expect(spec.environment["HTTPS_PROXY"] == r.gateway?.claudeProxy)
            let bash = try runPrefix(prefix, "env", environment: spec.environment)
            #expect(bash.status == 0, "\(bash.err)")
            let env = Dictionary(bash.out.split(separator: "\n").compactMap { line -> (String, String)? in
                let parts = line.split(separator: "=", maxSplits: 1)
                return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
            }, uniquingKeysWith: { $1 })
            for name in ClaudeGatewayCompile.proxyNames { #expect(env[name] == expected, "\(name): \(env[name] ?? "unset")") }
            #expect(env["NO_PROXY"] == (expected == nil ? nil : "*.corp"))
            #expect(env["no_proxy"] == nil)
            #expect(!env.keys.contains { $0.hasPrefix("ANTHROPIC_") || $0.hasPrefix(ClaudeGatewayCompile.baseProxyPrefix) }, "\(env.keys.sorted())")
            #expect(env[ClaudeGatewayCompile.claudeProxyMarker] == nil)
            #expect(!bash.out.contains(world.gatewayLaunch().token.value))
        }
        // No prefix, or the sandboxed one (whose sentinel check would refuse every unsandboxed command): refused.
        for bad in [nil, world.layout.shellPrefix.path] as [String?] {
            var refused = r
            refused.shellPrefix = bad
            #expect(throws: RuntimeCompileError.self, "\(bad ?? "none")") { try compile(refused, world: world) }
        }
        // A subscription Workspace turn is untouched: no prefix, the owner's proxy as before.
        var subscription = r
        subscription.gateway = nil
        let plain = try compile(subscription, world: world, base: owner)
        #expect(plain.environment["CLAUDE_CODE_SHELL_PREFIX"] == nil && plain.environment["HTTPS_PROXY"] == ownerProxy)
        #expect(try ShellPrefix.gatewayScript(shell: "/bin/zsh").hasPrefix("#!/bin/sh\nif [ -n \"${BRAHMA_CLAUDE_PROXY:-}\" ]; then\n"))
    }

    /// Agent Bash keeps its own network path and never sees the gateway: run through the agent's real shell prefix with the
    /// compiled environment, a command gets no proxy variable holding the claude proxy, no `NO_PROXY` of the gateway's, no
    /// marker or carrier and no `ANTHROPIC_*` (the token included); the owner's proxy values come back where the owner set
    /// them. A proxy value the sandbox set for the command is left alone.
    @Test func shellPrefixRestoresProxyForBash() throws {
        let world = try GoldenWorld()
        let spec = try compile(try world.gatewayRequest(), world: world)
        let prefix = try #require(spec.environment["CLAUDE_CODE_SHELL_PREFIX"])
        _ = try ShellPrefix.write(layout: world.layout, paths: world.paths, shell: "/bin/zsh", keepNames: [])
        #expect(prefix == world.layout.shellPrefix.path)
        try FileManager.default.createDirectory(at: world.paths.runDir, withIntermediateDirectories: true)
        try Data("sentinel".utf8).write(to: world.paths.sentinel)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: world.paths.sentinel.path)
        defer { _ = try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: world.paths.sentinel.path) }

        let bash = try runPrefix(prefix, "env", environment: spec.environment)
        #expect(bash.status == 0, "\(bash.err)")
        let env = Dictionary(bash.out.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "=", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { $1 })
        let deny = try #require(spec.environment["HTTPS_PROXY"])
        #expect(!env.values.contains(deny), "\(env.filter { $0.value == deny }.keys.sorted())")
        for name in ClaudeGatewayCompile.proxyNames + ClaudeGatewayCompile.noProxyNames { #expect(env[name] == nil, "\(name)") }
        #expect(env[ClaudeGatewayCompile.claudeProxyMarker] == nil)
        #expect(!env.keys.contains { $0.hasPrefix("ANTHROPIC_") }, "\(env.keys.sorted())")
        #expect(!bash.out.contains(world.gatewayLaunch().token.value))

        // The sandbox's own proxy for the command survives; so does a NO_PROXY that is not the gateway's.
        var sandboxed = spec.environment
        sandboxed["HTTPS_PROXY"] = "http://localhost:51515"
        sandboxed["no_proxy"] = "localhost,127.0.0.1,::1"
        let kept = try runPrefix(prefix, "echo \"$HTTPS_PROXY|$no_proxy|${HTTP_PROXY:-unset}\"", environment: sandboxed)
        #expect(kept.out == "http://localhost:51515|localhost,127.0.0.1,::1|unset\n", "\(kept.out) \(kept.err)")

        // The owner's proxy values come back for agent Bash (Ruling 64): restored where the claude proxy was.
        var owner = world.baseEnvironment
        owner["https_proxy"] = "http://owner-proxy.example.com:3128"
        let withOwner = try compile(try world.gatewayRequest(), world: world, base: owner)
        let restored = try runPrefix(prefix, "echo \"${https_proxy:-unset}|${HTTPS_PROXY:-unset}|${BRAHMA_BASE_https_proxy:-gone}\"",
                                     environment: withOwner.environment)
        #expect(restored.out == "http://owner-proxy.example.com:3128|unset|gone\n", "\(restored.out) \(restored.err)")

        // A subscription turn's environment is untouched by the drop (no marker): the owner's proxy passes as before.
        var subscription = world.baseEnvironment
        subscription["HTTPS_PROXY"] = deny
        let plain = try runPrefix(prefix, "echo \"$HTTPS_PROXY\"", environment: subscription)
        #expect(plain.out == deny + "\n")
    }

    /// X1-42: the Workspace/Full gateway prefix lives in exactly `<home>/Library/Caches/dev.brahma.engine/gateway-prefix`, a
    /// place under no sandbox allowance: `Library/Caches/dev.brahma.engine` is a protected path (denyRead, denyWrite and the
    /// Read/Edit/Write rules of every sandboxed turn), the owner's home is a denied read root, and no allowWrite or allowRead
    /// entry equals, holds or lies in it, compared case-insensitively. The file is 0555 in a 0700 area, written fresh per turn,
    /// never over an existing file, removed at turn end. One elsewhere, one in a place the turn reaches, or one with no home to
    /// pin it to never compiles; a different-case directory in the old temp-dir location changes nothing.
    @Test func gatewayPrefixInEngineCacheArea() throws {
        let world = try GoldenWorld()
        let fm = FileManager.default
        func mode(_ path: String) throws -> Int? { try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        func settings(_ spec: LaunchSpec) throws -> ClaudeSettings {
            let path = try #require(value(after: "--settings", in: spec.arguments))
            return try JSONDecoder().decode(ClaudeSettings.self, from: try #require(spec.files.first { $0.path == path }).contents)
        }
        func disjoint(_ a: String, _ b: String) -> Bool {
            let x = a.lowercased(), y = b.lowercased()
            return x != y && !x.hasPrefix(y + "/") && !y.hasPrefix(x + "/")
        }
        // The old location (X1-41), pre-created in another case: no effect, the area is not there.
        try fm.createDirectory(at: world.userTemp.appending(path: "BRAHMA-GATEWAY-PREFIX"), withIntermediateDirectories: true)
        let cache = world.userHome.appending(path: GatewayShellPrefix.engineCacheRelative).path
        let area = cache + "/" + GatewayShellPrefix.areaName
        let established = try GatewayShellPrefix.establish(userHome: world.userHome)
        #expect(established.area.path == area)
        let r = try workspaceGatewayRequest(world, turnId: "turn-1")
        let prefix = try #require(r.shellPrefix)
        #expect(prefix == area + "/\(world.eng.id)-turn-1.sh" && !prefix.hasPrefix(world.userTemp.path))
        #expect(try mode(prefix) == 0o555 && mode(area) == 0o700 && mode(cache) == 0o700)
        #expect(try String(contentsOfFile: prefix, encoding: .utf8) == (try ShellPrefix.gatewayScript(shell: "/bin/zsh")))

        // Under no place any turn reaches, in any case spelling.
        let sandboxed = try world.gatewayRequest()
        for place in ClaudeRuntime.reachablePlaces(r) + ClaudeRuntime.reachablePlaces(sandboxed) {
            #expect(disjoint(prefix, place), "\(prefix) vs \(place)")
        }
        try ClaudeGatewayCompile.checkOutsideReachable(prefix, what: "shell prefix", reachable: ClaudeRuntime.reachablePlaces(sandboxed))
        #expect(throws: RuntimeCompileError.self, "another case spelling of a reachable place is that place") {
            try ClaudeGatewayCompile.checkOutsideReachable(world.ws.path.uppercased() + "/gateway-prefix/x.sh", what: "x", reachable: [world.ws.path])
        }
        #expect(throws: RuntimeCompileError.self) {
            try ClaudeGatewayCompile.checkOutsideReachable(prefix, what: "x", reachable: [cache.uppercased()])
        }

        // Workspace: Read/Edit/Write rules on the area; the WebFetch preflight is skipped (Ruling 66).
        let workspace = try settings(try compile(r, world: world))
        for tool in ["Read", "Edit", "Write"] { #expect(workspace.permissions?.deny?.contains("\(tool)(/\(area)/**)") == true, "\(tool)") }
        #expect(workspace.skipWebFetchPreflight == true)

        // Sandboxed: the engine cache dir is protected, so denied for reading and writing and under no allowance.
        let scope = try #require(sandboxed.sandbox)
        #expect(scope.protected.map(\.path).contains(cache) && scope.denyRead.map(\.path).contains(cache) && scope.denyWrite.map(\.path).contains(cache))
        let sandboxedSettings = try settings(try compile(sandboxed, world: world))
        let fs = try #require(sandboxedSettings.sandbox?.filesystem)
        #expect(fs.denyRead?.contains(cache) == true && fs.denyWrite?.contains(cache) == true)
        for allowed in (fs.allowWrite ?? []) + (fs.allowRead ?? []) { #expect(disjoint(cache, allowed), "\(allowed)") }
        for tool in ["Read", "Edit", "Write"] { #expect(sandboxedSettings.permissions?.deny?.contains("\(tool)(/\(cache)/**)") == true, "\(tool)") }
        #expect(sandboxedSettings.skipWebFetchPreflight == true)

        // Fresh per turn: never written over; a tampered file does not reach the next turn's; removed at turn end.
        #expect(throws: GatewayConfigDir.Refusal.self) {
            try GatewayShellPrefix.write(established, agentId: world.eng.id, turnId: "turn-1", shell: "/bin/zsh")
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: prefix)  // exec-bit fixture: a tampered prefix's mode
        try Data("#!/bin/sh\necho tampered\n".utf8).write(to: URL(fileURLWithPath: prefix))
        let next = try workspaceGatewayRequest(world, turnId: "turn-2")
        let nextPrefix = try #require(next.shellPrefix)
        #expect(nextPrefix != prefix)
        #expect(try String(contentsOfFile: nextPrefix, encoding: .utf8) == (try ShellPrefix.gatewayScript(shell: "/bin/zsh")))
        #expect(try GatewayShellPrefix.remove(established, agentId: world.eng.id, turnId: "turn-2"))
        #expect(!fm.fileExists(atPath: nextPrefix))
        #expect(!(try GatewayShellPrefix.remove(established, agentId: world.eng.id, turnId: "turn-2")), "already gone")
        #expect(throws: GatewayConfigDir.Refusal.self) {
            try GatewayShellPrefix.write(established, agentId: world.eng.id, turnId: "../x", shell: "/bin/zsh")
        }

        // Not the engine's area: a correctly shaped prefix planted in the workspace never compiles.
        let planted = world.ws.appending(path: GatewayShellPrefix.areaName)
        try fm.createDirectory(at: planted, withIntermediateDirectories: true)
        try Data(try ShellPrefix.gatewayScript(shell: "/bin/zsh").utf8).write(to: planted.appending(path: "x.sh"))
        var inWorkspace = next
        inWorkspace.shellPrefix = planted.appending(path: "x.sh").path
        #expect(ClaudeGatewayCompile.isGatewayShellPrefix(planted.appending(path: "x.sh").path))
        #expect(throws: RuntimeCompileError.self) { try compile(inWorkspace, world: world) }
        // Nor another home's area, however it is shaped.
        let elsewhere = world.root.appending(path: "other-home")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        var other = next
        other.shellPrefix = try GatewayShellPrefix.write(try GatewayShellPrefix.establish(userHome: elsewhere), agentId: world.eng.id,
                                                         turnId: "turn-3", shell: "/bin/zsh").path
        #expect(throws: RuntimeCompileError.self) { try compile(other, world: world) }
        // The right area, but the turn reaches the engine cache dir (an extra directory, in another case): refused.
        var reaches = try workspaceGatewayRequest(world, turnId: "turn-4")
        reaches.addDirs.append(cache.uppercased())
        #expect(throws: RuntimeCompileError.self) { try compile(reaches, world: world) }
        // No home to pin the prefix to: refused.
        #expect(throws: RuntimeCompileError.self) {
            try ClaudeRuntime(baseEnvironment: world.baseEnvironment, userHome: nil).compile(r, RuntimeProbe(runtime: RuntimeCatalog.claude))
        }
    }

    /// X1-42: create once, verify every turn. After `establish`, a replaced area (another inode), a wrong mode on the area or
    /// its parent, a link at the area or at a component, or a stored name that differs from the expected path (another case
    /// spelling) refuses the turn and raises the alert; whitespace in the home path refuses with the doctor's message; a link
    /// where the file goes is never written through. (A wrong owner cannot be staged without root; `requireOwnDirectory` is the
    /// shared check `GatewayConfigDirTests` covers.)
    @Test func gatewayPrefixAreaVerifiedEachTurn() throws {
        let world = try GoldenWorld()
        let fm = FileManager.default
        final class Alerts { var texts: [String] = [] }
        let alerts = Alerts()
        let alert: (String) -> Void = { alerts.texts.append($0) }
        func home(_ name: String) throws -> URL {
            let url = world.root.appending(path: name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func refused(_ why: Comment, _ e: GatewayShellPrefix.Established, _ turn: String, alertHolds: String) {
            let before = alerts.texts.count
            #expect(throws: GatewayConfigDir.Refusal.self, why) {
                try GatewayShellPrefix.write(e, agentId: "a1", turnId: turn, shell: "/bin/zsh", alert: alert)
            }
            #expect(alerts.texts.count == before + 1 && alerts.texts.last?.contains(alertHolds) == true, "\(why): \(alerts.texts.last ?? "no alert")")
        }

        // Whitespace in the home path: refused everywhere, with the doctor's message; no home too.
        let spaced = try home("Home Dir")
        #expect(throws: GatewayConfigDir.Refusal.self) { try GatewayShellPrefix.area(userHome: spaced) }
        #expect(throws: GatewayConfigDir.Refusal.self) { try GatewayShellPrefix.establish(userHome: spaced) }
        let problem = try #require(GatewayShellPrefix.doctorProblem(userHome: spaced))
        #expect(problem.contains("whitespace") && problem.hasPrefix("Workspace and Full gateway turns have no shell prefix area"))
        #expect(GatewayShellPrefix.doctorProblem(userHome: world.userHome) == nil && GatewayShellPrefix.doctorProblem(userHome: nil) != nil)
        var r = try workspaceGatewayRequest(world)
        r.shellPrefix = spaced.appending(path: "\(GatewayShellPrefix.engineCacheRelative)/\(GatewayShellPrefix.areaName)/a1-t1.sh").path
        #expect(throws: RuntimeCompileError.self, "whitespace refuses the compile too") {
            try ClaudeRuntime(baseEnvironment: world.baseEnvironment, userHome: spaced).compile(r, RuntimeProbe(runtime: RuntimeCatalog.claude))
        }

        // Established once; the same directory again is the same record. Then the area is replaced: another inode refuses.
        let h = try home("home2")
        let e = try GatewayShellPrefix.establish(userHome: h)
        #expect(try GatewayShellPrefix.establish(userHome: h) == e)
        _ = try GatewayShellPrefix.write(e, agentId: "a1", turnId: "t1", shell: "/bin/zsh", alert: alert)
        #expect(alerts.texts.isEmpty)
        try fm.removeItem(at: e.area)
        try fm.createDirectory(at: e.area, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])  // exec-bit fixture: the replaced area's mode
        refused("replaced area", e, "t2", alertHolds: "device or inode")
        let e2 = try GatewayShellPrefix.establish(userHome: h)
        #expect(e2.area == e.area && e2 != e, "re-established: the new directory")
        _ = try GatewayShellPrefix.write(e2, agentId: "a1", turnId: "t2", shell: "/bin/zsh", alert: alert)

        // Wrong mode on the area, then on its parent.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: e2.area.path)  // exec-bit fixture: the area's mode under test
        refused("area not 0700", e2, "t3", alertHolds: "mode 755")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: e2.area.path)  // exec-bit fixture: restored
        let parent = e2.area.deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: parent.path)  // exec-bit fixture: the parent's mode under test
        refused("parent not 0700", e2, "t3", alertHolds: "mode 750")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)  // exec-bit fixture: restored
        _ = try GatewayShellPrefix.write(e2, agentId: "a1", turnId: "t3", shell: "/bin/zsh", alert: alert)

        // A stored name that is not the expected path (another case spelling), through the seam.
        let fd = try GatewayShellPrefix.verifiedDescriptor(e2, storedName: GatewayShellPrefix.storedName)
        close(fd)
        #expect(throws: GatewayConfigDir.Refusal.self) {
            _ = try GatewayShellPrefix.verifiedDescriptor(e2) { _ in e2.area.path.uppercased() }
        }
        // And for real where the volume is case-insensitive: a pre-created `GATEWAY-PREFIX` is what `gateway-prefix` opens.
        let h3 = try home("home3")
        let cache3 = h3.appending(path: GatewayShellPrefix.engineCacheRelative)
        try fm.createDirectory(at: cache3, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])  // exec-bit fixture: an engine dir's mode
        try fm.createDirectory(at: cache3.appending(path: "GATEWAY-PREFIX"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])  // exec-bit fixture: the other spelling's mode
        if fm.fileExists(atPath: cache3.appending(path: GatewayShellPrefix.areaName).path) {
            #expect(throws: GatewayConfigDir.Refusal.self, "case-insensitive volume: the other spelling is refused by its stored name") {
                try GatewayShellPrefix.establish(userHome: h3)
            }
        } else {
            #expect(try GatewayShellPrefix.establish(userHome: h3).area.lastPathComponent == GatewayShellPrefix.areaName)
        }

        // A link at the area, and at a component.
        let h4 = try home("home4")
        let e4 = try GatewayShellPrefix.establish(userHome: h4)
        try fm.removeItem(at: e4.area)
        try fm.createSymbolicLink(atPath: e4.area.path, withDestinationPath: e2.area.path)
        refused("area is a link", e4, "t1", alertHolds: "link")
        let h5 = try home("home5")
        try fm.createDirectory(at: h5.appending(path: "Library"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(atPath: h5.appending(path: "Library/Caches").path, withDestinationPath: h4.appending(path: "Library/Caches").path)
        #expect(throws: GatewayConfigDir.Refusal.self) { try GatewayShellPrefix.establish(userHome: h5) }

        // A link where the turn's file goes: never written through (O_EXCL|O_NOFOLLOW); `remove` takes the link away.
        let target = world.root.appending(path: "target.sh")
        try Data("#!/bin/sh\n".utf8).write(to: target)
        try fm.createSymbolicLink(atPath: e2.area.appending(path: "a1-t4.sh").path, withDestinationPath: target.path)
        #expect(throws: GatewayConfigDir.Refusal.self) { try GatewayShellPrefix.write(e2, agentId: "a1", turnId: "t4", shell: "/bin/zsh") }
        #expect(try String(contentsOf: target, encoding: .utf8) == "#!/bin/sh\n")
        #expect(try GatewayShellPrefix.remove(e2, agentId: "a1", turnId: "t4"))
        #expect(fm.fileExists(atPath: target.path))
    }

    /// Ruling 66: `skipWebFetchPreflight` rides every gateway turn's settings and no subscription turn's (the goldens have no
    /// such key; the gateway golden does).
    @Test func webFetchPreflightSkippedOnGatewayTurnsOnly() throws {
        let world = try GoldenWorld()
        func settings(_ spec: LaunchSpec) throws -> ClaudeSettings {
            let path = try #require(value(after: "--settings", in: spec.arguments))
            return try JSONDecoder().decode(ClaudeSettings.self, from: try #require(spec.files.first { $0.path == path }).contents)
        }
        #expect(try settings(try compile(try world.gatewayRequest(), world: world)).skipWebFetchPreflight == true)
        #expect(try settings(try compile(try workspaceGatewayRequest(world), world: world)).skipWebFetchPreflight == true)
        let workspaceCell = try #require(ParityShapes.enumerate().first { $0.profile == .workspace && $0.kind == .work && $0.mode == .standard })
        for cell in [ParityShapes.ambientAuthCell, workspaceCell] {
            #expect(try settings(try compile(try world.request(cell), world: world)).skipWebFetchPreflight == nil, "\(cell.name)")
        }
        for name in try Goldens.recordedNames().sorted() {
            let present = try Goldens.read(name).contains("skipWebFetchPreflight")
            #expect(present == name.contains("gateway"), "\(name): skipWebFetchPreflight \(present ? "present" : "absent")")
        }
    }

    /// The prefix's text holds no owner value: a proxy value full of shell metacharacters reaches agent Bash as data, never
    /// as code.
    @Test func proxyValueCannotInjectCode() throws {
        let world = try GoldenWorld()
        let r = try workspaceGatewayRequest(world)
        let marker = world.root.appending(path: "injected")
        let hostile = "http://x/\"$(touch \(marker.path))\"`touch \(marker.path)`';touch \(marker.path);'$HOME"
        var owner = world.baseEnvironment
        for name in ClaudeGatewayCompile.proxyNames + ClaudeGatewayCompile.noProxyNames { owner[name] = hostile }
        let spec = try compile(r, world: world, base: owner)
        let prefix = try #require(spec.environment["CLAUDE_CODE_SHELL_PREFIX"])
        #expect(!(try String(contentsOfFile: prefix, encoding: .utf8)).contains("touch"))
        let bash = try runPrefix(prefix, "printf '%s|%s' \"$HTTPS_PROXY\" \"$no_proxy\"", environment: spec.environment)
        #expect(bash.status == 0, "\(bash.err)")
        #expect(bash.out == hostile + "|" + hostile, "\(bash.out)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "nothing ran")
    }

    /// The gateway config dir is the agent's own, in the engine's run area (Ruling 63), the same for every gateway turn of the
    /// agent (so `--resume` keeps working), another agent's differs, it is never the owner's config dir, and it lies outside
    /// every place the turn can reach.
    @Test func configDirIsPerAgentAndStable() throws {
        let world = try GoldenWorld()
        let dir = try GatewayConfigDir.directory(paths: world.paths, agentId: world.eng.id).path
        #expect(dir == world.gatewayLaunch().configDir)
        #expect(dir == world.paths.runDir.appending(path: "gateway-config/\(world.eng.id)").path)
        #expect(dir != (try GatewayConfigDir.directory(paths: world.paths, agentId: "other-agent")).path)
        #expect(throws: GatewayConfigDir.Refusal.self) { try GatewayConfigDir.directory(paths: world.paths, agentId: "../x") }
        // Two turns, two tokens, one config dir; set on every gateway turn whatever the owner's environment holds.
        var owner = world.baseEnvironment
        owner["CLAUDE_CONFIG_DIR"] = world.userHome.appending(path: "owner-cc").path
        var second = try world.gatewayRequest()
        second.gateway?.token = GatewayToken.mint()
        let a = try compile(try world.gatewayRequest(), world: world, base: owner)
        let b = try compile(second, world: world, base: owner)
        #expect(a.environment["CLAUDE_CONFIG_DIR"] == dir && b.environment["CLAUDE_CONFIG_DIR"] == dir)
        #expect(a.environment["ANTHROPIC_API_KEY"] != b.environment["ANTHROPIC_API_KEY"])
        // The owner's own config dir (or a place in it), a relative path or one with `..` is refused.
        for bad in [owner["CLAUDE_CONFIG_DIR"]!, owner["CLAUDE_CONFIG_DIR"]! + "/agents/x", world.userHome.appending(path: ".claude").path,
                    "relative/cc", dir + "/../../x", dir + "/", "/x/it's"] {
            var r = try world.gatewayRequest()
            r.gateway?.configDir = bad
            #expect(throws: RuntimeCompileError.self, "\(bad)") { try compile(r, world: world, base: owner) }
        }
    }

    /// Ruling 63 (X1-39): the config dir lies outside every place the sandboxed turn can write or read, and the compiled
    /// settings deny Bash writes and reads to it and the Read/Edit/Write tools on it. A dir in the agent's home, its worktree,
    /// its Claude temp dir or the workspace (where the agent could plant settings or hooks) never compiles.
    @Test func configDirOutsideTheSandboxAndDenied() throws {
        let world = try GoldenWorld()
        let r = try world.gatewayRequest()
        let dir = try #require(r.gateway?.configDir)
        let scope = try #require(r.sandbox)
        for place in ClaudeRuntime.reachablePlaces(r) + scope.writable.map(\.path) + [scope.cwd.path] {
            #expect(!dir.hasPrefix(place + "/") && dir != place, "\(dir) is in \(place)")
        }
        let spec = try compile(r, world: world)
        let settingsPath = try #require(value(after: "--settings", in: spec.arguments))
        let file = try #require(spec.files.first { $0.path == settingsPath })
        let settings = try JSONDecoder().decode(ClaudeSettings.self, from: file.contents)
        let fs = try #require(settings.sandbox?.filesystem)
        #expect(fs.denyWrite?.contains(dir) == true && fs.denyRead?.contains(dir) == true)
        #expect(!(fs.allowWrite ?? []).contains { dir == $0 || dir.hasPrefix($0 + "/") }, "\(fs.allowWrite ?? [])")
        #expect(!(fs.allowRead ?? []).contains { dir == $0 || dir.hasPrefix($0 + "/") }, "\(fs.allowRead ?? [])")
        let deny = settings.permissions?.deny ?? []
        for tool in ["Read", "Edit", "Write"] {
            #expect(deny.contains("\(tool)(/\(dir))") && deny.contains("\(tool)(/\(dir)/**)"), "\(tool)")
        }
        // The data home stays a protected root as well (denyRead/denyWrite and the Read/Edit rules), as the owner's ~/.claude.
        #expect(fs.denyWrite?.contains(world.paths.home.path) == true && deny.contains("Edit(/\(world.paths.home.path)/**)"))
        // A subscription turn's settings are untouched (its golden is byte-identical).
        let plain = try compile(try world.request(ParityShapes.ambientAuthCell), world: world)
        #expect(!plain.files.contains { String(decoding: $0.contents, as: UTF8.self).contains("gateway-config") })
        // Agent-reachable places are refused.
        let refused = [world.layout.agentHome.appending(path: ".claude-gateway").path, world.ws.appending(path: "cc").path,
                       try #require(scope.claudeTmp).appending(path: "cc").path, scope.cwd.path]
        for bad in refused {
            var g = r
            g.gateway?.configDir = bad
            #expect(throws: RuntimeCompileError.self, "\(bad)") { try compile(g, world: world) }
        }
    }

    /// An `anthropic/<model>` route still runs as its alias, and the gateway serves the alias by its route: only the body's
    /// `model` field changes upstream.
    @Test func anthropicRouteRewritesModel() async throws {
        let world = try GoldenWorld()
        var r = try world.gatewayRequest(routed: [.deep])
        r.mode?.model = "opus"
        let spec = try compile(r, world: world)
        let sent = try #require(value(after: "--model", in: spec.arguments))
        #expect(sent == "brahma-deep")
        let rig = try ModelGatewayRig([ModelGatewayTests.ok])
        let token = rig.grant(aliases: [sent: .init(provider: "anthropic", model: "claude-opus-5-5")], passThrough: [])
        let response = try await rig.exchange(ModelGatewayTests.body(sent), token: token)
        #expect(response.status == 200, "\(response.text)")
        let upstream = try #require(rig.upstream.requests.first)
        #expect(String(decoding: upstream.body, as: UTF8.self) == ModelGatewayTests.body("claude-opus-5-5"))
    }

    /// Fail closed: a malformed launch never compiles — no base URL without a well-formed token, a gateway or deny proxy off
    /// loopback, the same port for both, an alias that is not `brahma-<class>`.
    @Test func malformedGatewayLaunchRefused() throws {
        let world = try GoldenWorld()
        let edits: [(String, (inout GatewayLaunch) -> Void)] = [
            ("token", { $0.token = GatewayToken(value: String(repeating: "A", count: 64)) }),
            ("short token", { $0.token = GatewayToken(value: "abc") }),
            ("remote base", { $0.baseURL = "https://api.anthropic.com/" }),
            ("no prefix", { $0.baseURL = "http://127.0.0.1:4100/" }),
            ("localhost base", { $0.baseURL = "http://localhost:4100/t/" }),
            ("port 0", { $0.baseURL = "http://127.0.0.1:0/t/" }),
            ("port 70000", { $0.baseURL = "http://127.0.0.1:70000/t/" }),
            ("remote proxy", { $0.claudeProxy = "http://proxy.example.com:3128" }),
            ("same port", { $0.claudeProxy = "http://127.0.0.1:4100" }),
            ("alias", { $0.aliases[.deep] = "claude-opus-5-5" }),
        ]
        for (label, edit) in edits {
            var r = try world.gatewayRequest()
            var g = try #require(r.gateway)
            edit(&g)
            r.gateway = g
            #expect(throws: RuntimeCompileError.self, "\(label)") { try compile(r, world: world) }
        }
        // `apply` on a launch whose environment was not compiled for the gateway refuses too.
        var plain = try compile(try world.request(ParityShapes.ambientAuthCell), world: world)
        #expect(throws: RuntimeCompileError.self) { try ClaudeGatewayCompile.apply(&plain, world.gatewayLaunch(), decisionModel: "sonnet") }
    }

    /// The aliases join the allowlist the audit and the validator read (Ruling 62), but an agent can never pin one: a pinned
    /// alias would reach Anthropic as is.
    @Test func aliasesAllowedButNeverPinned() {
        for c in ModelClass.allCases {
            let alias = GatewayLaunch.alias(c)
            #expect(ModelAllowlist.allows(alias) && ModelAllowlist.isGatewayAlias(alias))
            var i = ModeInputs()
            i.agentModel = alias
            #expect(ModePolicy.select(i).refusal != nil, "\(alias) pinned")
            let usage = TurnResult(isError: false, subtype: "success", text: "", costUSD: 0, apiErrorStatus: nil, sessionId: "s",
                                   modelsUsed: [alias])
            #expect(TurnAudit.findings(result: usage, initModel: alias, main: "sonnet", fallback: "sonnet", expectations: nil).isClean)
        }
        let other = TurnResult(isError: false, subtype: "success", text: "", costUSD: 0, apiErrorStatus: nil, sessionId: "s",
                               modelsUsed: ["brahma-x"])
        #expect(!TurnAudit.findings(result: other, initModel: nil, main: "sonnet", fallback: "sonnet", expectations: nil).isClean)
        #expect(!ModelAllowlist.allows("brahma-x"))
        // `claude`'s stderr note for an alias it does not know is never an infrastructure failure (Ruling 20).
        #expect(EngineHealth.classify(text: "[claude-code:unrecognized_model] brahma-standard", apiErrorStatus: nil) == .none)
    }
}

/// One CONNECT to the proxy on loopback; its reply head.
private func connectThrough(_ port: UInt16, _ request: String) throws -> String {
    let fd = socket(AF_INET, Int32(SOCK_STREAM), 0)
    guard fd >= 0 else { throw POSIXError(.EMFILE) }
    defer { close(fd) }
    var tv = timeval(tv_sec: 20, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard ok == 0 else { throw POSIXError(.ECONNREFUSED) }
    _ = request.withCString { write(fd, $0, strlen($0)) }
    var got = [UInt8]()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !String(decoding: got, as: UTF8.self).contains("\r\n\r\n") {
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { break }
        got += buffer[0..<n]
    }
    return String(decoding: got, as: UTF8.self)
}

/// The prefix run the way Claude Code runs `CLAUDE_CODE_SHELL_PREFIX`: `/bin/sh <prefix> <command>`.
private func runPrefix(_ prefix: String, _ command: String, environment: [String: String]) throws -> (status: Int32, out: String, err: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [prefix, command]
    p.environment = environment
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
}
