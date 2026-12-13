import Foundation

/// Spec §10 row 8 (3), Plan X8 Task 11: the PR first-push CI pass rate — the landings whose first push's checks all passed,
/// over the landings with a judged first push, with its denominator (target ≥ 90%). A first push is judged once, by `PRStep`,
/// on the commit the landing first pushed: failed when any check run on it concluded failing; passed when GitHub reports the
/// PR `clean`, when every check run on it is green, or when the PR merged with that commit as its head. "Required" is
/// GitHub's word and X8 reads no branch protection, so a failing check that is not required counts as failed (conservative).
/// X6a's `measure` reports this row once it is on this tree (Ruling X8-56 requested); until then `Store.prFirstPushPassRate`.
public struct PRFirstPushPassRate: Equatable, Sendable {
    /// The spec's target.
    public static let target = 0.9

    public var passed: Int
    /// Landings with a judged first push (the denominator).
    public var total: Int

    public init(passed: Int, total: Int) { self.passed = passed; self.total = total }

    /// Nil with no judged landing (never a made-up 0% or 100%).
    public var rate: Double? { total == 0 ? nil : Double(passed) / Double(total) }

    /// `PR first-push CI pass rate: 9/10 (90%), target ≥ 90%`; `n/a (n = 0)` with none.
    public var line: String {
        guard let rate else { return "PR first-push CI pass rate: n/a (n = 0), target ≥ 90%" }
        return "PR first-push CI pass rate: \(passed)/\(total) (\(Int((rate * 100).rounded(.down)))%), target ≥ 90%"
    }
}
