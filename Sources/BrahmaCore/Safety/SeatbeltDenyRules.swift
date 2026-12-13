import Foundation
import BrahmaSafety

/// One deny rule of the sandbox the canary probes (Plan S Task S7b, spec controller addendum §3): one operation × one filter
/// of a top-level `(deny …)` form of the rendered Seatbelt profile, or one rule of the compiled Claude settings. `filter` is
/// the filter's text (canonical SBPL, e.g. `(subpath "/x")`), `"outside allowed"` for a `require-not` form, or empty for a
/// bare operation. `description` is what the `sandbox-rules` item prints.
public struct DenyAtom: Hashable, Sendable, CustomStringConvertible {
    public enum Source: String, Sendable { case seatbelt, claudeSettings }

    public let source: Source
    public let operation: String
    public let filter: String

    public init(source: Source, operation: String, filter: String) {
        self.source = source; self.operation = operation; self.filter = filter
    }

    public static let outsideAllowed = "outside allowed"

    public var description: String {
        switch source {
        case .seatbelt:
            if filter.isEmpty { return "(deny \(operation))" }
            if filter == Self.outsideAllowed { return "(deny \(operation) (require-not …))" }
            return "(deny \(operation) \(filter))"
        case .claudeSettings:
            return filter.isEmpty ? operation : "\(operation) \(filter)"
        }
    }

    /// The filter's kind (`subpath`, `literal`, `regex`, `global-name`, `global-name-prefix`, `target`, `vnode-type`,
    /// `require-all`, …), `require-not` for "outside allowed", empty for a bare operation.
    var filterKind: String {
        if filter.isEmpty { return "" }
        if filter == Self.outsideAllowed { return "require-not" }
        guard let form = SeatbeltDenyRules.readIfWellFormed(filter), case .list(let items) = form, case .symbol(let head)? = items.first else { return "?" }
        return head
    }

    /// The filter's one string value (`(subpath "/x")` → `/x`, `(global-name "n")` → `n`), nil for anything else.
    var filterValue: String? {
        guard let form = SeatbeltDenyRules.readIfWellFormed(filter), case .list(let items) = form, items.count == 2,
              case .string(let value) = items[1] else { return nil }
        return value
    }
}

/// A small s-expression reader over the rendered Seatbelt profile text (architect's call: parse the text that actually runs,
/// not a second model of the renderer).
public enum SeatbeltDenyRules {
    indirect enum Form: Equatable {
        case symbol(String)
        case string(String)
        /// `#"…"` regex literal (kept verbatim, with its delimiters).
        case regex(String)
        case list([Form])

        /// Canonical text: symbols as written, strings re-escaped, lists space-joined.
        var text: String {
            switch self {
            case .symbol(let s): return s
            case .string(let s): return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            case .regex(let r): return r
            case .list(let items): return "(" + items.map(\.text).joined(separator: " ") + ")"
            }
        }
    }

    public struct ParseError: Error, CustomStringConvertible, Equatable {
        public let offset: Int
        public let problem: String
        public var description: String { "seatbelt profile: \(problem) at offset \(offset)" }
    }

    /// The deny atoms of `profile`: for each top-level `(deny op… filter…)` form, one atom per operation × filter; a
    /// `require-not` filter is one atom "outside allowed"; a form with no filter is one atom per operation with an empty
    /// filter. `allow` and every other form are not atoms. Comments (`;` to end of line) are skipped. Throws on malformed text.
    public static func parse(_ profile: String) throws -> [DenyAtom] {
        var atoms: [DenyAtom] = []
        var seen = Set<DenyAtom>()
        for form in try readAll(profile) {
            guard case .list(let items) = form, case .symbol("deny")? = items.first else { continue }
            var operations: [String] = []
            var filters: [Form] = []
            for item in items.dropFirst() {
                if case .symbol(let op) = item, filters.isEmpty { operations.append(op) } else { filters.append(item) }
            }
            for op in operations {
                let texts: [String] = filters.isEmpty ? [""] : filters.map { filter in
                    if case .list(let parts) = filter, case .symbol("require-not")? = parts.first { return DenyAtom.outsideAllowed }
                    return filter.text
                }
                for text in texts {
                    let atom = DenyAtom(source: .seatbelt, operation: op, filter: text)
                    if seen.insert(atom).inserted { atoms.append(atom) }
                }
            }
        }
        return atoms
    }

    /// The shape of a rendered profile (S7b fix round 1, I4): the `StableHash` of the sorted unique canonical text of EVERY
    /// top-level form (`allow` and `deny` alike, `version`, everything), where every path string becomes `path`, the repeated
    /// children of every list collapse, `require-not` bodies are kept, and regex text is kept with its path segments masked. So
    /// adding a company or a protected path never changes it, and a new rule, operation, allowance or filter kind always does.
    /// Throws on malformed text (the run then fails closed).
    public static func shape(profile: String) throws -> String {
        var lines = Set<String>()
        for form in try readAll(profile) { lines.insert(canonical(form)) }
        return StableHash.fnv1a64(lines.sorted().joined(separator: "\n"))
    }

    /// `form` with every path string replaced by `path`, every regex's path segments masked, and the repeated children of every
    /// list collapsed.
    static func canonical(_ form: Form) -> String {
        switch form {
        case .symbol(let s): return s
        case .string(let s): return PathBytes.isAbsolute(s) ? "path" : "\"\(s)\""
        case .regex(let r): return r.replacingOccurrences(of: "/[A-Za-z0-9_.-]+", with: "/P", options: .regularExpression)
        case .list(let items):
            var seen = Set<String>()
            let parts = items.map(canonical).filter { seen.insert($0).inserted }
            return "(" + parts.joined(separator: " ") + ")"
        }
    }

    // MARK: Reader

    /// `readOne`, or nil when `text` is not one well-formed form (a filter that was never produced by the reader).
    static func readIfWellFormed(_ text: String) -> Form? {
        do { return try readOne(text) } catch { return nil }
    }

    static func readOne(_ text: String) throws -> Form {
        let forms = try readAll(text)
        guard forms.count == 1 else { throw ParseError(offset: 0, problem: "expected one form, found \(forms.count)") }
        return forms[0]
    }

    static func readAll(_ text: String) throws -> [Form] {
        var reader = Reader(Array(text.utf8))
        var out: [Form] = []
        while let form = try reader.next() { out.append(form) }
        return out
    }

    private struct Reader {
        let bytes: [UInt8]
        var i = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        /// Whitespace, `;` line comments and `#| … |#` block comments (M4). An unclosed block comment is malformed text: the
        /// reader fails closed on it (the shape is then unavailable and no pass is recorded).
        mutating func skipSpace() throws {
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: ";") { while i < bytes.count, bytes[i] != UInt8(ascii: "\n") { i += 1 } }
                else if b == UInt8(ascii: "#"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "|") {
                    let start = i
                    i += 2
                    while i < bytes.count, !(bytes[i] == UInt8(ascii: "|") && i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "#")) { i += 1 }
                    guard i < bytes.count else { throw ParseError(offset: start, problem: "unclosed block comment") }
                    i += 2
                }
                else if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { i += 1 }
                else { break }
            }
        }

        /// The next top-level form, or nil at the end.
        mutating func next() throws -> Form? {
            try skipSpace()
            guard i < bytes.count else { return nil }
            return try form()
        }

        mutating func form() throws -> Form {
            try skipSpace()
            guard i < bytes.count else { throw ParseError(offset: i, problem: "unexpected end") }
            let b = bytes[i]
            if b == UInt8(ascii: "(") {
                i += 1
                var items: [Form] = []
                while true {
                    try skipSpace()
                    guard i < bytes.count else { throw ParseError(offset: i, problem: "unclosed list") }
                    if bytes[i] == UInt8(ascii: ")") { i += 1; return .list(items) }
                    items.append(try form())
                }
            }
            if b == UInt8(ascii: ")") { throw ParseError(offset: i, problem: "unexpected )") }
            if b == UInt8(ascii: "\"") { return .string(try string()) }
            if b == UInt8(ascii: "#"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "\"") {
                let start = i
                i += 1
                _ = try string()
                return .regex(String(decoding: bytes[start..<i], as: UTF8.self))
            }
            let start = i
            while i < bytes.count {
                let c = bytes[i]
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == UInt8(ascii: "(") || c == UInt8(ascii: ")") || c == UInt8(ascii: "\"") { break }
                i += 1
            }
            guard i > start else { throw ParseError(offset: i, problem: "unexpected character") }
            return .symbol(String(decoding: bytes[start..<i], as: UTF8.self))
        }

        /// A `"…"` literal (the opening quote at `i`); `\"` and `\\` unescaped.
        mutating func string() throws -> String {
            let start = i
            i += 1
            var out: [UInt8] = []
            while i < bytes.count {
                let c = bytes[i]
                if c == UInt8(ascii: "\\") {
                    guard i + 1 < bytes.count else { throw ParseError(offset: i, problem: "dangling escape") }
                    out.append(bytes[i + 1]); i += 2; continue
                }
                if c == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                out.append(c); i += 1
            }
            throw ParseError(offset: start, problem: "unterminated string")
        }
    }
}
