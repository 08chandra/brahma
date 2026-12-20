import Foundation

/// What the owner reads when another engine holds this data home's engine lock (final review F5, F9): one wording for the
/// boot window, the banner, Settings and the menu bar. The holder may be `brahma run` in a terminal, an owner command that
/// stopped the engine for its own work (a restore), or an older Brahma app that still runs its engine in-process; the lock
/// does not say which, so the text names all three and never only `brahma run`.
///
/// Engine literals (`Shown.engine` takes no `String`), so the holders' clause is written out in each; the tests hold every
/// one of them to `holders`.
public enum EngineHeldText {
    /// Who may hold the lock, as a clause.
    public static let holders = "brahma run in a terminal, an owner command such as a restore, or an older Brahma app that is still open"
    /// The boot window: the store could not be opened or updated because the lock is held.
    public static let boot = "Another Brahma engine is using this data: \(holders). Quit it, then open Brahma again."
    /// The banner while the service waits for the lock.
    public static let banner: Shown = .engine("Another Brahma engine is using this data (brahma run in a terminal, an owner command such as a restore, or an older Brahma app that is still open). Brahma shows live state and your messages still go through; scheduling happens there. The engine service takes over when it stops.")
    /// Settings' state line.
    public static func state(pid: Int32?) -> Shown {
        if let pid {
            return .engine("Waiting for another Brahma engine to stop (pid \(Int(pid))): brahma run in a terminal, an owner command such as a restore, or an older Brahma app that is still open")
        }
        return .engine("Waiting for another Brahma engine to stop: brahma run in a terminal, an owner command such as a restore, or an older Brahma app that is still open")
    }
    /// The menu bar's line.
    public static let menu = "Engine: another Brahma engine runs (brahma run, an owner command, or an older app)"
}
