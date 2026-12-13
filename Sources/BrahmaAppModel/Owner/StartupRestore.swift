import Foundation
import BrahmaCore

public enum StartupRestoreError: Error, Equatable, CustomStringConvertible {
    /// No snapshot passes its integrity check.
    case noSnapshot
    public var description: String { "No snapshot passes its integrity check." } // not drawn: CustomStringConvertible for logs
}

/// Fix round 1 (I-3; Ruling FW-29b follow-up (b)): the app's start-up error restore — the newest snapshot that passes its
/// integrity check, restored with a redactor built from the app's secret vault (`BackupService.purgeRedactor`), so purged
/// names' redacted spellings are scrubbed like the CLI's and the main app's restore do. Without a vault (none could be
/// resolved) the restore runs all the same and its note says the redacted spelling was not scrubbed.
public enum StartupRestore {
    public struct Outcome: Equatable, Sendable {
        var snapshotName: String
        var warnings: [String]
        /// Whether a redactor was built (false: the note names the residual).
        public var redactorBuilt: Bool
    }

    public static func restoreLatest(paths: BrahmaPaths, vault: (any SecretVault)?) throws -> Outcome {
        let service = BackupService(paths: paths)
        guard let latest = service.latestGood() else { throw StartupRestoreError.noSnapshot }
        // B9 (Ruling S-c1, S5 fix 3): the store never opened, so nothing installed the tools the restore's git needs.
        _ = service.installRestoreTools(paths: paths, snapshot: latest.url)
        let redactor = BackupService.purgeRedactor(database: paths.database, vault: vault)
        let outcome = try service.restore(try service.planRestore(snapshot: latest.url), redactor: redactor)
        return Outcome(snapshotName: latest.name, warnings: outcome.warnings, redactorBuilt: redactor != nil)
    }
}
