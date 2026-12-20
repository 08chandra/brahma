import ArgumentParser
import Foundation
import BrahmaCore

/// Follow-up F1 (gated display design): the one gate a command prints stored text through, the gate `brahma results` uses
/// (`GlobalSearch.TextGate`) over every stored value of every company.
///
/// - No stored value in a text: the text, byte for byte (so a command's lines never change for a company without a leak; a
///   secret's look-alike that isn't stored is left as it is).
/// - A stored value: its marker in its place (`[redacted stored secret NAME]`, or `[redacted NAME]` for the span that spells
///   it in an encoding), or `(withheld)` for the field's whole line when no span can be told to hold it.
/// - A stored secret that can't be read: `(held)` for every company text, and one line on stderr saying so (fail closed).
///
/// Gate a whole field before it is cut, padded or split into lines (`gate(field)`), then print the line with `gate.line(…)`,
/// which also catches a value that only the assembled line holds.
struct CLITextGate {
    static let held = "(held)"
    static let withheld = "(withheld)"

    private enum State {
        case open                          // no secret stored: nothing to look for
        case values(GlobalSearch.TextGate)
        case held                          // a stored secret can't be read
    }
    private let state: State
    /// The stored values (for `Store.ownerShownTitle`), nil when they can't be read.
    let known: [(name: String, value: String)]?
    private let cut: CutValueFinder

    /// Reads the vault only when a company has a secret, never asks for permission, and never in an agent's shell (any variable
    /// of a turn): there a stored secret holds company text. Never through `fail`, which prints through this gate.
    private init(store: Store) throws {
        let holders = try store.companies().map(\.id).filter { try !store.secrets(companyId: $0).isEmpty }
        guard !holders.isEmpty else { self.init(.open, []); return }
        guard !Self.inTurn else { self.init(); return }
        let vault = try resolvedSecretVault(interactive: false)
        let values = try holders.flatMap { try store.allKnownSecretValues(companyId: $0, vault: vault) }
        self.init(.values(GlobalSearch.TextGate(knownValues: values)), values)
    }

    /// The one gate, over every company's stored values: a text of one company can hold another's. One secret that can't be read
    /// holds every company's text.
    static func of(_ store: Store) -> CLITextGate {
        // `fail` while the gate is being built: nothing can be checked yet.
        guard !building else { return CLITextGate() }
        building = true
        defer { building = false }
        let gate: CLITextGate
        do {
            gate = cache.get(version: try store.secretsVersion(), now: ProcessInfo.processInfo.systemUptime) {
                do {
                    let gate = try CLITextGate(store: store)
                    return (gate, gate.isHeld)
                } catch { return (CLITextGate(), true) }
            }
        } catch { gate = CLITextGate() }
        if gate.isHeld { warnHeld() } else { warned = false }
        return gate
    }

    /// Kept per secrets version, a held one for seconds only, so a listing reads the vault once and a long `brahma run` follows
    /// changes and a vault that comes back.
    nonisolated(unsafe) private static var cache = HeldRetry<CLITextGate>()
    nonisolated(unsafe) private static var warned = false
    nonisolated(unsafe) private static var building = false
    /// The store `openStore` opened, for the lines that name no store (`fail`, `shownLine`).
    nonisolated(unsafe) static var opened: Store?
    private static var inTurn: Bool { OwnerShellGuard.isTurnEnvironment(ProcessInfo.processInfo.environment) }

    /// A line a command composes around company text (`fail`, `shownLine`). Before a store is open there is none to check.
    static func shown(_ message: CLIMessage) -> String {
        guard message.hasFields, let store = opened else { return message.text }
        let gate = of(store)
        guard !gate.isHeld else { return message.held }
        let text = gate(message.text), line = gate.line(text)
        return line == safe(text) ? text : line   // one only the printed line holds
    }

    /// An error no command caught, as ArgumentParser should print it: its own and the exit codes as they are.
    static func uncaught(_ error: any Error) -> any Error {
        if let error = error as? ValidationError {
            let shown = shown(CLIMessage(error.message))
            return shown == error.message ? error : ValidationError(shown)
        }
        if String(reflecting: type(of: error)).hasPrefix("ArgumentParser.") { return error }
        let text = shown("\(error)")
        return text == "\(error)" ? error : ShownError(description: text)
    }
    private struct ShownError: Error, CustomStringConvertible { let description: String }

    private init() { self.init(.held, nil) }
    private init(_ state: State, _ known: [(name: String, value: String)]?) {
        (self.state, self.known, cut) = (state, known, CutValueFinder(knownValues: known ?? []))
    }

    private static func warnHeld() {
        guard !warned else { return }
        warned = true
        let text = inTurn
            ? "an agent's shell never reads stored secrets, so company text is held; use your company tools instead"
            : "a stored secret can't be read, so company text is held; run `brahma secret load` in Terminal, then try again"
        FileHandle.standardError.write(Data("brahma: \(text)\n".utf8))
    }

    /// The gate `ResultsText` takes: nil when a stored secret can't be read.
    var textGate: GlobalSearch.TextGate? {
        switch state {
        case .open: GlobalSearch.TextGate(knownValues: [])
        case .values(let gate): gate
        case .held: nil
        }
    }

    var isHeld: Bool { if case .held = state { true } else { false } }

    /// One whole field of stored text.
    func callAsFunction(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        switch state {
        case .open: return text
        case .held: return Self.actors.contains(text) ? text : Self.held
        case .values(let gate): return gated(text, gate)
        }
    }
    /// The engine's own names for who did something, where an agent's could stand: no company text.
    private static let actors: Set<String> = ["owner", "system"]

    func callAsFunction(_ text: String?) -> String? { text.map { self($0) } }

    /// A line ready to print (`safe`), its fields already gated: withheld when the whole line still holds a value (one split
    /// across fields, or joined by the control characters `safe` replaces).
    func line(_ text: String) -> String {
        let shown = safe(text)
        guard case .values(let gate) = state else { return shown }
        return Self.holdsValue(text, gate) ? safe(gated(text, gate)) : gated(shown, gate)
    }

    /// A JSON text with every string gated as a field (its decoded value, before it is encoded again); everything else, the
    /// key order and the numbers included, stays byte for byte. Always valid JSON when `text` is.
    func json(_ text: String) -> String {
        if case .open = state { return text }
        guard !isHeld else { return "\"\(Self.held)\"" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let bytes = Array(text.utf8)
        var out: [UInt8] = [], i = 0
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "\"") else { out.append(bytes[i]); i += 1; continue }
            var end = i + 1
            while end < bytes.count, bytes[end] != UInt8(ascii: "\"") { end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1 }
            let literal = bytes[i..<min(end + 1, bytes.count)]
            i = end + 1
            let raw: String
            do { raw = try JSONDecoder().decode(String.self, from: Data(literal)) } catch {
                out += literal   // no string JSON can decode (a lone surrogate): the check of the whole text below covers it
                continue
            }
            let shown = self(raw)
            guard shown != raw else { out += literal; continue }
            do { out += try encoder.encode(shown) } catch { return "\"\(Self.withheld)\"" }
        }
        let gatedText = String(decoding: out, as: UTF8.self)
        // What no single string holds (a number, text that isn't JSON) withholds the whole text.
        return self(gatedText) == gatedText ? gatedText : "\"\(Self.withheld)\""
    }

    private func gated(_ text: String, _ gate: GlobalSearch.TextGate) -> String {
        let text = withoutCutValues(text)
        guard Self.holdsValue(text, gate) else { return text }
        let redacted = gate.redacted(text)
        guard Self.holdsValue(redacted, gate) else { return redacted }
        // Then the smallest span that spells one in an encoding.
        let decoded = gate.withholdingEncoded(redacted)
        guard Self.holdsValue(decoded, gate) else { return decoded }
        // Only the lines that still hold one, unless it spans lines.
        let lines = decoded.components(separatedBy: "\n").map { Self.holdsValue($0, gate) ? Self.withheld : $0 }.joined(separator: "\n")
        return Self.holdsValue(lines, gate) ? Self.withheld : lines
    }

    /// Text the engine cut before it was stored or handed over (a digest's reasons, a search snippet, a replay line), with what
    /// is left of a value at a cut replaced (`CutValueFinder`, which states what counts). `isPiece`: the text's own two ends are
    /// cuts too.
    func withoutCutValues(_ text: String, isPiece: Bool = false) -> String {
        cut.replacing(text, isPiece: isPiece) { "[redacted stored secret \($0)]" }
    }

    /// Whether `text` holds a stored value: written, drawn, encoded, or as a slug. A secret pattern (`AKIA…`) that matches no
    /// stored value doesn't count.
    private static func holdsValue(_ text: String, _ gate: GlobalSearch.TextGate) -> Bool {
        guard gate.withholdingEncoded(text) == text else { return true }
        return gate.holdsSecret(text) && gate.holdsSecret(patternsOnly.redacted(text))
    }
    private static let patternsOnly = GlobalSearch.TextGate(knownValues: [])
}

/// A line for the terminal that keeps the engine's own words apart from what was put into them, so that while a stored secret can't
/// be read only the engine's words are printed. Every interpolated value is a field, except numbers and `fixed:` text (the
/// engine's own: a status, a ref).
struct CLIMessage: ExpressibleByStringInterpolation {
    fileprivate enum Part { case fixed(String), field(String, held: String) }
    fileprivate var parts: [Part] = []

    init(stringLiteral value: String) { parts = [.fixed(value)] }
    init(stringInterpolation: StringInterpolation) { parts = stringInterpolation.parts }
    /// A text composed elsewhere: all of it may be company text.
    init(_ text: String) { parts = [.field(ErrorText.withoutRow(text), held: "(held: the reason can quote company text)")] }
    init(fixed text: String) { parts = [.fixed(text)] }

    var hasFields: Bool { parts.contains { if case .field = $0 { true } else { false } } }
    var text: String { parts.map { switch $0 { case .fixed(let s), .field(let s, _): s } }.joined() }
    var held: String { parts.map { switch $0 { case .fixed(let s), .field(_, let s): s } }.joined() }

    /// What a restore that has not finished says: the engine's words, and the snapshot's name and path as fields.
    init(_ restore: UnfinishedRestore) {
        self = restore.parts.reduce(CLIMessage(fixed: "")) { sum, part in
            switch part {
            case .words(let words): sum + CLIMessage(fixed: words)
            case .field(let field): sum + "\(field)"
            }
        }
    }

    static func + (a: CLIMessage, b: CLIMessage) -> CLIMessage {
        var sum = a
        sum.parts += b.parts
        return sum
    }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var parts: [Part] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ literal: String) { parts.append(.fixed(literal)) }
        mutating func appendInterpolation(fixed text: String) { parts.append(.fixed(text)) }
        mutating func appendInterpolation(_ message: CLIMessage) { parts += message.parts }
        mutating func appendInterpolation<T>(_ value: T) {
            switch value {
            case let number as any BinaryInteger: parts.append(.fixed("\(number)"))
            // The engine's own refusals, names and reasons: no company text.
            case let error as SecretError: parts.append(.fixed("\(error)"))
            case let error as any Error:
                let text = ErrorText.shown(error)
                parts.append(ErrorText.fixed(error) == nil ? .field(text, held: ErrorText.code(error) ?? CLITextGate.held) : .fixed(text))
            default: parts.append(.field(ErrorText.withoutRow("\(value)"), held: CLITextGate.held))
            }
        }
    }
}
