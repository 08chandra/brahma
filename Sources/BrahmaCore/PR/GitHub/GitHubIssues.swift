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

/// What `GitHubAPI.issues` returns (Ruling 47): the issues, whether that is every page with `updated_at ≥ since` (`complete`;
/// a conformer that stopped early says false), and GitHub's response `Date` when it was read (`serverDate`).
public struct GitHubIssueList: Equatable, Sendable {
    public var issues: [GitHubIssue]
    public var complete: Bool
    public var serverDate: Date?

    public init(issues: [GitHubIssue], complete: Bool, serverDate: Date? = nil) {
        self.issues = issues; self.complete = complete; self.serverDate = serverDate
    }
}

/// One edit of an issue as GitHub reports it: a body edit (`userContentEdits.nodes`: `editor.login`, `editedAt`) or — Ruling
/// X8-43b — a title rename (the timeline's `RenamedTitleEvent`: `actor.login`, `createdAt`), since GitHub keeps the two apart.
/// `editor` is nil when the account is gone or hidden (a ghost) — never trusted; `editedAt` is GitHub's clock.
public struct GitHubIssueEdit: Equatable, Sendable {
    public enum Kind: String, Sendable { case body, title }

    public var editor: String?
    public var editedAt: Date
    public var kind: Kind

    public init(editor: String?, editedAt: Date, kind: Kind = .body) {
        self.editor = editor; self.editedAt = editedAt; self.kind = kind
    }
}

/// The edit history of one issue (Rulings X8-43, X8-43b): every body edit AND every title rename GitHub returned, oldest first,
/// and whether that is all of them (`complete` = neither list has a further page; a paged-out or truncated history is never
/// trusted). A conformer that cannot read either list throws — the whole issue is then untrusted. `unedited` is an issue nobody
/// edited or renamed.
public struct GitHubIssueEdits: Equatable, Sendable {
    public var edits: [GitHubIssueEdit]
    public var complete: Bool

    public init(edits: [GitHubIssueEdit], complete: Bool) {
        self.edits = edits; self.complete = complete
    }

    public static let unedited = GitHubIssueEdits(edits: [], complete: true)
}

/// How a GitHub issue becomes a backlog item (spec §8.5.2, §9.4, decision 18): its title and body are EXTERNAL text
/// (`ExternalText`, never instructions), bounded by `limits` — cut with a marker, never stretched — and the item carries its
/// origin (`ItemOrigin`) and its trust at import: the author listed (`TrustList.isTrusted(login:)`) AND — Ruling X8-43 — never
/// edited by an account that is not (`untrustedEditor`: an unreadable, paged-out or editor-less history counts as an untrusted
/// edit). Anything else is tainted at creation; an edit after import only ever narrows trust (`Store.recheckImportedIssue`).
///
/// Comments are not imported in v1 (the brief). When they are, each comment is judged by the same rule as the issue: trusted
/// only if its author and every account that edited it are listed; everything else EXTERNAL and tainting its reader.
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

    /// The label `brahma issues <co> link github <owner/repo>` polls without `--label` (and the step polls for a link stored
    /// with none: never every open issue).
    public static let defaultLabel = "brahma"

    /// Ruling 45: consecutive syncs an imported, still-trusted item's edit history may be unreadable (the item held, the cursor
    /// never passing it) before it is downgraded, fail closed.
    public static let maxHistoryMisses = 3

    /// An imported issue's origin: `https://github.com/<owner>/<name>/issues/<number>`, from the linked repository and the
    /// number alone (fix round 1), owner and name lowercased (Ruling 47: GitHub's names are case-insensitive, so relinking
    /// `Acme/App` as `acme/app` finds the same items instead of importing them twice).
    public static func originURL(repo: GitHubRepoRef, number: Int) -> String {
        canonicalOriginURL("https://github.com/\(repo.owner)/\(repo.name)/issues/\(number)")
    }

    /// Ruling X8-44: THE one canonical form of an origin URL, used by every comparison (the import, the re-check, the lookup
    /// `Store.itemByOrigin`, `PRBodyInputs.fixes`, the `"vX5-pr-9"` migration): `<scheme>://<host>/<owner>/<name>/…` with the
    /// scheme, host, owner and name lowercased (GitHub's are case-insensitive) and the rest — `issues/<number>` — kept as is.
    /// Anything not of that shape is returned unchanged.
    public static func canonicalOriginURL(_ url: String) -> String {
        var parts = url.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 5, parts[0].hasSuffix(":"), parts[1].isEmpty else { return url }
        for i in [0, 2, 3, 4] { parts[i] = parts[i].lowercased() }
        return parts.joined(separator: "/")
    }

    /// The canonical origin of `repo`'s issues up to the number (`…/issues/`).
    static func originPrefix(repo: GitHubRepoRef) -> String {
        canonicalOriginURL("https://github.com/\(repo.owner)/\(repo.name)/issues/")
    }

    /// What the import of one issue holds once typed: both texts EXTERNAL and naming their source, the author's trust, and the
    /// hash of (title, body) as GitHub reported them (`Store.recheckImportedIssue` compares it on every later `updated_at`).
    public struct Snapshot: Equatable, Sendable {
        public var number: Int
        public var url: String
        /// `user.login` as GitHub reported it (compared through `TrustList.normalize`).
        public var author: String
        public var title: ExternalText
        public var body: ExternalText
        /// The author listed and no edit by an unlisted account (`untrustedEditor` nil).
        public var trusted: Bool
        /// Ruling X8-43: the first account not on the trust list that edited or renamed the issue (`unknown` for one GitHub does
        /// not name, a history it did not finish, or one it could not give); nil when every edit is a listed account's. The
        /// whole history is judged on every read (Ruling X8-43c: no timestamp cutoff — edit times are not an ordering).
        public var editor: String?
        public var hash: String
        public var updatedAt: Date

        /// The source a reader of an untrusted import is tainted with.
        public var source: String { IssueImport.taintSource(number: String(number), login: author, editor: editor) }
    }

    /// Whether `issue` is one the import takes at all: not a pull request, and a title left once flattened (refused, never padded).
    public static func importable(_ issue: GitHubIssue) -> Bool { !issue.isPullRequest && boundedTitle(issue.title) != nil }

    /// The snapshot of an issue of `repo`, or nil when it is not `importable`. `edits` is the issue's whole edit history as read
    /// (nil: it could not be read — untrusted), judged in full every time (Ruling X8-43c). Trust needs the author listed and no
    /// untrusted edit. The history is judged for a listed author, and for any author whose history was read (fix round 1: an
    /// imported item still trusted is re-judged even when its author was unlisted since); an unlisted author's issue whose
    /// history was not read is untrusted whatever it holds, and its source names the author alone. The origin URL is built
    /// from `repo` and the number (fix round 1), never taken from GitHub's `html_url`.
    public static func snapshot(_ issue: GitHubIssue, repo: GitHubRepoRef, trust: TrustList, edits: GitHubIssueEdits?) -> Snapshot? {
        guard importable(issue), let title = boundedTitle(issue.title) else { return nil }
        let editor = trust.isTrusted(githubLogin: issue.user.login) || edits != nil ? untrustedEditor(in: edits, trust: trust) : nil
        let source = taintSource(number: String(issue.number), login: issue.user.login, editor: editor)
        return Snapshot(number: issue.number, url: originURL(repo: repo, number: issue.number), author: issue.user.login,
                        title: ExternalText(text: title, source: source),
                        body: ExternalText(text: boundedBody(issue.body, bytes: issue.body.utf8.count), source: source),
                        trusted: trust.isTrusted(githubLogin: issue.user.login) && editor == nil, editor: editor,
                        hash: contentHash(title: issue.title, body: issue.body),
                        updatedAt: issue.updatedAt)
    }

    /// Ruling X8-43 — fail closed: the login of the first edit or rename by an account not on the trust list; `unknown` when the
    /// history could not be read (nil), was not complete, or names no editor; nil only when every edit is a listed account's.
    /// Every edit counts, whatever its `editedAt` (Ruling X8-43c: an edit can surface late or carry a skewed time, so there is
    /// no cutoff; re-judging an edit already judged is harmless because trust only ever narrows). Trust is never widened by
    /// this: an issue nobody edited gives nil.
    public static func untrustedEditor(in edits: GitHubIssueEdits?, trust: TrustList) -> String? {
        guard let edits, edits.complete else { return "unknown" }
        for edit in edits.edits {
            guard let login = edit.editor else { return "unknown" }
            guard trust.isTrusted(githubLogin: login) else { return shownLogin(login) }
        }
        return nil
    }

    /// The taint source of an untrusted import: `github issue #<n> by <login>`, with ` (edited by <editor>)` when an unlisted
    /// account edited it (Ruling X8-43). Logins are shown only in GitHub's own charset (letters, digits, hyphens, at most 39),
    /// else `unknown`: the source line is engine text.
    public static func taintSource(number: String?, login: String?, editor: String? = nil) -> String {
        "github issue #\(shownNumber(number)) by \(shownLogin(login))" + (editor.map { " (edited by \(shownLogin($0)))" } ?? "")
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

    /// The marker a cut body ends with (engine text; `bytes` is what the tracker — `provider`, GitHub unless named — holds).
    public static func truncationMarker(bytes: Int, provider: String = "GitHub") -> String {
        "\n\n[truncated by Brahma: the issue body is \(bytes) bytes on \(provider); only its beginning is kept]"
    }

    /// The body kept for the item: at most `limits.bodyBytes` bytes and `maxChars` characters (the item's own description
    /// cap), cut on a character boundary and ending with `truncationMarker` when anything was dropped.
    public static func boundedBody(_ body: String, bytes: Int, maxBytes: Int = limits.bodyBytes, maxChars: Int? = nil,
                                   provider: String = "GitHub") -> String {
        let maxChars = maxChars ?? Store.maxDescription
        guard body.utf8.count > maxBytes || body.count > maxChars else { return body }
        let marker = truncationMarker(bytes: bytes, provider: provider)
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
