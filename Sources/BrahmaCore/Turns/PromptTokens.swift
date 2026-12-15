import Foundation

/// Plan S Task S13 (spec §6.6.1): the engine values a prompt interpolates as `Trusted`. Engine enums are tokens by their raw
/// value; handles, keys and refs pass their grammar or are shown as the engine's placeholder; everything else an agent, the
/// owner or the outside wrote is an `Untrusted` field.
extension AgentState: TrustedToken {}
extension AskStatus: TrustedToken {}
extension SprintStatus: TrustedToken {}
extension WorkEventKind: TrustedToken {}
extension WorkItemStatus: TrustedToken {}
extension TurnKind: TrustedToken {}
extension HumanTaskTemplate: TrustedToken {}

enum PromptTokens {
    /// The most an `\(engine:)` value shows (an absolute path fits).
    static let maxEngineField = 4096
    /// An agent handle (or `owner`/`system`); `unknown` when it is not one.
    static func handle(_ s: String) -> Trusted { GrammarToken.handle(s).map { "\($0)" } ?? "unknown" }
    /// An item key; `?` when it is not one.
    static func key(_ s: String) -> Trusted { GrammarToken.itemKey(s).map { "\($0)" } ?? "?" }
    /// An engine ref or id (`A-3`, `AR-4`, `M-2`, a message id); `?` when it is not one.
    static func ref(_ s: String) -> Trusted { GrammarToken.ref(s).map { "\($0)" } ?? "?" }
    /// One engine word (an engine enum's raw value, a number, an ISO 8601 instant); `?` when it is not one.
    static func word(_ s: String) -> Trusted { GrammarToken.word(s).map { "\($0)" } ?? "?" }
    /// A commit id (at most `length` characters); `?` when it is not one.
    static func commit(_ s: String, length: Int = 7) -> Trusted { GrammarToken.commit(String(s.prefix(length))).map { "\($0)" } ?? "?" }
    /// `@a, @b` and ` and <n> more` past `max`.
    static func handles(_ list: [String], max: Int) -> Trusted {
        let shown = Trusted.joined(list.prefix(max).map { "@\(handle($0))" }, separator: ", ")
        return list.count > max ? shown + " and \(list.count - max) more" : shown
    }
    /// The engine's spelling of a work item's tier, status and kind.
    static func tier(_ t: EffortTier) -> EnumSpelling { EnumSpelling(t) { $0.label } }
    static func status(_ s: WorkItemStatus) -> EnumSpelling { EnumSpelling(s) { $0.title } }
}

extension Untrusted {
    /// Text the engine itself assembled from engine values and already-flattened parts (paths, budget text, chips): shown
    /// through the renderer like any other value.
    static func engine(_ text: String) -> Untrusted { Untrusted(text, from: .engine, taint: .clean) }
    /// Text an agent wrote, with the taint of the session that wrote it (S14 fix round 1: never defaulted).
    static func agent(_ text: String, _ id: String?, _ taint: TaintState) -> Untrusted {
        Untrusted(text, from: id.map { .agent($0) } ?? .engine, taint: taint)
    }
    static func owner(_ text: String) -> Untrusted { Untrusted(text, from: .owner, taint: .clean) }
}

extension PromptJSON {
    /// A string the engine produced from its own state (a date, a path, a handle it looked up): rendered as a clean value.
    static func engine(_ s: String) -> PromptJSON { .value(.engine(s), whenTainted: .frame) }
    static func engine(_ s: String?) -> PromptJSON { s.map { .engine($0) } ?? .null }
}

extension Redactor: PromptRedacting {}

extension FieldLine.StringInterpolation {
    /// Plan S Task S14a: a string the engine produced from its own state (a date label, a ref it resolved, a size), shown as
    /// it is (flattened, hidden characters as markers).
    /// S14 fix round 1 (ruling R12): cut at `PromptTokens.maxEngineField` characters, since some of these hold caller input.
    mutating func appendInterpolation(engine s: String) {
        appendInterpolation(Untrusted.engine(s), max: PromptTokens.maxEngineField, whenTainted: .frame, style: FieldStyle(trim: false))
    }

    /// Plan S Task S14b: any engine value as `String(describing:)` shows it (a count, a key, a status, a path, a date the engine
    /// formatted), flattened.
    mutating func appendInterpolation<T>(engine v: T) {
        appendInterpolation(engine: String(describing: v))
    }

    /// A value a gate has cut and checked already (`GlobalSearch.TextGate.final`): flattened, uncut, framed when tainted.
    /// S14 fix round 1: the taint is the caller's to name, never defaulted.
    mutating func appendInterpolation(shown s: String, from: Provenance, taint: TaintState) {
        appendInterpolation(Untrusted(s, from: from, taint: taint), max: Int.max, whenTainted: .frame, style: FieldStyle(trim: false))
    }
}

extension Provenance {
    /// The writer of a stored row by its author id: nil or `system` is the engine, `owner` the owner, else an agent.
    static func author(_ id: String?) -> Provenance {
        switch id {
        case nil, "system"?: .engine
        case "owner"?: .owner
        case let id?: .agent(id)
        }
    }
}
