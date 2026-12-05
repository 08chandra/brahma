import Foundation
@testable import BrahmaCore

/// An in-memory Linear for the issue import's tests (Plan X8 Task 8): one workspace (`acme`), teams by key, issues with a
/// workflow state type and an `updatedAt` (Linear's own field; the pinned query does not select it, so it never reaches the
/// engine), and the key's `viewer`. `issues(team:cursor:first:)` answers the pinned query (`LinearImport.issuesQuery`): the
/// team's issues whose state type is neither `completed` nor `canceled` and whose `updatedAt` is strictly after `cursor`, in
/// Linear's default order (creation) — at most `first`, unless `overfill` makes it a conformer that ignores `first`. Every call
/// is logged (`requests`: `viewer`, `issues team=ENG cursor=<ISO> first=50`); `onRequest` runs a hook on each one first.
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
    }

    private let lock = NSLock()
    private var records: [Record] = []
    private var viewerResult: Result<LinearViewer, FakeLinearError> = .success(LinearViewer(id: "user-1", admin: false))
    private var issuesError: FakeLinearError?
    private var log: [String] = []
    private var hook: (@Sendable (String) -> Void)?
    private var overfill = false
    private var date: Date?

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

    func issues(team: String, cursor: Date, first: Int) async throws -> LinearPage {
        logged("issues team=\(team) cursor=\(ISO8601DateFormatter().string(from: cursor)) first=\(first)")
        return try lock.withLock {
            if let issuesError { throw issuesError }
            let matching = records.filter { $0.team == team && !["completed", "canceled"].contains($0.stateType) && $0.updatedAt > cursor }
                .sorted { $0.number < $1.number }
            let page = overfill ? matching : Array(matching.prefix(first))
            let nodes = page.map { r in
                LinearIssue(id: "uuid-\(r.team)-\(r.number)", identifier: r.shownIdentifier, title: r.title, description: r.description,
                            url: r.url ?? "https://linear.app/acme/issue/\(r.shownIdentifier)/\(Self.slug(r.title))",
                            creator: (r.creatorEmail == nil && r.creatorName == nil) ? nil : LinearCreator(email: r.creatorEmail, name: r.creatorName))
            }
            return LinearPage(issues: nodes, serverDate: date)
        }
    }

    /// Linear's URL slug of a title: lowercase words joined by hyphens.
    static func slug(_ title: String) -> String {
        let words = title.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : " " }
        return String(words).split(separator: " ").prefix(8).joined(separator: "-")
    }
}
