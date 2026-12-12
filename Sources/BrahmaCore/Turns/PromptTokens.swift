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
    /// An agent handle (or `owner`/`system`); `unknown` when it is not one.
    static func handle(_ s: String) -> Trusted { GrammarToken.handle(s).map { "\($0)" } ?? "unknown" }
    /// An item key; `?` when it is not one.
    static func key(_ s: String) -> Trusted { GrammarToken.itemKey(s).map { "\($0)" } ?? "?" }
    /// An engine ref or id (`A-3`, `AR-4`, `M-2`, a message id); `?` when it is not one.
    static func ref(_ s: String) -> Trusted { GrammarToken.ref(s).map { "\($0)" } ?? "?" }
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
    /// Text an agent wrote, clean or not.
    static func agent(_ text: String, _ id: String?, _ taint: TaintState = .clean) -> Untrusted {
        Untrusted(text, from: id.map { .agent($0) } ?? .engine, taint: taint)
    }
    static func owner(_ text: String) -> Untrusted { Untrusted(text, from: .owner, taint: .clean) }
}
