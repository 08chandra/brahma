import Foundation

/// A launch-time decision (Plan X1 Ruling 3): `allow` with its value, or `deny` with the reason the owner reads. Plan S's
/// `Decision<T>` lands under its own name later; this one lives in Billing/ so the two never clash. There is no third case and
/// no default: a caller that cannot decide denies with why.
public enum LaunchDecision<Value: Sendable>: Sendable {
    case allow(Value)
    case deny(String)

    /// The deny reason, or nil when allowed.
    public var denial: String? {
        if case .deny(let why) = self { return why }
        return nil
    }

    /// The allowed value, or nil when denied.
    public var allowed: Value? {
        if case .allow(let value) = self { return value }
        return nil
    }
}

extension LaunchDecision: Equatable where Value: Equatable {}

extension LaunchDecision where Value == Void {
    /// `allow(())`.
    public static var allowed: LaunchDecision<Void> { .allow(()) }

    /// Allowed exactly when `reason` is nil.
    public static func deny(unless reason: String?) -> LaunchDecision<Void> {
        reason.map { .deny($0) } ?? .allow(())
    }

    public var isAllowed: Bool { denial == nil }
}
