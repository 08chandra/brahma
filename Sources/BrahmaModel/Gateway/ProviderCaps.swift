import Foundation
import BrahmaSafety
import BrahmaFoundation

/// A company's spend caps for one provider, in USD (`providerCap`, `"vX1-gateway"`). The day and month are the owner's
/// calendar (`SpendPeriod`).
public struct ProviderCaps: Codable, Equatable, Sendable {
    public var monthlyUSD: Double
    public var dailyUSD: Double

    /// The daily cap when none is given: monthly ÷ 20.
    public static let defaultDailyDivisor: Double = 20

    public init(monthlyUSD: Double, dailyUSD: Double? = nil) {
        self.monthlyUSD = monthlyUSD
        self.dailyUSD = dailyUSD ?? monthlyUSD / Self.defaultDailyDivisor
    }
}

/// A spend window in the owner's time zone.
public enum SpendPeriod: String, Codable, Sendable, CaseIterable {
    case day, month
}

/// A company's standing with one provider's caps (`Store.providerSpendState`).
public enum ProviderSpendState: Equatable, Sendable {
    case open
    case unknownProvider
    /// No caps: the gateway refuses every request (uncapped spend is never allowed).
    case noCaps
    /// A cap reached: `spentUSD` of `capUSD` this `period`, until `resetsAt` (the period's end, owner's calendar).
    case reached(period: SpendPeriod, spentUSD: Double, capUSD: Double, resetsAt: Date)

    /// The owner's text, or nil when open: `<provider> daily cap reached ($x of $y); resets <time>`.
    public func reason(provider: String, companySlug: String, timeZone: TimeZone) -> String? {
        switch self {
        case .open:
            return nil
        case .unknownProvider:
            return "provider \(provider) is not configured (brahma providers)"
        case .noCaps:
            return "no cap set for \(provider): brahma billing \(companySlug) caps \(provider) --monthly-cap <usd>"
        case .reached(let period, let spent, let cap, let resets):
            return "\(provider) \(period == .day ? "daily" : "monthly") cap reached ($\(Self.money(spent)) of $\(Self.money(cap))); "
                + "resets \(Self.time(resets, zone: timeZone))"
        }
    }

    /// When a reached cap reopens; nil otherwise.
    public var resetsAt: Date? {
        if case .reached(_, _, _, let at) = self { return at }
        return nil
    }

    static func money(_ v: Double) -> String { String(format: "%.2f", v) }

    static func time(_ d: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}
