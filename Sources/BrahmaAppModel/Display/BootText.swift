import Foundation
import BrahmaCore

/// What failed at boot (`AppDelegate.makeBoot`), for the startup error screen. Its texts are drawn only through `BootText`
/// (fields internal), and `BootError(` is made only in `AppDelegate.swift` (`FinalFixWaveGTests.bootTextIsTheStartupPathOnly`).
public struct BootError: Error, Sendable {
    let path: String
    let message: String
    /// The first row of a failed `PRAGMA integrity_check`: the database was not opened (the view offers a restore).
    let integrityProblem: String?
    /// DB1-R16 wave: the database's schema is not this build's (a newer Brahma wrote it, or a migration is pending this process
    /// does not run): the view offers to stop the agents another engine still runs (`EmergencyStop.signalWithoutDatabase`).
    public let schemaMismatch: Bool

    public init(path: String, message: String, integrityProblem: String? = nil, schemaMismatch: Bool = false) {
        self.path = path; self.message = message; self.integrityProblem = integrityProblem; self.schemaMismatch = schemaMismatch
    }

    public var hasIntegrityProblem: Bool { integrityProblem != nil }
}

/// Plan G11: the startup error screen's text. It is drawn before any store opens, so no stored value can be read (the vault
/// lists names from the database that failed to open): the text is marked and line-capped, with no values to withhold.
/// Final fix wave (should-fix 5): nothing but the startup error path can mint a `Shown` under this no-values gate: the
/// `String` form is private, and every public entry takes a `BootError`, the restore's own outcome or engine numbers.
public enum BootText {
    private static func line(_ s: String, max: Int = 600) -> Shown { DisplayGate.noStoredValues().line(s, max: max) }

    /// The failed path.
    public static func path(_ error: BootError) -> Shown { line(error.path) }
    /// The integrity check's first row, else the error.
    public static func detail(_ error: BootError) -> Shown { line(error.integrityProblem ?? error.message) }

    /// The boot window's question (review B1): engine words, a program path and a build stamp, no stored value.
    public static func choice(_ choice: BootChoice) -> Shown { line(choice.question) }

    /// The restore's result as drawn.
    public enum Restore: Equatable, Sendable {
        case restored(Shown)
        case failed(Shown)
    }

    /// Restores the latest good backup (`StartupRestore.restoreLatest`) and says what happened.
    public static func restoreLatest(paths: BrahmaPaths, vault: (any SecretVault)?) -> Restore {
        do {
            let outcome = try StartupRestore.restoreLatest(paths: paths, vault: vault)
            return .restored(line("Restored from " + outcome.gatedSnapshotName.raw
                                  + ". Your previous database was kept next to it as brahma.sqlite.pre-restore-…"))
        } catch {
            return .failed(line("\(error)"))
        }
    }

    /// The emergency stop without a database (`EmergencyStop.signalWithoutDatabase`): engine words and numbers only.
    public static func stopped(enginePid: Int32?, signalled: Int) -> Shown {
        if let enginePid {
            return .engine("Asked the running engine (pid \(Int(enginePid))) to quit. Signalled \(signalled) turn, check or merge process group(s). Nothing keeps them stopped: open the Brahma build that matches this database to stop for good.")
        }
        return .engine("No running engine found. Signalled \(signalled) turn, check or merge process group(s). Nothing keeps them stopped: open the Brahma build that matches this database to stop for good.")
    }
}
