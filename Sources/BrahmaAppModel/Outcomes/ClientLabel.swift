import Foundation
import BrahmaCore

/// Final review half B: how the app names what the owner's paired MCP client filed (an item, an ask, a comment), as the CLI
/// (`brahma items confirm-client`: "filed by your client") and the turn digest (`@client:<name>`) name it. Until the owner
/// confirms the text, the line says so and gives the command that shows and confirms it. Engine words around the client's
/// name (the name the owner gave it at pairing); a view draws the line through the company's gate.
public enum ClientLabel {
    /// `your client <name>`, or `your client` when it has none (a client removed since).
    public static func who(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "your client" }
        return "your client " + name
    }

    /// `Filed by your client <name>, not confirmed by you. To confirm it: brahma items confirm-client <company> <ref>`, or the
    /// confirmed form (`edited after filing and confirmed by you` when someone changed the text after it was filed).
    public static func line(ref: String, companySlug: String, name: String?, confirmed: Bool, edited: Bool = false) -> String {
        let filed = "Filed by " + who(name)
        guard !confirmed else { return filed + (edited ? ", edited after filing and confirmed by you." : ", confirmed by you.") }
        return filed + ", not confirmed by you. To confirm it: " + command(ref: ref, companySlug: companySlug)
    }

    /// The CLI command that shows the exact text and confirms it.
    public static func command(ref: String, companySlug: String) -> String {
        "brahma items confirm-client \(companySlug) \(ref)"
    }

    /// The client id of an actor id (`client:<id>`), nil for anyone else.
    static func clientId(actor: String) -> String? {
        Sender.isOwnerClientActor(actor) ? PathBytes.dropping(actor, prefix: "client:") : nil
    }
}
