import Foundation

/// Plan G (spec §9): the display gate's pinned budgets (release build, asserted by `DisplayBenchTests` with
/// `BRAHMA_BENCH=1`). A budget missed by more than 2× stops the task for a controller ruling; the fix is the memo or the
/// needle list, never skipping the gate.
public enum DisplayBudgets {
    /// The 2000-row backlog projection, cold.
    public static let backlogColdMs = 50.0
    /// The same projection from the memo.
    public static let backlogWarmMs = 4.0
    public static let backlogRows = 2000
    /// A 200-line tail through `DisplayGate.lines`.
    public static let tailMs = 10.0
    public static let tailLines = 200
    /// One `DisplayGate` build for 50 stored values (the vault read excluded).
    public static let rebuildMs = 30.0
    public static let rebuildValues = 50
}
