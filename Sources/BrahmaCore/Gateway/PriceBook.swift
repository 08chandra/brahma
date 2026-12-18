import Foundation

/// One model's price in USD per million tokens. An unset cache-read rate is the input rate; an unset cache-write rate is
/// `unsetCacheWriteFactor` × input, and a write is never metered below the input rate (Ruling 37).
public struct Price: Codable, Equatable, Sendable {
    /// What an unset cache-write rate is, as a multiple of input: the highest write rate any supported provider documents
    /// (OpenAI's 12-hour write, 2.5×; Anthropic's 1-hour write is 2×), because the usage does not say which TTL was written.
    /// An upper bound (Ruling 37): a cap trips early, never late.
    static let unsetCacheWriteFactor = 2.5

    public var inPerMTok: Double
    public var outPerMTok: Double
    public var cacheReadPerMTok: Double?
    public var cacheWritePerMTok: Double?

    public init(inPerMTok: Double, outPerMTok: Double, cacheReadPerMTok: Double?, cacheWritePerMTok: Double?) {
        self.inPerMTok = inPerMTok; self.outPerMTok = outPerMTok
        self.cacheReadPerMTok = cacheReadPerMTok; self.cacheWritePerMTok = cacheWritePerMTok
    }

    /// The cache-read rate in force (the input rate when unset).
    public var cacheReadRate: Double { cacheReadPerMTok ?? inPerMTok }
    /// The cache-write rate in force: the set rate, `unsetCacheWriteFactor` × input when unset, and never below the input rate
    /// (a write metered cheaper than the input it replaces would under-count).
    public var cacheWriteRate: Double { max(cacheWritePerMTok ?? inPerMTok * Self.unsetCacheWriteFactor, inPerMTok) }

    /// What `u` costs in USD.
    public func cost(_ u: GatewayUsage) -> Double {
        (Double(u.inputTokens) * inPerMTok + Double(u.outputTokens) * outPerMTok + Double(u.cacheReadTokens) * cacheReadRate
            + Double(u.cacheWriteTokens) * cacheWriteRate) / 1_000_000
    }
}

/// The prices the gateway meters with (Plan X1 Task 6): rows pinned in code, overridden by the owner's rows (`priceRow`,
/// `brahma settings model-price`). A lookup is by the exact `<provider>/<model>` key: no prefix, alias or wildcard matching, so
/// a model with no row is unpriced and the gateway refuses it (spec §8.2.3, fail closed).
public struct PriceBook: Sendable {
    /// The as-of date of the pinned rows' source, the `claude-api` skill's pricing reference (Ruling 36); the doctor shows it.
    public static let pinnedOn = "2026-10-06"

    /// Keyed `<provider>/<model>`. The Anthropic models `ModelAllowlist.models` resolves to, by full id (X1-0), at that
    /// reference's first-party rates. No OpenAI-compatible model is pinned: the owner prices those (Ruling 36).
    ///
    /// The pinned values are upper bounds (Ruling 37). The meter guards dollar caps, so a price that is too low fails open (a
    /// company spends past its cap) and one that is too high fails closed (a cap trips early). So the cache-write rate is the
    /// 1-hour rate (2× input), never the 5-minute one (1.25×), because the usage does not say which TTL was written. A tiered
    /// model is pinned at its highest tier: Haiku 5.5 is at its rates for prompts above 100K tokens ($0.50 / $2.50), and its
    /// cache rates are derived from that input rate. Cache reads are the reference's stated rates: 0.05× input on Opus 5.5,
    /// $0.20 on Sonnet 5.5, and 0.1× input otherwise. Exact tiering can come later with a tiered `Price`.
    public static let pinned: [String: Price] = [
        "anthropic/claude-opus-5-5": Price(inPerMTok: 4, outPerMTok: 20, cacheReadPerMTok: 0.20, cacheWritePerMTok: 8),
        "anthropic/claude-sonnet-5-5": Price(inPerMTok: 2, outPerMTok: 10, cacheReadPerMTok: 0.20, cacheWritePerMTok: 4),
        "anthropic/claude-haiku-5-5": Price(inPerMTok: 0.50, outPerMTok: 2.50, cacheReadPerMTok: 0.05, cacheWritePerMTok: 1),
    ]

    private let table: [String: Price]

    /// The pinned rows with every owner row laid over them. An owner row `refusal(for:)` refuses (one tampered into the
    /// database) leaves its key unpriced, never priced by the pinned row it replaced: the gateway refuses the model with a reason.
    public init(owner: [PriceRow]) {
        var table = Self.pinned
        for row in owner { table[Self.key(provider: row.provider, model: row.model)] = Self.price(for: row) }
        self.table = table
    }

    /// The price an owner row meters at, or nil when the row is refused (`refusal(for:)`). A cache rate the row leaves unset is
    /// the pinned row's for that key (Ruling 38: overriding the input and output prices never lowers a pinned cache rate), or
    /// unset when no row is pinned (then read at the input rate, written at `Price.unsetCacheWriteFactor` × input).
    public static func price(for row: PriceRow) -> Price? {
        guard refusal(for: row) == nil else { return nil }
        let pinned = Self.pinned[key(provider: row.provider, model: row.model)]
        return Price(inPerMTok: row.inPerMTok, outPerMTok: row.outPerMTok,
                     cacheReadPerMTok: row.cacheReadPerMTok ?? pinned?.cacheReadPerMTok,
                     cacheWritePerMTok: row.cacheWritePerMTok ?? pinned?.cacheWritePerMTok)
    }

    public static func key(provider: String, model: String) -> String { "\(provider)/\(model)" }

    /// The price of exactly this provider's model, or nil when it is unpriced.
    public func price(provider: String, model: String) -> Price? {
        guard !provider.isEmpty, !model.isEmpty else { return nil }
        return table[Self.key(provider: provider, model: model)]
    }

    /// Why the owner may not set `row`, or nil: the one price rule, enforced by `Store.setPriceRow` and by `init(owner:)`. Every rate is finite and not negative; zero is only for a provider whose adapter
    /// is `local`, which X1 does not have (X1b), so a zero rate is refused for every provider (Ruling 36). A cache-write rate is
    /// never below the input rate (Ruling 37: a write metered cheaper than input would under-count).
    public static func refusal(for row: PriceRow) -> String? {
        let rates = [row.inPerMTok, row.outPerMTok] + [row.cacheReadPerMTok, row.cacheWritePerMTok].compactMap { $0 }
        guard rates.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return "prices must be finite and zero or more dollars per million tokens"
        }
        guard rates.allSatisfy({ $0 > 0 }) else { return "zero prices are only for local providers" }
        if let write = row.cacheWritePerMTok, write < row.inPerMTok { return "the cache-write price must be at least the input price" }
        return nil
    }
}
