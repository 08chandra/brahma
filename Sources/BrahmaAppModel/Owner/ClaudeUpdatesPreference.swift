import Foundation
import BrahmaCore

extension AppModel {
    /// Reads the owner's hold on claude updates and the tested/installed line (Plan S Task S7c, B17), off the main actor: two
    /// single-row reads and a `stat` of the installed CLI; its `--version` runs only when the build changed.
    func refreshClaudeUpdates() async {
        let store = self.store
        let cached = claudeVersionCache
        let read = await Task.detached(operation: { () -> (held: Bool, line: String, cache: (cliKey: String, version: String?)?) in
            // The toggle shows a hold that cannot be read as off (a display, S7c fix round 1, M2); the `--version` run holds on it.
            let held: Bool
            do { held = try store.holdClaudeUpdates() } catch { held = false }
            // The CLI the engine runs (`ToolPaths`, installed when the engine's tools were located); unknown before that.
            let fingerprint = try? CLIFingerprint.of(claudePath: "claude")
            var cache = cached
            if let fingerprint, cache?.cliKey != fingerprint.key {
                let version = await Doctor.cliVersion(claudePath: fingerprint.realPath, exec: Doctor.exec(holdClaudeUpdates: store.holdClaudeUpdatesForSpawn()))
                cache = (fingerprint.key, version)
            }
            let installed = fingerprint.map { (cliKey: $0.key, cliVersion: cache?.version) }
            let item = ClaudeBuildHold.doctorItem(tested: store.testedClaude(), installed: installed, held: held)
            return (held, item.detail, cache)
        }).value
        claudeVersionCache = read.cache
        if read.held != holdClaudeUpdates { holdClaudeUpdates = read.held }
        if read.line != claudeBuildLine { claudeBuildLine = read.line }
    }

    /// Writes the hold through the store, like `preventSleep`; the engine reads it at its next turn.
    public func setHoldClaudeUpdates(_ on: Bool) async {
        let store = self.store
        do {
            try await Task.detached { try store.setHoldClaudeUpdates(on) }.value
            holdClaudeUpdates = on
            await refreshClaudeUpdates()
        } catch {
            report(error)
        }
    }
}
