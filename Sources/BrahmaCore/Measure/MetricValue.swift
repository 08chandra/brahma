import Foundation

/// Plan X6a Task 1 (spec §8.6.2): what `brahma measure` reads and prints. Every number carries its numerator, its denominator
/// and its basis; a rate over fewer than `MetricValue.minEvents` events is `insufficient`, never a percentage; a metric whose
/// source does not exist yet is `notApplicable` with the reason. Read-only: nothing here writes, schedules or decides.

public enum MeasureError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    case notFound(String)
    public var description: String {
        switch self {
        case .invalid(let why), .notFound(let why): return why
        }
    }
}

/// The measuring window: `since` (inclusive) to `until` (inclusive).
public struct MeasureWindow: Codable, Equatable, Sendable {
    public var since: Date
    public var until: Date

    /// The default window: the last 28 days.
    public static let defaultDays = 28

    public init(since: Date, until: Date) { self.since = since; self.until = until }

    public func contains(_ date: Date) -> Bool { date >= since && date <= until }

    /// `nil` → the last `defaultDays` days; `all` → since the company was created; `YYYY-MM-DD` → from the start of that day in
    /// the owner's time zone. A date after `now`, or anything else, is refused with the accepted forms.
    public static func parse(_ since: String?, now: Date, companyCreated: Date, tz: TimeZone) throws -> MeasureWindow {
        guard let raw = since?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return MeasureWindow(since: now.addingTimeInterval(-Double(defaultDays) * 86_400), until: now)
        }
        if raw.lowercased() == "all" { return MeasureWindow(since: min(companyCreated, now), until: now) }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
            throw MeasureError.invalid("--since takes a date as YYYY-MM-DD, or all (got \(String(raw.prefix(40))))")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let components = DateComponents(year: y, month: m, day: d)
        guard components.isValidDate(in: calendar), let start = calendar.date(from: components) else {
            throw MeasureError.invalid("--since takes a date as YYYY-MM-DD, or all (got \(String(raw.prefix(40))))")
        }
        guard start <= now else { throw MeasureError.invalid("--since \(raw) is in the future") }
        return MeasureWindow(since: start, until: now)
    }
}

/// A metric's stable id (JSON key and CLI name). Open: later plans add rows (`MetricValue` is the extension point).
public struct MetricId: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static let greenMain = MetricId("greenMain")
    public static let revertRate = MetricId("revertRate")
    public static let reviewCatch = MetricId("reviewCatch")
    public static let escapeRate = MetricId("escapeRate")
    public static let usagePerLanded = MetricId("usagePerLanded")
    public static let ownerTouches = MetricId("ownerTouches")
    public static let firstPass = MetricId("firstPass")
    public static let queueHealth = MetricId("queueHealth")
    public static let safety = MetricId("safety")
    public static let nonCode = MetricId("nonCode")
    public static let modelRanking = MetricId("modelRanking")
    public static let idleActionable = MetricId("idleActionable")
    /// Spec §10 row 8 (3), Plan X8 Task 11 (Ruling X8-56): the PR first-push CI pass rate.
    public static let prFirstPushPassRate = MetricId("prFirstPushPassRate")

    /// Spec §8.6.1's metrics, in report order.
    public static let spec: [MetricId] = [
        .greenMain, .revertRate, .reviewCatch, .escapeRate, .usagePerLanded, .ownerTouches, .firstPass, .queueHealth, .safety,
        .nonCode, .modelRanking, .idleActionable,
    ]
}

public enum MetricUnit: String, Codable, Equatable, Sendable {
    /// numerator ÷ denominator, shown as a percentage.
    case ratio
    /// numerator dollars over denominator landed items.
    case usd
    /// a count (numerator); never insufficient.
    case count
    /// a duration statistic in seconds (numerator) over n events (denominator).
    case seconds
    /// numerator (a count or an amount) over denominator landed items: `0.25 per landed item (5/20)` (Plan X6a Task 5).
    case perItem
    /// a detail line with no number of its own (why a landing was not green, which item escaped): `display` is its basis.
    case note
}

public enum MetricStatus: Codable, Equatable, Sendable {
    case ok
    /// Fewer than `MetricValue.minEvents` events in the denominator (n given).
    case insufficient(Int)
    /// The metric's source does not exist (yet); the reason says which.
    case notApplicable(String)

    /// Ruling X6a-R5 (fix round 1): explicit JSON, `{"state": "ok"}`, `{"state": "insufficient", "n": 7}`,
    /// `{"state": "notApplicable", "reason": "…"}`, so the report's shape never follows Swift's synthesized enum coding.
    private enum CodingKeys: String, CodingKey { case state, n, reason }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .state) {
        case "ok": self = .ok
        case "insufficient": self = .insufficient(try c.decode(Int.self, forKey: .n))
        case "notApplicable": self = .notApplicable(try c.decode(String.self, forKey: .reason))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "unknown metric state \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ok: try c.encode("ok", forKey: .state)
        case .insufficient(let n): try c.encode("insufficient", forKey: .state); try c.encode(n, forKey: .n)
        case .notApplicable(let reason): try c.encode("notApplicable", forKey: .state); try c.encode(reason, forKey: .reason)
        }
    }
}

public struct MetricValue: Codable, Equatable, Sendable {
    public var id: MetricId
    public var label: String
    public var numerator: Double
    public var denominator: Double
    public var unit: MetricUnit
    /// What was counted and what was left out, in words (`since vX6a-measure`, `wall seconds`, …). Never empty for `ok`.
    public var basis: String
    public var detail: [MetricValue]
    public var status: MetricStatus
    /// A count's target (`0` for cap overruns), or a rate's floor as a fraction (`0.9`: at least 90%; Ruling X6a-R5), shown
    /// beside the value. Nil when there is none.
    public var target: Double?

    /// The minimum denominator for a rate (spec §8.6.2).
    public static let minEvents = 20

    public init(id: MetricId, label: String, numerator: Double, denominator: Double, unit: MetricUnit, basis: String,
                detail: [MetricValue] = [], status: MetricStatus, target: Double? = nil) {
        self.id = id; self.label = label; self.numerator = numerator; self.denominator = denominator; self.unit = unit
        self.basis = basis; self.detail = detail; self.status = status; self.target = target
    }

    /// A rate (ratio or $ per item): `insufficient(n)` below `minEvents` (0 included), so it never divides by zero.
    /// `target`: for a ratio, the floor as a fraction (`0.9`), shown as `(target ≥ 90%)`.
    public static func rate(_ id: MetricId, _ label: String, numerator: Double, denominator: Double, unit: MetricUnit = .ratio,
                            basis: String, detail: [MetricValue] = [], target: Double? = nil) -> MetricValue {
        let n = denominator.isFinite ? Int(denominator.rounded(.down)) : 0
        let status: MetricStatus = n < minEvents ? .insufficient(max(n, 0)) : .ok
        return MetricValue(id: id, label: label, numerator: numerator, denominator: denominator, unit: unit, basis: basis,
                           detail: detail, status: status, target: target)
    }

    /// A count with its target: never insufficient (`minEvents` applies to rates only).
    public static func count(_ id: MetricId, _ label: String, _ value: Int, target: Int? = nil, basis: String,
                             detail: [MetricValue] = []) -> MetricValue {
        MetricValue(id: id, label: label, numerator: Double(value), denominator: 1, unit: .count, basis: basis, detail: detail,
                    status: .ok, target: target.map(Double.init))
    }

    /// A duration statistic (median, p95) in seconds over `n` events; insufficient below `minEvents`.
    public static func seconds(_ id: MetricId, _ label: String, _ value: Double, n: Int, basis: String,
                               detail: [MetricValue] = []) -> MetricValue {
        MetricValue(id: id, label: label, numerator: value.isFinite ? value : 0, denominator: Double(n), unit: .seconds,
                    basis: basis, detail: detail, status: n < minEvents ? .insufficient(max(n, 0)) : .ok)
    }

    /// A detail line (`M-12: main check flaky`): no number, so nothing to divide; it shows its text.
    public static func note(_ id: MetricId, _ label: String, _ text: String) -> MetricValue {
        MetricValue(id: id, label: label, numerator: 0, denominator: 0, unit: .note, basis: text, status: .ok)
    }

    public static func notApplicable(_ id: MetricId, _ label: String, _ reason: String) -> MetricValue {
        MetricValue(id: id, label: label, numerator: 0, denominator: 0, unit: .ratio, basis: reason, status: .notApplicable(reason))
    }

    /// `97.4% (38/39)`, `$1.20 per landed item (24.00/20)`, `0 (target 0)`, `20.5 s (n=40)`, `insufficient data (n=7)`, or
    /// `not applicable: <reason>`. Never a NaN, never a number without its denominator.
    public var display: String {
        switch status {
        case .notApplicable(let reason): return "not applicable: \(reason)"
        case .insufficient(let n): return "insufficient data (n=\(n))"
        case .ok: break
        }
        switch unit {
        case .ratio:
            guard denominator > 0 else { return "insufficient data (n=0)" }
            let pct = numerator / denominator * 100
            let shown = "\(Self.fixed(pct, 1))% (\(Self.number(numerator))/\(Self.number(denominator)))"
            return target.map { "\(shown) (target ≥ \(Self.number($0 * 100))%)" } ?? shown
        case .usd:
            guard denominator > 0 else { return "insufficient data (n=0)" }
            return "$\(Self.fixed(numerator / denominator, 2)) per landed item (\(Self.fixed(numerator, 2))/\(Self.number(denominator)))"
        case .count:
            let shown = Self.number(numerator)
            return target.map { "\(shown) (target \(Self.number($0)))" } ?? shown
        case .perItem:
            guard denominator > 0 else { return "insufficient data (n=0)" }
            return "\(Self.number(numerator / denominator)) per landed item (\(Self.number(numerator))/\(Self.number(denominator)))"
        case .note:
            return basis
        case .seconds:
            let tenths = (numerator * 10).rounded() / 10
            let shown = tenths == tenths.rounded() ? Self.number(tenths) : Self.fixed(tenths, 1)
            return "\(shown) s (n=\(Self.number(denominator)))"
        }
    }

    /// An integer when whole, else two decimals.
    static func number(_ x: Double) -> String {
        guard x.isFinite else { return "0" }
        if x == x.rounded(), abs(x) < 1e15 { return String(Int64(x)) }
        return fixed(x, 2)
    }

    static func fixed(_ x: Double, _ places: Int) -> String {
        guard x.isFinite else { return "0" }
        return String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), x)
    }
}

/// One run of `brahma measure`: the company, the window and every metric, rendered as Markdown or JSON.
public struct MeasureReport: Codable, Equatable, Sendable {
    public var companyId: String
    public var company: String
    public var window: MeasureWindow
    public var metrics: [MetricValue]
    public var generatedAt: Date
    public var brahmaBuild: String

    /// Where the owner-facing definitions live (the Markdown report links it).
    public static let definitionsPath = "docs/measure/metrics.md"

    public init(companyId: String, company: String, window: MeasureWindow, metrics: [MetricValue], generatedAt: Date,
                brahmaBuild: String) {
        self.companyId = companyId; self.company = company; self.window = window; self.metrics = metrics
        self.generatedAt = generatedAt; self.brahmaBuild = brahmaBuild
    }

    public func metric(_ id: MetricId) -> MetricValue? { metrics.first { $0.id == id } }

    /// The report as Markdown lines (one table; detail rows indented under their metric). The caller sanitizes each line for a
    /// terminal; nothing here is agent text but item keys and the company name.
    public func markdown() -> String {
        let day: (Date) -> String = { date in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
            return f.string(from: date)
        }
        func cell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        var lines = [
            "# Measure: \(cell(company))", "",
            "Window: \(day(window.since)) to \(day(window.until)). Definitions: \(Self.definitionsPath).", "",
            "| Metric | Value | Basis |", "|---|---|---|",
        ]
        func add(_ m: MetricValue, depth: Int) {
            let indent = String(repeating: "  ", count: depth) + (depth > 0 ? "- " : "")
            lines.append("| \(indent)\(cell(m.label)) | \(cell(m.display)) | \(cell(m.basis)) |")
            for d in m.detail { add(d, depth: depth + 1) }
        }
        for m in metrics { add(m, depth: 0) }
        lines += ["", "Generated \(day(generatedAt)) by \(cell(brahmaBuild))."]
        return lines.joined(separator: "\n") + "\n"
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }

    public static func decode(json data: Data) throws -> MeasureReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(MeasureReport.self, from: data)
    }
}
