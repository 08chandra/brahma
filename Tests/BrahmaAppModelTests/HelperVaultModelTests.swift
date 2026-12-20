import Testing
import Foundation
@testable import BrahmaKeychain
@testable import BrahmaCore
@testable import BrahmaAppModel
import BrahmaService

/// Settings over the app's vault (`HelperSecretVault`): what its owner sees when the bundled `brahma` can't do it.
@MainActor @Suite(.scratch) struct HelperVaultModelTests {
    /// A failed save returns false (the forms then keep what was typed) with the helper's reason; a test alert is sent by the
    /// helper, so the app reads no credential for it.
    @Test func aFailureIsSaidAndTheTestAlertIsTheHelpers() async throws {
        let w = try await WorkWorld.make(), settings = w.model.settings
        let answer = Answer()
        let helper = OwnerHelper(program: URL(fileURLWithPath: "/usr/bin/true"), paths: w.model.paths, environment: [:]) { answer.take($0) }
        settings.vault = HelperSecretVault(reading: UnavailableVault(), helper: helper)
        await settings.reload()
        answer.why = "the owner key is missing"
        #expect(!(await settings.setPushNtfy(topic: "alerts", server: "", token: "tk_abcdef123")))
        #expect(settings.error?.contains("the owner key is missing") == true)
        var form = SecretsForm()
        form.name = "A_KEY"; form.value = "a-value-1234567"
        #expect(!(await settings.addSecret(form)))
        #expect(settings.error?.contains("the owner key is missing") == true)
        #expect(try w.store.secrets(companyId: w.company.id).isEmpty); #expect(try w.store.ownerPrefs().pushProvider == nil)
        await settings.sendTestPush()
        #expect(settings.error == "the owner key is missing" && answer.arguments.last == ["push", "test"])
        answer.why = nil
        await settings.sendTestPush()
        #expect(settings.error == nil && settings.message == "Test alert sent.")
    }

    /// Only the Keychain's items belong to a program: a demo home's file store is written by the app itself.
    @Test func onlyTheKeychainGoesThroughTheHelper() throws {
        let paths = BrahmaPaths(home: try tempDir(), workspaces: try tempDir())
        let helper = OwnerHelper(program: nil, paths: paths, environment: [:]) { _ in nil }
        func saving(_ kind: PlatformSecretVault.Kind) -> any SecretVault {
            PlatformSecretVault.Selection(vault: MemoryVault(), kind: kind, warning: nil).saving(through: helper)
        }
        #expect(saving(.keychain) is HelperSecretVault); #expect(saving(.keychain).nonInteractive() is HelperSecretVault)
        #expect(saving(.file) is MemoryVault)
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var _why: String?, _arguments: [[String]] = []
        var why: String? { get { lock.withLock { _why } } set { lock.withLock { _why = newValue } } }
        var arguments: [[String]] { lock.withLock { _arguments } }
        func take(_ launch: OwnerHelper.Launch) -> String? { lock.withLock { _arguments.append(launch.arguments); return _why } }
    }
}
