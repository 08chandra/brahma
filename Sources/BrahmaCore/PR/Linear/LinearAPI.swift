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
/// updatedAt creator { email name }` — every text EXTERNAL whatever the creator (`LinearImport.snapshot` types them).
/// `description` is Markdown and may be null; `creator` is null for an issue no user created (an integration, a deleted user).
/// `id` is the node's stable id (dedupe, fix round 1 M3); `updatedAt` places it for the cursor (Ruling 48).
public struct LinearIssue: Equatable, Sendable {
    public var id: String
    public var identifier: String
    public var title: String
    public var description: String?
    public var url: String
    public var updatedAt: Date
    public var creator: LinearCreator?

    public init(id: String, identifier: String, title: String, description: String?, url: String, updatedAt: Date, creator: LinearCreator?) {
        self.id = id; self.identifier = identifier; self.title = title; self.description = description; self.url = url
        self.updatedAt = updatedAt; self.creator = creator
    }
}

/// What `LinearAPI.issues` returns for one page of the pinned query: its nodes (at most `first`), `pageInfo { hasNextPage
/// endCursor }`, and the response's `Date` header (`serverDate`; the adapter MUST return it when the response has one — the
/// settle horizon is measured on it, else on the engine's clock).
public struct LinearPage: Equatable, Sendable {
    public var issues: [LinearIssue]
    public var hasNextPage: Bool
    public var endCursor: String?
    public var serverDate: Date?

    public init(issues: [LinearIssue], hasNextPage: Bool, endCursor: String?, serverDate: Date? = nil) {
        self.issues = issues; self.hasNextPage = hasNextPage; self.endCursor = endCursor; self.serverDate = serverDate
    }
}

/// The seam to Linear (Plan X8 Task 8; Ruling 36: the X8 seam pattern). There is NO production conformer on this tree and no
/// URLSession in Sources: the import is dormant until Plan X4's channel core supplies one. Its contract:
/// - it talks to `LinearImport.endpoint` (host `LinearImport.host`, pinned) only, with the engine-only `LINEAR_API_KEY` read
///   into a `TokenHandle` at the moment of use (`LinearImport.apiKey`) — never from argv, the environment, a log or the
///   database, and never in an error it throws;
/// - it sends only the two pinned read queries — `LinearKeyCheck.viewerQuery` and `LinearImport.issuesQuery` (with `$team`,
///   `$cursor` and `$after`) — byte for byte: there is no mutation method, and no write-back in v1 (spec §8.4.11 "later");
/// - every page (Ruling 48, Ruling 47's every-page contract): `issues` returns ONE page, whole, or throws. It throws on any
///   GraphQL `errors` entry — partial `data` beside one included — on a null `data`, `issues` or `nodes`, on a missing
///   `pageInfo`, on a node missing a selected non-null field, and on a complexity or rate-limit cut; it never returns part of
///   a page. The step walks `endCursor` into `after` while `hasNextPage`, and treats anything short of the last page as an
///   incomplete read (the cursor held, one owner alert);
/// - `endCursor` MUST be Linear's keyset (Relay) cursor, stable under concurrent updates and removals: an offset cursor
///   could skip an issue at a page boundary when an earlier one moves or goes away between two page reads;
/// - it returns the response's `Date` header as `LinearPage.serverDate` whenever the response carries one (fix round 1 M7);
/// - it returns at most `first` nodes (a page with more is an incomplete read).
///
/// Carry to X4 (fix round 1): `TokenHandle`'s only exit today is `withPipe` (git's credential helper). The HTTP adapter needs a
/// header-injection exit (`Authorization: <key>`) added to `TokenHandle` itself, never a `String` copy of the key held
/// elsewhere, and every error it throws must be key-free (`TokenHandle.redact`): the step logs `"\(error)"`.
public protocol LinearAPI: Sendable {
    /// `{ viewer { id admin } }` for the key in use.
    func viewer() async throws -> LinearViewer
    /// One page of `LinearImport.issuesQuery`: team key `team` (`$team`), `updatedAt` at or after `cursor` (`$cursor`), the page
    /// after `after` (`$after`; nil for the first), `first` nodes at most.
    func issues(team: String, cursor: Date, after: String?, first: Int) async throws -> LinearPage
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
