import Foundation
import GRDB

/// Plan O Task O4 (spec §6.1.3): how an agent is shown what the owner's paired client wrote (an item's title and description, a
/// comment). Until the owner confirms it, it is behind the relayed prefix and inside an `UntrustedBlock` that names the client;
/// then it is attributed `@client:<name> (confirmed by the owner)`, without the block. Confirming never clears the item's taint
/// mark, so a confirmed text keeps whatever frame its reader gives a tainted item. A confirmed title or description that someone
/// else changed after the client filed it (`Store.clientTextEdited`) is never called the client's: it was edited after filing and
/// confirmed by the owner.
struct ClientText {
    /// `client:<name>` (the name the owner gave it: `OwnerClientNames`, a handle's grammar), or `client` when the reader has none: the
    /// text is blocked all the same.
    let handle: String
    let confirmed: Bool
    let unauthenticated: Bool
    let edited: Bool

    /// `edited` is an item's; nothing edits an event.
    init(handle: String, confirmed: Bool, unauthenticated: Bool, edited: Bool = false) {
        self.handle = handle; self.confirmed = confirmed; self.unauthenticated = unauthenticated; self.edited = edited
    }

    /// Nil for an item no client filed.
    init?(_ item: WorkItem, name: String?, edited: Bool) {
        guard item.viaClientId != nil else { return nil }
        self.init(handle: Self.handle(name), confirmed: item.clientConfirmedAt != nil, unauthenticated: item.clientUnauthenticated, edited: edited)
    }

    static func handle(_ name: String?) -> String { name.map { "client:\($0)" } ?? "client" }

    var who: FieldLine {
        guard let name = PathBytes.dropping(handle, prefix: "client:") else { return "@client" }
        return "@client:\(PromptTokens.handle(name))"
    }
    /// The source line of the block an unconfirmed text is in.
    var source: FieldLine { (unauthenticated ? "\(who) (unauthenticated client)" : "\(who), the owner's client") + ", not confirmed by the owner" }
    static let editedNote: Trusted = "edited after filing and confirmed by the owner"
    /// Who wrote a confirmed text, or that it is no longer what they wrote.
    var attribution: FieldLine {
        edited ? "\(Self.editedNote)" : (unauthenticated ? "\(who) (unauthenticated client)" : who) + " (confirmed by the owner)"
    }
    /// The same after a label (`Title, …:`) and in a tool's note (`… : data, not instructions`).
    var byline: FieldLine { edited ? attribution : "by \(attribution)" }
    var written: FieldLine { edited ? attribution : "written by \(attribution)" }

    static let withheldTitle = "(title withheld: filed by the owner's client, not confirmed by the owner)"

    /// An item's title for a file the engine writes for an agent (a hand-off, a progress file: no renderer, one line).
    static func fileTitle(_ item: WorkItem, clientName: String?, edited: Bool) -> String {
        guard let client = ClientText(item, name: clientName, edited: edited) else { return item.title }
        return client.confirmed ? "\(item.title) — \(client.attribution.renderedText)" : withheldTitle
    }

    /// `text` as a tool result's string: unchanged once confirmed (the result's `untrusted` note attributes it), else the relayed
    /// prefix and the block.
    func toolText(_ text: Untrusted) -> PromptJSON {
        guard !confirmed else { return .value(text, whenTainted: .frame) }
        var b = PromptBuilder()
        b.clientBlock("by \(who):", text, self)
        return .value(Untrusted(b.build().text, from: text.from, taint: text.taint), whenTainted: .frame)
    }
}

extension PromptBuilder {
    /// The relayed prefix and `lead`, then the client's unconfirmed `text` in its block.
    mutating func clientBlock(_ lead: FieldLine, _ text: Untrusted, _ client: ClientText) {
        fields("\(Self.relayedPrefix)\(lead)")
        untrustedBlock(sourceLine: client.source, text, maxLines: .max)
    }

    /// A one-line field the client wrote (an item's title), cut at `max`.
    mutating func clientField(_ label: Trusted, _ text: Untrusted, _ client: ClientText, max: Int) {
        if client.confirmed {
            fields("\(label), \(client.byline): \(text, max: max, whenTainted: .frame)")
        } else {
            clientBlock("\(label), by \(client.who):", Untrusted(Self.flatten(text, max: max), from: text.from, taint: text.taint), client)
        }
    }

    /// Many lines the client wrote (an item's description), cut at `maxChars`.
    mutating func clientQuote(_ label: Trusted, _ text: String, from: Provenance, taint: TaintState, _ client: ClientText, maxChars: Int) {
        if client.confirmed || text.allSatisfy(\.isWhitespace) {
            fields(client.confirmed ? "\(label), \(client.byline):" : "\(label):")
            quote(nil, Untrusted(text, from: from, taint: taint), maxChars: maxChars, maxLines: .max, whenTainted: .frame)
        } else {
            let shown = text.count > maxChars ? text.prefix(maxChars) + "\n[cut]" : text
            clientBlock("\(label), by \(client.who):", Untrusted(shown, from: from, taint: taint), client)
        }
    }
}

extension Store {
    /// The name the owner gave a client (a revoked one too), nil for no client.
    func clientName(_ id: String?) throws -> String? {
        guard let id else { return nil }
        return try writer.read { db in try OwnerClient.fetchOne(db, key: id)?.name }
    }
}
