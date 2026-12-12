import Foundation
import GRDB

/// Where a company imports issues from.
public enum IssueProvider: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case github, linear
}

/// One company's link to an issue source, table `issueLink` (`"vX5-pr"`): at most one per provider.
public struct IssueLink: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "issueLink"

    public var companyId: String
    public var provider: IssueProvider
    /// `owner/repo` for GitHub, the team key for Linear.
    public var target: String
    /// Only issues carrying this label are imported; nil (a link stored without one): the step polls `IssueImport.defaultLabel`,
    /// never every open issue (fix round 1).
    public var label: String? = nil
    /// Where the last poll stopped (`IssueImportStep.cursorText`: the last issue processed as `<updated_at>#<number>`; Ruling
    /// 46), nil before the first.
    public var cursor: String? = nil
    public var lastPolled: Date? = nil

    public init(companyId: String, provider: IssueProvider, target: String, label: String? = nil, cursor: String? = nil,
                lastPolled: Date? = nil) {
        self.companyId = companyId
        self.provider = provider
        self.target = target
        self.label = label
        self.cursor = cursor
        self.lastPolled = lastPolled
    }

    /// The GitHub repository a `github` link names, nil for a target GitHub cannot have (the step makes no call for it).
    public var githubRepo: GitHubRepoRef? { provider == .github ? GitHubRepoRef.parse(slug: target) : nil }
}

/// The seam a channel core (Plan X4) fills in for `brahma issues <co> link github` (Task 7): whether the company's github
/// channel may read the repository's issues (`issues: read`). Mirrors `LandingGrantChecking`.
public protocol IssueReadGrantChecking: Sendable {
    func issuesReadable(companyId: String, repo: GitHubRepoRef) throws -> Bool
}

/// This tree has no github channel: nothing is readable, so `link github` fails closed until a channel core replaces this.
public struct NoChannelIssueReadChecker: IssueReadGrantChecking {
    let store: Store

    public init(store: Store) { self.store = store }

    public func issuesReadable(companyId: String, repo: GitHubRepoRef) throws -> Bool { false }
}

/// The owner's `link`/`unlink` of an issue source (`brahma issues <co> link github <owner/repo> [--label <l>]`,
/// `unlink github|linear`). `link` needs the channel's read scope on that repository (fail closed: `IssueImport.needsChannelText`)
/// and writes through the owner-only `Store.setIssueLink` (Ruling 21) with a fresh cursor; `unlink` stops the polling and
/// keeps every imported item.
public enum IssueLinkSwitch {
    /// GitHub's label rule as the link stores it: 1 to 50 characters, no newline or control character, trimmed — and no `,`
    /// (fix round 1: GitHub's `labels=` takes a comma-separated list, so one would widen or change the filter).
    public static func validLabel(_ raw: String) -> String? {
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 50, !label.contains(","),
              !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
        else { return nil }
        return label
    }

    @discardableResult
    public static func link(companyId: String, repo: GitHubRepoRef, label: String, store: Store,
                            checker: any IssueReadGrantChecking, owner: OwnerPrincipal) throws -> IssueLink {
        try ProcessRole.refuseInAgentProcess()  // Task 10 fix round 1 (X8-50)
        guard let label = validLabel(label) else { throw WorkError.invalid("a label is 1 to 50 characters on one line, without a comma") }
        guard try checker.issuesReadable(companyId: companyId, repo: repo) else {
            throw WorkError.forbidden(IssueImport.needsChannelText(repo: repo))
        }
        let link = IssueLink(companyId: companyId, provider: .github, target: "\(repo.owner)/\(repo.name)", label: label)
        try store.setIssueLink(link, owner: owner)
        return link
    }

    /// Removes the link; the items it imported stay. Throws `notFound` when there is none.
    @discardableResult
    public static func unlink(companyId: String, provider: IssueProvider, store: Store, owner: OwnerPrincipal) throws -> IssueLink {
        try ProcessRole.refuseInAgentProcess()  // X8-50: before the lookup
        guard let link = try store.issueLink(companyId: companyId, provider: provider) else {
            throw WorkError.notFound("\(provider.rawValue) is not linked")
        }
        try store.clearIssueLink(companyId: companyId, provider: provider, owner: owner)
        return link
    }
}
