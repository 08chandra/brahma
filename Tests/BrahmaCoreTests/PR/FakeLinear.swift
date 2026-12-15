import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// An in-memory Linear for the issue import's tests (Plan X8 Task 8): one workspace (`acme`, renamable), teams by key, issues
/// with a workflow state type and an `updatedAt`, and the key's `viewer`. `issues(team:cursor:after:first:)` answers the
/// pinned query (`LinearImport.issuesQuery`, fix round 1): the team's issues whose state type is neither `completed` nor
/// `canceled` and whose `updatedAt` is at or after `cursor`, ordered by `updatedAt` NEWEST first (the import must not rely on
/// the order), `first` a page from the opaque `after` cursor (`p<offset>`), with `pageInfo`. The page set is computed afresh
/// on every call, as Linear's is. Faults: `overfill` (a page ignores `first`), `brokenPage` (that page says `hasNextPage` with
/// no `endCursor`), `failPage` (that page throws). Every call is logged (`requests`: `viewer`,
/// `issues team=ENG cursor=<ISO> after=<c|-> first=50`); `onRequest` runs a hook on each one first.
final class FakeLinear: LinearAPI, @unchecked Sendable {
    struct Record: Equatable {
        var number: Int
        var team = "ENG"
        var title: String
        var description: String?
        /// `creator.email` (nil with `creatorName`: a user Linear does not name by address; both nil: no creator at all).
        var creatorEmail: String?
        var creatorName: String? = "Someone"
        var stateType = "unstarted"
        var updatedAt: Date
        /// `url` as a (hostile) response gives it; nil: Linear's own form with a slug of the title.
        var url: String? = nil
        /// `identifier` as a response gives it; nil: `<team>-<number>`.
        var identifier: String? = nil

        var shownIdentifier: String { identifier ?? "\(team)-\(number)" }
        /// The node id (stable whatever the URL or identifier); nil: `uuid-<number>`.
        var nodeId: String? = nil
    }

    private let lock = NSLock()
    private var records: [Record] = []
    private var viewerResult: Result<LinearViewer, FakeLinearError> = .success(LinearViewer(id: "user-1", admin: false))
    private var issuesError: FakeLinearError?
    private var log: [String] = []
    private var hook: (@Sendable (String) -> Void)?
    private var overfill = false
    private var date: Date?
    private var brokenPage: Int?
    private var failPage: Int?
    private var workspace = "acme"

    struct FakeLinearError: Error, Equatable, CustomStringConvertible {
        var message: String
        var description: String { message }
    }

    var requests: [String] { lock.withLock { log } }
    func update(_ change: (inout [Record]) -> Void) { lock.withLock { change(&records) } }
    func setViewer(_ result: Result<LinearViewer, FakeLinearError>) { lock.withLock { viewerResult = result } }
    func failIssues(_ error: FakeLinearError?) { lock.withLock { issuesError = error } }
    func onRequest(_ hook: (@Sendable (String) -> Void)?) { lock.withLock { self.hook = hook } }
    /// A conformer that returns every match whatever `first` says.
    func ignoreFirst(_ on: Bool) { lock.withLock { overfill = on } }
    /// The response's `Date` header (nil: none read).
    func serverDate(_ at: Date?) { lock.withLock { date = at } }
    /// Page `n` (1-based) says `hasNextPage` with no `endCursor`; nil: none.
    func breakPage(_ n: Int?) { lock.withLock { brokenPage = n } }
    /// Page `n` (1-based) throws; nil: none.
    func failOnPage(_ n: Int?) { lock.withLock { failPage = n } }
    /// The workspace's urlKey (every issue URL moves with it).
    func renameWorkspace(_ key: String) { lock.withLock { workspace = key } }

    private func logged(_ line: String) {
        let hook = lock.withLock { () -> (@Sendable (String) -> Void)? in
            log.append(line)
            return self.hook
        }
        hook?(line)
    }

    func viewer() async throws -> LinearViewer {
        logged("viewer")
        return try lock.withLock { try viewerResult.get() }
    }

    func issues(team: String, cursor: Date, after: String?, first: Int) async throws -> LinearPage {
        logged("issues team=\(team) cursor=\(ISO8601DateFormatter().string(from: cursor)) after=\(after ?? "-") first=\(first)")
        return try lock.withLock {
            if let issuesError { throw issuesError }
            let offset = after.flatMap { $0.hasPrefix("p") ? Int($0.dropFirst()) : nil } ?? 0
            let pageNumber = first > 0 ? offset / first + 1 : 1
            if failPage == pageNumber { throw FakeLinearError(message: "GraphQL error: query complexity cut on page \(pageNumber)") }
            let matching = records.filter { $0.team == team && !["completed", "canceled"].contains($0.stateType) && $0.updatedAt >= cursor }
                .sorted { ($0.updatedAt, $0.number) > ($1.updatedAt, $1.number) }
            let slice = Array(matching.dropFirst(offset))
            let page = overfill ? slice : Array(slice.prefix(first))
            let next = offset + page.count
            let more = next < matching.count
            let nodes = page.map { r in
                LinearIssue(id: r.nodeId ?? "uuid-\(r.number)", identifier: r.shownIdentifier, title: r.title, description: r.description,
                            url: r.url ?? "https://linear.app/\(workspace)/issue/\(r.shownIdentifier)/\(Self.slug(r.title))", updatedAt: r.updatedAt,
                            creator: (r.creatorEmail == nil && r.creatorName == nil) ? nil : LinearCreator(email: r.creatorEmail, name: r.creatorName))
            }
            if brokenPage == pageNumber { return LinearPage(issues: nodes, hasNextPage: true, endCursor: nil, serverDate: date) }
            return LinearPage(issues: nodes, hasNextPage: more, endCursor: more ? "p\(next)" : nil, serverDate: date)
        }
    }

    /// Linear's URL slug of a title: lowercase words joined by hyphens.
    static func slug(_ title: String) -> String {
        let words = title.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : " " }
        return String(words).split(separator: " ").prefix(8).joined(separator: "-")
    }
}
