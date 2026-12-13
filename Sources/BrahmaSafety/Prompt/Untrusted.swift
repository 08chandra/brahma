import Foundation

/// Plan S Task S13 (spec §6.6.1): whether the session that wrote a text had read outside content. No `Bool`: a call site
/// names the state, and a tainted state says why.
public enum TaintState: Sendable, Equatable {
    case clean
    case tainted(reason: String)

    /// `.tainted(reason:)` when `reason` is non-nil (the engine's taint readers answer a source or nil).
    public static func from(_ reason: String?) -> TaintState { reason.map { .tainted(reason: $0) } ?? .clean }

    /// `.tainted(reason: reason)` when `tainted` holds (a stored mark), else `.clean`.
    public static func marked(_ tainted: Bool, _ reason: @autoclosure () -> String) -> TaintState {
        tainted ? .tainted(reason: reason()) : .clean
    }
}

/// What the renderer does with a tainted field (spec §6.6.2): required at every call site, never defaulted.
public enum TaintRendering: Sendable, Equatable {
    /// The relayed-taint prefix line before it (`PromptBuilder.relayedPrefix`), unless a frame the engine opened for the
    /// section already covers it.
    case frame
    /// The field is replaced by this engine text; nothing of the value appears.
    case withhold(Trusted)
}

/// Text from an agent, the owner or outside, with where it came from and whether that session was tainted. Only the renderer
/// (`PromptBuilder.field`, `quote`, `untrustedBlock`) reads it.
public struct Untrusted: Sendable {
    let text: String
    public let from: Provenance
    public let taint: TaintState

    public init(_ text: String, from: Provenance, taint: TaintState) {
        self.text = text; self.from = from; self.taint = taint
    }

    var isTainted: Bool { if case .tainted = taint { return true } else { return false } }
}
