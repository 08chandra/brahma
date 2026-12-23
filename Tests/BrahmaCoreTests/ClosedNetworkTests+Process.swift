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
        #expect(try h.run(["network", "acme"]).stdout.contains("Network: open"))
        var r = try h.run(["network", "acme", "close"])
        #expect(try r.status == 0 && r.stdout.contains("Network: closed.") && r.stdout.contains("brahma network <company> open") && closed(), "\(r)")
        #expect(!r.stdout.contains("registry.npmjs.org"))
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
