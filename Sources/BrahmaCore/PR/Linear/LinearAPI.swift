import Foundation

/// The key's own user as Linear reports it (`LinearKeyCheck.viewerQuery`: `{ viewer { id admin } }`).
public struct LinearViewer: Equatable, Sendable {
    public var id: String
    /// `User.admin`: an admin's key can change the workspace; the import refuses one (`LinearKeyCheck`).
    public var admin: Bool

    public init(id: String, admin: Bool) { self.id = id; self.admin = admin }
}

/// An issue's `creator { email name }`: EXTERNAL text, nil fields for what Linear does not give.
public struct LinearCreator: Equatable, Sendable {
    public var email: String?
    public var name: String?

    public init(email: String?, name: String?) { self.email = email; self.name = name }
}

/// One node of the pinned issues query (`LinearImport.issuesQuery`): exactly its fields — `id identifier title description url
/// creator { email name }` — every one EXTERNAL whatever the creator (`LinearImport.snapshot` types them). `description` is
/// Markdown and may be null; `creator` is null for an issue no user created (an integration, a deleted user).
public struct LinearIssue: Equatable, Sendable {
    public var id: String
    public var identifier: String
    public var title: String
    public var description: String?
    public var url: String
    public var creator: LinearCreator?

    public init(id: String, identifier: String, title: String, description: String?, url: String, creator: LinearCreator?) {
        self.id = id; self.identifier = identifier; self.title = title; self.description = description; self.url = url
        self.creator = creator
    }
}

/// What `LinearAPI.issues` returns: the nodes of one response to the pinned query (at most `first`; the query has no paging,
/// so a full page may not be all there is — the step treats it so) and the response's `Date` header when one was read.
public struct LinearPage: Equatable, Sendable {
    public var issues: [LinearIssue]
    public var serverDate: Date?

    public init(issues: [LinearIssue], serverDate: Date? = nil) { self.issues = issues; self.serverDate = serverDate }
}

/// The seam to Linear (Plan X8 Task 8; Ruling 36: the X8 seam pattern). There is NO production conformer on this tree and no
/// URLSession in Sources: the import is dormant until Plan X4's channel core supplies one. Its contract:
/// - it talks to `LinearImport.endpoint` (host `LinearImport.host`, pinned) only, with the engine-only `LINEAR_API_KEY` read
///   into a `TokenHandle` at the moment of use (`LinearImport.apiKey`) — never from argv, the environment, a log or the
///   database, and never in an error it throws;
/// - it sends only the two pinned read queries — `LinearKeyCheck.viewerQuery` and `LinearImport.issuesQuery` (with `$team` and
///   `$cursor`) — byte for byte: there is no mutation method, and no write-back in v1 (spec §8.4.11 "later");
/// - `issues` returns at most `first` nodes (the step cuts any more and counts the page as full).
public protocol LinearAPI: Sendable {
    /// `{ viewer { id admin } }` for the key in use.
    func viewer() async throws -> LinearViewer
    /// `LinearImport.issuesQuery` for team key `team` (`$team`) and `updatedAt` strictly after `cursor` (`$cursor`).
    func issues(team: String, cursor: Date, first: Int) async throws -> LinearPage
}

/// The connect check for a Linear key (spec §8.4.3 "least privilege": "Linear: a read-only API key"). A personal Linear key
/// carries its user's full permissions; "read-only" in practice is a dedicated non-admin member's key that Brahma only ever
/// reads with. Plan X4's `brahma accounts connect <co> linear --secret-stdin` MUST call `readBack` with a client built on the
/// candidate key and store the key (as `LINEAR_API_KEY`) only on `.allowed`; on this tree nothing connects, so nothing calls it
/// but the tests (`LinearImportTests.adminKeyRefusedAtConnect`).
public enum LinearKeyCheck {
    /// The read-back query, pinned.
    public static let viewerQuery = "{ viewer { id admin } }"

    /// What the owner is told when the key belongs to an admin.
    public static let adminRefusal = "the Linear key must be a read-only, non-admin key: this one belongs to a workspace admin. "
        + "Create a key for a member without admin rights and connect that one."

    /// Refuses an admin's key, and a viewer Linear did not identify.
    public static func verify(viewer: LinearViewer) -> PRDecision<Void> {
        guard !viewer.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .refused("the Linear key did not identify a user; connect a read-only, non-admin key")
        }
        guard !viewer.admin else { return .refused(adminRefusal) }
        return .allowed(())
    }

    /// `viewer` through the seam, then `verify`. A read that fails is a refusal (fail closed): the key is never stored unchecked.
    public static func readBack(_ client: any LinearAPI) async -> PRDecision<LinearViewer> {
        let viewer: LinearViewer
        do { viewer = try await client.viewer() } catch {
            return .refused("the Linear key could not be read back (\(Store.flat("\(error)", max: 200))); it was not connected")
        }
        if let why = verify(viewer: viewer).refusal { return .refused(why) }
        return .allowed(viewer)
    }
}
