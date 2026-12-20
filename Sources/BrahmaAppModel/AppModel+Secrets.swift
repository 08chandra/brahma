import Foundation
import BrahmaCore
import BrahmaKeychain
import BrahmaService

extension AppModel {
    /// The banner when the app has no secret store (an engine sentence: `EngineLabels.noSecretStoreBanner`).
    public nonisolated static let noSecretStoreBanner = "Brahma can't read its secrets: no secret store is available in this app."

    /// Updates `secretsBanner`: the engine service's held secrets (`EngineStatusReport.secretsHeldNames`: its redactor is the
    /// one agents run under), then this app's own store's redactor (in-memory; counts the secrets only while held).
    public func refreshSecrets() {
        secretsBanner = engineSecretsHoldText ?? store.secretsHoldText() ?? engineAlertsText
            ?? (displayGatesUnread ? Self.displayGateUnreadBanner : nil)
    }

    /// Only a phone-alert credential can't be read: nothing is held, but no alert goes out until the owner loads it.
    nonisolated static let alertsUnreadBanner = "Brahma can't read the credentials for your phone alerts, so none are sent. Press Load secrets (macOS may ask you to allow it)."

    var engineAlertsText: String? {
        guard let names = engine?.report?.alertCredentialsUnread, !names.isEmpty else { return nil }
        return Self.alertsUnreadBanner
    }

    /// The service's hold, in the store's words (the names, never a value).
    var engineSecretsHoldText: String? {
        guard let names = engine?.report?.secretsHeldNames, !names.isEmpty else { return nil }
        return "Brahma's engine can't read: " + names.joined(separator: ", ") + ". Agents stay paused. Press Load secrets (macOS may ask you to allow it)."
    }

    /// The owner's explicit "Load secrets" (spike 3): the engine service reads every secret with the interactive store, so
    /// macOS may ask to allow access to `brahma` (Allow is enough: it stores the item again as its own, which each turn's
    /// `brahma mcp` reads too); then this app's own store reloads, and only when it still can't read them does the app read
    /// with its own interactive store (macOS may ask once more, for Brahma). That answer holds until the app quits and only
    /// affects what the app can hide in its own display: refused, the app goes on withholding what it can't check.
    static let secretsLoadInProgress = "Loading the secrets is already in progress. macOS may be waiting for you to answer its Keychain dialog."

    public func loadSecrets() async {
        // Review B5: one at a time (macOS may be waiting for the owner to answer a Keychain dialog).
        guard !secretsLoadRunning else {
            errorMessage = Self.secretsLoadInProgress
            return
        }
        secretsLoadRunning = true
        defer { secretsLoadRunning = false }
        if let engine, engine.isConnected {
            do { try await engine.loadSecrets() } catch {
                secretsBanner = "Brahma's engine still can't read its secrets: \(error)"
                return
            }
        }
        let store = self.store, quiet = self.secretVault
        _ = await Task.detached { try? store.reloadRedactorIfNeeded(vault: quiet, logFailures: false) }.value
        var result: (loaded: Int, failed: [(name: String, reason: String)])?
        if store.secretsHeld {
            guard let vault = ownerSecretVault else {
                secretsBanner = Self.noSecretStoreBanner
                return
            }
            result = await Task.detached { try? store.loadSecretsForDisplay(vault: vault) }.value
        }
        await refreshDisplayGates(force: true)
        refreshSecrets()
        if let result, !result.failed.isEmpty {
            secretsBanner = "Brahma still can't read: " + result.failed.map(\.name).joined(separator: ", ") + ". Agents stay paused."
        }
    }
}

extension PlatformSecretVault.Selection {
    /// The vault the app saves through: for the Keychain, `brahma` stores and removes (`HelperSecretVault`); a file store (a demo
    /// home) belongs to no program, so the app writes it itself.
    package func saving(through helper: OwnerHelper) -> any SecretVault {
        kind == .keychain ? HelperSecretVault(reading: vault, helper: helper) : vault
    }
}
