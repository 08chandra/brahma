import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// The real `brahma network <company> close` and `open`, and the hook of a closed turn as claude starts it.
@Suite(.scratch, .processTier) struct ClosedNetworkCommandTests {
    @Test func closeAndOpen() throws {
        let h = try CLIGateHome()
        func closed() throws -> Bool { try #require(try h.store.company(id: h.company.id)).networkClosed }
        // The network stands right under the company's name.
        #expect(try h.run(["network", "acme"]).stdout.hasPrefix("Acme\nNetwork: open\n"))
        var r = try h.run(["network", "acme", "close"])
        #expect(try r.status == 0 && r.stdout.contains("Network: closed.") && r.stdout.contains("brahma network <company> open") && closed(), "\(r)")
        #expect(!r.stdout.contains("registry.npmjs.org") && !r.stdout.contains("Grants that still open a host"))
        // Managed settings for claude keep its turns from counting as closed; the command says so, for a closed company only.
        #expect(r.stdout.contains("managed settings") == Doctor.hasManagedSettings(configDir: h.owner.url))
        let config = h.owner.url.appending(path: "claude-config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: config.appending(path: "remote-settings.json"))
        r = try planOBrahma(["network", "acme"], home: h.owner.url, env: ["CLAUDE_CONFIG_DIR": config.path])
        #expect(r.status == 0 && r.stdout.contains("\nThis Mac has managed settings for Claude Code, an administrator's or your organization's. "), "\(r)")
        // One role is not Sandboxed: its turns are not closed, and the command says so.
        #expect(!r.stdout.contains("are not closed"))
        #expect(try h.run(["company", "profile", "acme", "workspace", "--role", "engineer"]).status == 0)
        r = try h.run(["network", "acme"])
        #expect(r.stdout.hasPrefix("Acme\nNetwork: closed."), "\(r)")
        #expect(r.stdout.contains("\nTurns on Workspace or Full are not closed.\n") && r.stdout.contains("engineer: workspace"), "\(r)")
        // The grants that still open a host are named.
        _ = try CompanyTools(store: h.store, companyId: h.company.id, agentId: h.agent.id)
            .call(name: "request_access", arguments: ["kind": .string("network_domain"), "value": .string("api.example.com"), "reason": .string("I need it")])
        let ask = try #require(try h.store.asks(companyId: h.company.id).last { $0.kind == .grant })
        let grant = try h.store.approveAccess(askId: ask.id, scope: .company, duration: .always, note: "ok", owner: .test)
        r = try h.run(["network", "acme"])
        #expect(r.stdout.contains("Grants that still open a host") && r.stdout.contains("  \(grant.ref) api.example.com"), "\(r)")
        r = try h.run(["network", "acme", "open"])
        #expect(try r.status == 0 && r.stdout.contains("Network: open") && r.stdout.contains("registry.npmjs.org (default)") && !closed(), "\(r)")
        for words in [["close", "--web"], ["closed"], ["close", "now"]] {
            r = try h.run(["network", "acme"] + words)
            #expect(try r.status != 0 && !closed(), "\(words): \(r)")
        }
    }

    @Test(arguments: [true, false]) func theHookOfATurn(_ closed: Bool) throws {
        let h = try CLIGateHome()
        let hook = TaintPolicy.postToolHook(executable: brahmaExecutableURL().path, database: ownerPaths(h.owner.url).database.path, agentId: h.agent.id, closed: closed)
        let (process, input) = (Process(), Pipe())
        process.executableURL = URL(fileURLWithPath: hook.command)
        process.arguments = hook.args
        process.environment = cliEnvironment(home: h.owner.url)
        process.standardInput = input
        try process.run()
        feedChildInput(input, HookCallsTests.bash("npm test && git add -A"))
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(try #require(try h.store.agent(id: h.agent.id)).sessionTainted == !closed)
    }
}
