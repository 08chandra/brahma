import Foundation
import Testing
import BrahmaCore
@testable import BrahmaService
import BrahmaTestSupport

/// The app's saves with the built `brahma` as the helper, on a file store (`SecretHandoff`, `OwnerHelper`).
@Suite(.scratch, .processTier) struct SecretHandoffCLITests {
    private static func vault(_ home: URL) -> (HelperSecretVault, FileVault) {
        let stored = FileVault(home: ownerPaths(home).home)
        let helper = OwnerHelper(program: brahmaExecutableURL(), paths: ownerPaths(home), environment: cliEnvironment(home: home))
        return (HelperSecretVault(reading: stored, helper: helper), stored)
    }

    @Test func theBuiltHelperStoresAndRemoves() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        let (vault, stored) = Self.vault(owner.url)
        // More than a pipe holds, and no plain ASCII.
        let long = String(repeating: "välue\n\"", count: 30_000)
        for value in ["a-value-1234567", long] {
            try vault.set(companyId: "c1", name: "A_KEY", value: value)
            #expect(try stored.value(companyId: "c1", name: "A_KEY") == value)
        }
        let refused = #expect(throws: SecretError.self) { try vault.set(companyId: "c1", name: "PATH", value: "a-value-1234567") }
        #expect(refused?.message.contains("reserved") == true, "\(refused?.message ?? "")")
        try vault.delete(companyId: "c1", name: "A_KEY")
        #expect(try stored.value(companyId: "c1", name: "A_KEY") == nil)
        let alert = #expect(throws: WorkError.self) { try vault.sendTestAlert() }
        #expect(alert?.message == PushError.notConfigured.description)
    }

    /// The CLI's owner checks: no owner key, or a turn's environment, and nothing is stored.
    @Test func theOwnerChecksHold() throws {
        let bare = try tempDir()
        let (vault, stored) = Self.vault(bare)
        let refused = #expect(throws: SecretError.self) { try vault.set(companyId: "c1", name: "A_KEY", value: "a-value-1234567") }
        #expect(refused?.message.contains("owner key missing") == true, "\(refused?.message ?? "")")
        #expect(try stored.value(companyId: "c1", name: "A_KEY") == nil)

        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        var environment = cliEnvironment(home: owner.url)
        environment["BRAHMA_AGENT_ID"] = "agent-1"
        let why = OwnerHelper.run(.init(program: brahmaExecutableURL().path, arguments: SecretHandoff.arguments, environment: environment,
                                        input: try SecretHandoff(.set, scope: "c1", name: "A_KEY", value: "a-value-1234567").encoded(), timeout: 60))
        #expect(why?.isEmpty == false && why?.contains("a-value") == false, "\(why ?? "stored")")
        #expect(try FileVault(home: ownerPaths(owner.url).home).value(companyId: "c1", name: "A_KEY") == nil)
    }

    /// Bounded in time, and a helper that never reads its input holds nothing up.
    @Test func aHelperThatHangsIsEnded() {
        let began = AwakeTime.now
        let why = OwnerHelper.run(.init(program: "/bin/sleep", arguments: ["60"], environment: [:], input: Data(count: 500_000), timeout: 1))
        #expect(why == "brahma did not finish within 1 seconds", "\(why ?? "no failure")")
        #expect(OwnerHelper.run(.init(program: "/usr/bin/false", arguments: [], environment: [:], input: Data(count: 500_000), timeout: 60))
                == "brahma ended with status 1")
        #expect(AwakeTime.now - began < .seconds(30))
    }

    @Test func theEntryIsNotInTheHelp() throws {
        let p = Process(), out = Pipe()
        p.executableURL = brahmaExecutableURL()
        p.arguments = ["secret", "--help"]
        p.environment = cliEnvironment(home: try tempDir())
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(p, limit: TestReap.runLimit)
        #expect(text.contains("provide") && !text.contains("handoff"), "\(text)")
    }
}
