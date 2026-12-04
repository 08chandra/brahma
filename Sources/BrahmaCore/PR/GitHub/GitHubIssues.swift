import Foundation

/// One issue as the engine reads it (`GET /repos/{o}/{r}/issues?labels=<l>&state=open&since=<cursor>`, Plan X8 Task 7). The
/// endpoint lists pull requests too (`pull_request` present): `isPullRequest`, never imported. `title`, `body` (null reads as
/// empty) and `user.login` are EXTERNAL text whatever the author; `IssueImport.snapshot` types them.
public struct GitHubIssue: Equatable, Sendable {
    public var number: Int
    public var title: String
    public var body: String
    /// `user`: who opened the issue (GitHub does not say who edited it since).
    public var user: GitHubUser
    /// `html_url`: the item's origin, unique per company.
    public var htmlURL: String
    /// `pull_request` is present.
    public var isPullRequest: Bool
    /// `updated_at`: the poll's cursor (`since`).
    public var updatedAt: Date
    /// `open` or `closed`.
    public var state: String
    /// `labels[].name`.
    public var labels: [String]

    public init(number: Int, title: String, body: String, user: GitHubUser, htmlURL: String, isPullRequest: Bool, updatedAt: Date,
                state: String, labels: [String]) {
        self.number = number; self.title = title; self.body = body; self.user = user; self.htmlURL = htmlURL
        self.isPullRequest = isPullRequest; self.updatedAt = updatedAt; self.state = state; self.labels = labels
    }
}

/// How a GitHub issue becomes a backlog item (spec §8.5.2, §9.4, decision 18): its title and body are EXTERNAL text
/// (`ExternalText`, never instructions), bounded by `limits` — cut with a marker, never stretched — and the item carries its
/// origin (`ItemOrigin`) and its author's trust at import (`TrustList.isTrusted(login:)`). An unlisted author's item is
/// tainted at creation; an edit after import only ever narrows trust (`Store.recheckImportedIssue`). Comments are not imported.
public enum IssueImport {
    /// What one poll may import and how much of an issue is kept. Refused or truncated, never stretched.
    public struct Limits: Equatable, Sendable {
        /// Issues per poll (the oldest-updated first; the rest come next poll).
        public var perPoll: Int
        /// Characters of title kept (GitHub allows 256; the item's own cap is `Store.maxTitle`).
        public var titleChars: Int
        /// Bytes of body kept (the item's description also keeps its own cap, `Store.maxDescription` characters).
        public var bodyBytes: Int
    }

    public static let limits = Limits(perPoll: 50, titleChars: 200, bodyBytes: 65_536)

    /// The label `brahma issues <co> link github <owner/repo>` polls without `--label`.
    public static let defaultLabel = "brahma"

    /// What the import of one issue holds once typed: both texts EXTERNAL and naming their source, the author's trust, and the
    /// hash of (title, body) as GitHub reported them (`Store.recheckImportedIssue` compares it on every later `updated_at`).
    public struct Snapshot: Equatable, Sendable {
        public var number: Int
        public var url: String
        /// `user.login` as GitHub reported it (compared through `TrustList.normalize`).
        public var author: String
        public var title: ExternalText
        public var body: ExternalText
        public var trusted: Bool
        public var hash: String
        public var updatedAt: Date

        /// The source a reader of an untrusted import is tainted with.
        public var source: String { IssueImport.taintSource(number: String(number), login: author) }
    }

    /// The snapshot of an issue, or nil when it is not imported: a pull request, or a title that is empty once flattened
    /// (refused, never padded).
    public static func snapshot(_ issue: GitHubIssue, trust: TrustList) -> Snapshot? {
        guard !issue.isPullRequest, let title = boundedTitle(issue.title) else { return nil }
        let source = taintSource(number: String(issue.number), login: issue.user.login)
        return Snapshot(number: issue.number, url: issue.htmlURL, author: issue.user.login,
                        title: ExternalText(text: title, source: source),
                        body: ExternalText(text: boundedBody(issue.body, bytes: issue.body.utf8.count), source: source),
                        trusted: trust.isTrusted(login: issue.user.login), hash: contentHash(title: issue.title, body: issue.body),
                        updatedAt: issue.updatedAt)
    }

    /// The taint source of an untrusted import: `github issue #<n> by <login>`. The login is shown only in GitHub's own
    /// charset (letters, digits, hyphens, at most 39), else `unknown`: the source line is engine text.
    public static func taintSource(number: String?, login: String?) -> String {
        "github issue #\(shownNumber(number)) by \(shownLogin(login))"
    }

    static func shownNumber(_ number: String?) -> String {
        guard let number, !number.isEmpty, number.count <= 12, number.allSatisfy(\.isNumber) else { return "?" }
        return number
    }

    static func shownLogin(_ login: String?) -> String {
        guard let login else { return "unknown" }
        let kept = String(login.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }.prefix(39)
            .map(Character.init))
        return kept.isEmpty ? "unknown" : kept
    }

    /// The title as one line (newlines become spaces, trimmed), at most `limits.titleChars` characters — the last one an
    /// ellipsis when cut; nil when nothing is left.
    public static func boundedTitle(_ raw: String) -> String? {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        guard flat.count > limits.titleChars else { return flat }
        return String(flat.prefix(limits.titleChars - 1)) + "…"
    }

    /// The marker a cut body ends with (engine text; `bytes` is what GitHub holds).
    public static func truncationMarker(bytes: Int) -> String {
        "\n\n[truncated by Brahma: the issue body is \(bytes) bytes on GitHub; only its beginning is kept]"
    }

    /// The body kept for the item: at most `limits.bodyBytes` bytes and `maxChars` characters (the item's own description
    /// cap), cut on a character boundary and ending with `truncationMarker` when anything was dropped.
    public static func boundedBody(_ body: String, bytes: Int, maxBytes: Int = limits.bodyBytes, maxChars: Int? = nil) -> String {
        let maxChars = maxChars ?? Store.maxDescription
        guard body.utf8.count > maxBytes || body.count > maxChars else { return body }
        let marker = truncationMarker(bytes: bytes)
        let budgetChars = max(0, maxChars - marker.count), budgetBytes = max(0, maxBytes - marker.utf8.count)
        var cut = String(body.prefix(budgetChars))
        if cut.utf8.count > budgetBytes {
            var end = cut.utf8.index(cut.utf8.startIndex, offsetBy: budgetBytes)
            while end > cut.startIndex, end.samePosition(in: cut) == nil { end = cut.utf8.index(before: end) }
            cut = String(cut[..<end])
        }
        return cut + marker
    }

    /// SHA-256 (hex) of the title and body exactly as GitHub reported them: any edit of either changes it.
    public static func contentHash(title: String, body: String) -> String {
        PRBody.hex(SHA256.hash(Data((title + "\u{0}" + body).utf8)))
    }

    /// What `brahma issues <co> link github` says without a channel core: fail closed (Task 1's `NoChannelGrantChecker` shape).
    public static func needsChannelText(repo: GitHubRepoRef) -> String {
        "issue import needs a github channel with the read scope on \(repo.owner)/\(repo.name) (issues: read); see brahma accounts grant"
    }
}
