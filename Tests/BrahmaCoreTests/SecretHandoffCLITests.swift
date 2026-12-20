import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaSafety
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
        // A stored hash that can't be read is neither: the service's words, with the way out.
        let hash = ownerPaths(owner.url).home.appending(path: "owner/keyhash").path
        try #require(chmod(hash, 0) == 0)
        let unread = #expect(throws: SecretError.self) { try Self.vault(owner.url).0.set(companyId: "c1", name: "A_KEY", value: "a-value-1234567") }
        #expect(unread?.message.contains("can't check the owner key: ") == true, "\(unread?.message ?? "")")
        #expect(unread?.message.contains("Open the Brahma app, or run brahma owner init in Terminal, and choose Allow if macOS asks.") == true)
        try #require(chmod(hash, 0o600) == 0)
        for name in TurnEnvironment.variables {
            var environment = cliEnvironment(home: owner.url)
            environment[name] = "a-turn"
            let why = OwnerHelper.run(.init(program: brahmaExecutableURL().path, arguments: SecretHandoff.arguments, environment: environment,
                                            input: try SecretHandoff(.set, scope: "c1", name: "A_KEY", value: "a-value-1234567").encoded(), timeout: 60))
            #expect(why?.contains("inside an agent turn") == true, "\(name): \(why ?? "stored")")
        }
        #expect(try FileVault(home: ownerPaths(owner.url).home).value(companyId: "c1", name: "A_KEY") == nil)
    }

    /// An agent's shell that unset every variable of its turn and made itself a terminal (`script`): `owner init`, which may put a
    /// question of macOS's on the owner's screen, and the handoff are both refused by ancestry (this process plays the turn).
    @Test func aTurnIsRefusedByItsAncestryToo() throws {
        let home = try tempDir(), paths = ownerPaths(home)
        let records = paths.runDir.appending(path: "turns", directoryHint: .isDirectory)
        let start = try #require(ProcessTable.entry(getpid())?.start)
        try TurnRecords.add(TurnRecord(leader: getpid(), leaderStart: start, since: start, machMarker: nil), agentId: "agent-1", in: records)
        #expect(try initOwnerKey(home: home) != 0); #expect(!OwnerKey.exists(paths: paths))
        let (vault, stored) = Self.vault(home)
        let refused = #expect(throws: SecretError.self) { try vault.set(companyId: "c1", name: "A_KEY", value: "a-value-1234567") }
        #expect(refused?.message.contains("inside an agent turn") == true, "\(refused?.message ?? "")")
        #expect(try stored.value(companyId: "c1", name: "A_KEY") == nil)
        // Without the turn the same shell makes the key.
        try FileManager.default.removeItem(at: records)
        #expect(try initOwnerKey(home: home) == 0)
        try vault.set(companyId: "c1", name: "A_KEY", value: "a-value-1234567")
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
