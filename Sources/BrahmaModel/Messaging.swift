import Foundation
import GRDB
import BrahmaSafety
import BrahmaFoundation

public enum ChannelKind: String, Codable, Sendable { case channel, dm }

public struct Channel: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "channel"

    public var id: String
    public var companyId: String
    /// "general", or "dm:<a>:<b>" with sorted handles.
    public var name: String
    public var kind: ChannelKind
    public var createdAt: Date

    /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
    package init(
        id: String,
        companyId: String,
        name: String,
        kind: ChannelKind,
        createdAt: Date
    ) {
        self.id = id
        self.companyId = companyId
        self.name = name
        self.kind = kind
        self.createdAt = createdAt
    }
}

/// Member is an agent id or the literal "owner".
package struct ChannelMember: Codable, FetchableRecord, PersistableRecord {
    package static let databaseTableName = "channelMember"
    package var channelId: String
    package var member: String

    /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
    package init(
        channelId: String,
        member: String
    ) {
        self.channelId = channelId
        self.member = member
    }
}

public enum Sender: Equatable, Sendable {
    case owner
    case agent(String)
    /// The engine itself (notices). Channel posts from it never wake anyone; it needs no membership.
    case system
    /// Plan O (spec §6.1.3): the owner's paired MCP client, by client id. Never privileged: treated like an agent that is in
    /// no company (`OwnerImpersonation` flags it, its text is relayed and untrusted, its @mentions wake no one). Every switch
    /// over `Sender` names it explicitly.
    case ownerClient(String)

    /// The stored id of an owner client's rows (`authorId`, `actorId`, `requesterId`): never "owner" and never an agent id.
    public static func ownerClientActorId(_ clientId: String) -> String { "client:" + clientId }
    public static func isOwnerClientActor(_ id: String) -> Bool { id.hasPrefix("client:") }

    package var id: String {
        switch self {
        case .owner: "owner"
        case .system: "system"
        case .agent(let id): id
        case .ownerClient(let id): Self.ownerClientActorId(id)
        }
    }
}

public struct Message: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "message"

    public var id: String
    public var companyId: String
    public var channelId: String
    /// Agent id or "owner".
    public var senderId: String
    public var text: String
    public var createdAt: Date
    /// Set by the router (Task 10): `impersonation` when an agent's text claims to be the owner (`OwnerImpersonation`).
    public var flag: String? = nil
    /// Written by a session that had read outside content (Task 10 fix round 1, I2): shown as untrusted, and it taints its reader.
    public var taintedOrigin: Bool = false
    /// What the message is (Plan C): ordinary text, a share, a show request or answer, a file ask, an engine line.
    public var kind: MessageKind = .text
    /// Plan C: written by an agent whose session had read outside content (ML's `Store.currentTaint` when it was posted), and
    /// what that was. Its text reaches readers inside `UntrustedBlock`, and opening it (`open_ref`) taints the reader
    /// (`Store.refTaint`).
    public var fromTaintedSession: Bool = false
    public var taintSource: String? = nil
    /// Plan C Task C3a: the root of the thread this message replies in (always a root: a reply to a reply joins the root);
    /// nil for a message that is not a reply.
    public var parentId: String? = nil
    /// Plan C Task C4c: the stored `answerVerified` (0/1; NULL except `kind = showAnswer`). Held as an integer: GRDB 7.11's
    /// record decoding of an optional `Bool` column was seen to yield a malformed `Bool` (a byte other than 0 or 1).
    var answerVerdict: Int? = nil

    /// Plan C Task C4c: whether a `kind = showAnswer` message's note cites a source for every claim (`CitationCheck.verify`);
    /// nil for every other kind.
    public var answerVerified: Bool? {
        get { answerVerdict.map { $0 != 0 } }
        set { answerVerdict = newValue.map { $0 ? 1 : 0 } }
    }

    enum CodingKeys: String, CodingKey {
        case id, companyId, channelId, senderId, text, createdAt, flag, taintedOrigin, kind, fromTaintedSession, taintSource, parentId
        case answerVerdict = "answerVerified"
    }

    /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
    package init(
        id: String,
        companyId: String,
        channelId: String,
        senderId: String,
        text: String,
        createdAt: Date,
        flag: String? = nil,
        taintedOrigin: Bool = false,
        kind: MessageKind = .text,
        fromTaintedSession: Bool = false,
        taintSource: String? = nil,
        parentId: String? = nil,
        answerVerdict: Int? = nil
    ) {
        self.id = id
        self.companyId = companyId
        self.channelId = channelId
        self.senderId = senderId
        self.text = text
        self.createdAt = createdAt
        self.flag = flag
        self.taintedOrigin = taintedOrigin
        self.kind = kind
        self.fromTaintedSession = fromTaintedSession
        self.taintSource = taintSource
        self.parentId = parentId
        self.answerVerdict = answerVerdict
    }
}

/// The stored `message.kind`.
public enum MessageKind: String, Codable, CaseIterable, Sendable {
    case text, share, showRequest, showAnswer, fileAsk, system
}

public struct InboxItem: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "inboxItem"

    public var id: Int64?
    public var agentId: String
    public var messageId: String
    public var deliveredTurnId: String?
    /// False for channel traffic not addressed to the recipient: it is counted, not delivered, and never wakes.
    public var wakes: Bool = true

    /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
    package init(
        id: Int64? = nil,
        agentId: String,
        messageId: String,
        deliveredTurnId: String? = nil,
        wakes: Bool = true
    ) {
        self.id = id
        self.agentId = agentId
        self.messageId = messageId
        self.deliveredTurnId = deliveredTurnId
        self.wakes = wakes
    }
}
