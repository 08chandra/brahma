import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 Task 11: a test-only `GitHubAPI` over GitHub's REST v3 (and GraphQL for `issueEdits`), for the owner-run live tests
/// (`LivePRTests`, `LiveIssuesTests`; `BRAHMA_LIVE=1`). Production has no conformer on this tree — X4's channel core supplies
/// the authenticated one — so this lives in the tests and is never built into the engine. It talks only to `api.github.com`
/// over HTTPS, refuses every redirect, follows `Link: rel="next"` only to that host, and never logs the token.
final class LiveGitHubREST: GitHubAPI, @unchecked Sendable {
    static let host = "api.github.com"
    let token: String
    private let session: URLSession

    init(token: String) {
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    struct Unknown: Error, CustomStringConvertible { let description: String }

    // MARK: Transport

    struct Response {
        var status: Int
        var json: Any?
        var next: URL?
        var date: Date?
    }

    func send(_ method: String, _ url: URL, body: Data? = nil) async throws -> Response {
        guard url.scheme == "https", url.host == Self.host else { throw Unknown(description: "refused a request to \(url.host ?? "?")") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("brahma-live-tests", forHTTPHeaderField: "User-Agent")
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Unknown(description: "no HTTP response") }
        let json = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        if (400..<500).contains(http.statusCode) {
            let message = (json as? [String: Any])?["message"] as? String ?? ""
            throw GitHubAPIError.rejected(status: http.statusCode, message: message)
        }
        guard (200..<300).contains(http.statusCode) else { throw Unknown(description: "GitHub answered \(http.statusCode)") }
        return Response(status: http.statusCode, json: json, next: Self.nextLink(http.value(forHTTPHeaderField: "Link")),
                        date: http.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate))
    }

    func url(_ path: String, _ query: [(String, String?)] = []) -> URL {
        var c = URLComponents()
        c.scheme = "https"; c.host = Self.host; c.path = path
        let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        c.queryItems = items.isEmpty ? nil : items
        return c.url!
    }

    func repoPath(_ r: GitHubRepoRef, _ rest: String = "") -> String { "/repos/\(r.owner)/\(r.name)\(rest)" }

    static func nextLink(_ header: String?) -> URL? {
        guard let header else { return nil }
        for part in header.split(separator: ",") where part.contains("rel=\"next\"") {
            guard let open = part.firstIndex(of: "<"), let close = part.firstIndex(of: ">") else { continue }
            guard let url = URL(string: String(part[part.index(after: open)..<close])), url.host == host, url.scheme == "https" else { return nil }
            return url
        }
        return nil
    }

    static func httpDate(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: text)
    }

    static func iso(_ any: Any?) -> Date? {
        guard let text = any as? String else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    /// Every page of an array endpoint (at most `maxPages`; past it `tooManyPages`).
    func pages(_ first: URL, maxPages: Int = 50, key: String? = nil, until found: ((Any) -> Bool)? = nil) async throws -> [Any] {
        var out: [Any] = []
        var next: URL? = first
        var read = 0
        while let url = next {
            guard read < maxPages else { throw GitHubAPIError.tooManyPages(cap: maxPages) }
            let r = try await send("GET", url)
            read += 1
            let items: [Any]
            if let key { items = ((r.json as? [String: Any])?[key] as? [Any]) ?? [] } else { items = (r.json as? [Any]) ?? [] }
            out += items
            if let found, items.contains(where: found) { return out }
            next = r.next
        }
        return out
    }

    // MARK: Decoding

    static func pr(_ any: Any) -> GitHubPR? {
        guard let d = any as? [String: Any], let number = d["number"] as? Int, let head = d["head"] as? [String: Any],
              let base = d["base"] as? [String: Any] else { return nil }
        let mergedAt = iso(d["merged_at"])
        return GitHubPR(number: number, htmlURL: d["html_url"] as? String ?? "", state: d["state"] as? String ?? "",
                        merged: (d["merged"] as? Bool) ?? (mergedAt != nil), headRef: head["ref"] as? String ?? "",
                        headSHA: head["sha"] as? String ?? "", baseRef: base["ref"] as? String ?? "", title: d["title"] as? String ?? "",
                        body: d["body"] as? String ?? "", mergeableState: d["mergeable_state"] as? String,
                        mergeCommitSHA: d["merge_commit_sha"] as? String, baseSHA: base["sha"] as? String, mergedAt: mergedAt)
    }

    // MARK: GitHubAPI

    func repo(_ repo: GitHubRepoRef) async throws -> RepoInfo {
        let d = try await send("GET", url(repoPath(repo))).json as? [String: Any] ?? [:]
        return RepoInfo(visibility: d["visibility"] as? String ?? ((d["private"] as? Bool) == true ? "private" : "public"),
                        defaultBranch: d["default_branch"] as? String ?? "main",
                        allowMergeCommit: d["allow_merge_commit"] as? Bool ?? true, allowSquashMerge: d["allow_squash_merge"] as? Bool ?? true,
                        allowRebaseMerge: d["allow_rebase_merge"] as? Bool ?? true)
    }

    func branch(_ repo: GitHubRepoRef, name: String) async throws -> GitHubBranch? {
        do {
            let d = try await send("GET", url(repoPath(repo, "/branches/\(name)"))).json as? [String: Any]
            guard let sha = (d?["commit"] as? [String: Any])?["sha"] as? String else { return nil }
            return GitHubBranch(sha: sha)
        } catch GitHubAPIError.rejected(404, _) { return nil }
    }

    func openPR(_ repo: GitHubRepoRef, _ request: OpenPullRequest) async throws -> GitHubPR {
        let body = try JSONEncoder().encode(request)
        let r = try await send("POST", url(repoPath(repo, "/pulls")), body: body)
        guard let pr = r.json.flatMap(Self.pr) else { throw Unknown(description: "an unreadable PR") }
        return pr
    }

    func pulls(_ repo: GitHubRepoRef, head: String, state: String) async throws -> [GitHubPR] {
        try await pages(url(repoPath(repo, "/pulls"), [("head", head), ("state", state), ("per_page", "100")])).compactMap(Self.pr)
    }

    func pull(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubPR? {
        do { return try await send("GET", url(repoPath(repo, "/pulls/\(number)"))).json.flatMap(Self.pr) } catch GitHubAPIError.rejected(404, _) {
            return nil
        }
    }

    func checkRuns(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubCheckRun] {
        try await pages(url(repoPath(repo, "/commits/\(sha)/check-runs"), [("filter", "latest"), ("per_page", "100")]), key: "check_runs")
            .compactMap { any in
                guard let d = any as? [String: Any] else { return nil }
                let output = d["output"] as? [String: Any] ?? [:]
                return GitHubCheckRun(name: d["name"] as? String ?? "", headSHA: d["head_sha"] as? String ?? "", status: d["status"] as? String ?? "",
                                      conclusion: d["conclusion"] as? String, title: output["title"] as? String ?? "",
                                      summary: output["summary"] as? String ?? "", text: output["text"] as? String ?? "")
            }
    }

    func reviews(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubReview] {
        try await pages(url(repoPath(repo, "/pulls/\(number)/reviews"), [("per_page", "100")])).compactMap { any in
            guard let d = any as? [String: Any], let id = d["id"] as? Int, let user = (d["user"] as? [String: Any])?["login"] as? String else { return nil }
            return GitHubReview(id: id, user: GitHubUser(login: user), state: d["state"] as? String ?? "", body: d["body"] as? String ?? "",
                                commitId: d["commit_id"] as? String ?? "", authorAssociation: d["author_association"] as? String ?? "NONE",
                                submittedAt: Self.iso(d["submitted_at"]))
        }
    }

    func timeline(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubTimelineEvent] {
        try await pages(url(repoPath(repo, "/issues/\(number)/timeline"), [("per_page", "100")])).compactMap { any in
            guard let d = any as? [String: Any], let event = d["event"] as? String else { return nil }
            return GitHubTimelineEvent(event: event, createdAt: Self.iso(d["created_at"]))
        }
    }

    func commit(_ repo: GitHubRepoRef, sha: String) async throws -> GitHubCommit? {
        do {
            guard let d = try await send("GET", url(repoPath(repo, "/commits/\(sha)"))).json as? [String: Any] else { return nil }
            let verification = (d["commit"] as? [String: Any])?["verification"] as? [String: Any]
            return GitHubCommit(sha: d["sha"] as? String ?? sha, authorLogin: (d["author"] as? [String: Any])?["login"] as? String,
                                committerLogin: (d["committer"] as? [String: Any])?["login"] as? String,
                                verified: verification?["verified"] as? Bool ?? false)
        } catch GitHubAPIError.rejected(404, _) { return nil } catch GitHubAPIError.rejected(422, _) { return nil }
    }

    func commitPulls(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubPR] {
        try await pages(url(repoPath(repo, "/commits/\(sha)/pulls"), [("per_page", "100")])).compactMap(Self.pr)
    }

    func mergePR(_ repo: GitHubRepoRef, number: Int, _ request: MergePullRequest) async throws -> GitHubMergeResult {
        let body = try JSONEncoder().encode(request)
        let d = try await send("PUT", url(repoPath(repo, "/pulls/\(number)/merge")), body: body).json as? [String: Any] ?? [:]
        return GitHubMergeResult(sha: d["sha"] as? String ?? "", merged: d["merged"] as? Bool ?? false, message: d["message"] as? String ?? "")
    }

    func issues(_ repo: GitHubRepoRef, label: String?, state: String, since: String?) async throws -> GitHubIssueList {
        var all: [Any] = []
        var next: URL? = url(repoPath(repo, "/issues"), [("labels", label), ("state", state), ("since", since), ("sort", "updated"),
                                                         ("direction", "asc"), ("per_page", "100")])
        var date: Date?
        while let u = next {
            let r = try await send("GET", u)
            all += (r.json as? [Any]) ?? []
            date = date ?? r.date
            next = r.next
        }
        let issues: [GitHubIssue] = all.compactMap { any in
            guard let d = any as? [String: Any], let number = d["number"] as? Int, let user = (d["user"] as? [String: Any])?["login"] as? String,
                  let updated = Self.iso(d["updated_at"]) else { return nil }
            let labels = (d["labels"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return GitHubIssue(number: number, title: d["title"] as? String ?? "", body: d["body"] as? String ?? "", user: GitHubUser(login: user),
                               htmlURL: d["html_url"] as? String ?? "", isPullRequest: d["pull_request"] != nil, updatedAt: updated,
                               state: d["state"] as? String ?? "", labels: labels)
        }
        return GitHubIssueList(issues: issues, complete: true, serverDate: date)
    }

    func issueEdits(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubIssueEdits {
        let query = """
            query($o: String!, $n: String!, $i: Int!) { repository(owner: $o, name: $n) { issue(number: $i) {
              userContentEdits(first: 100) { nodes { editor { login } editedAt } pageInfo { hasNextPage } }
              timelineItems(first: 100, itemTypes: [RENAMED_TITLE_EVENT]) { nodes { ... on RenamedTitleEvent { actor { login } createdAt } }
                pageInfo { hasNextPage } } } } }
            """
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["o": repo.owner, "n": repo.name, "i": number]])
        let r = try await send("POST", url("/graphql"), body: body)
        guard let root = r.json as? [String: Any], root["errors"] == nil,
              let issue = (((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["issue"] as? [String: Any]) else {
            throw Unknown(description: "the issue's edit history could not be read")
        }
        let edits = issue["userContentEdits"] as? [String: Any] ?? [:]
        let renames = issue["timelineItems"] as? [String: Any] ?? [:]
        var out: [GitHubIssueEdit] = []
        for node in edits["nodes"] as? [[String: Any]] ?? [] {
            guard let at = Self.iso(node["editedAt"]) else { continue }
            out.append(GitHubIssueEdit(editor: (node["editor"] as? [String: Any])?["login"] as? String, editedAt: at, kind: .body))
        }
        for node in renames["nodes"] as? [[String: Any]] ?? [] {
            guard let at = Self.iso(node["createdAt"]) else { continue }
            out.append(GitHubIssueEdit(editor: (node["actor"] as? [String: Any])?["login"] as? String, editedAt: at, kind: .title))
        }
        let more = ((edits["pageInfo"] as? [String: Any])?["hasNextPage"] as? Bool ?? true)
            || ((renames["pageInfo"] as? [String: Any])?["hasNextPage"] as? Bool ?? true)
        return GitHubIssueEdits(edits: out.sorted { $0.editedAt < $1.editedAt }, complete: !more)
    }

    func comment(_ repo: GitHubRepoRef, issue: Int, body: String) async throws -> GitHubIssueComment {
        let data = try JSONSerialization.data(withJSONObject: ["body": body])
        let d = try await send("POST", url(repoPath(repo, "/issues/\(issue)/comments")), body: data).json as? [String: Any] ?? [:]
        guard let id = d["id"] as? Int else { throw Unknown(description: "an unreadable comment") }
        return GitHubIssueComment(id: id, body: d["body"] as? String ?? "", userLogin: (d["user"] as? [String: Any])?["login"] as? String)
    }

    func comments(_ repo: GitHubRepoRef, issue: Int, since: String?, maxPages: Int,
                  until found: @escaping @Sendable (GitHubIssueComment) -> Bool) async throws -> [GitHubIssueComment] {
        func decode(_ any: Any) -> GitHubIssueComment? {
            guard let d = any as? [String: Any], let id = d["id"] as? Int else { return nil }
            return GitHubIssueComment(id: id, body: d["body"] as? String ?? "", userLogin: (d["user"] as? [String: Any])?["login"] as? String)
        }
        return try await pages(url(repoPath(repo, "/issues/\(issue)/comments"), [("since", since), ("per_page", "100")]), maxPages: maxPages,
                               until: { decode($0).map(found) ?? false }).compactMap(decode)
    }

    func viewerLogin() async throws -> String {
        guard let login = (try await send("GET", url("/user")).json as? [String: Any])?["login"] as? String else {
            throw Unknown(description: "no login")
        }
        return login
    }

    // MARK: The live tests' own setup calls (never the engine's)

    /// `POST /repos/{o}/{r}/issues`: the issue number.
    func createIssue(_ repo: GitHubRepoRef, title: String, body: String, labels: [String]) async throws -> Int {
        let data = try JSONSerialization.data(withJSONObject: ["title": title, "body": body, "labels": labels])
        guard let n = (try await send("POST", url(repoPath(repo, "/issues")), body: data).json as? [String: Any])?["number"] as? Int else {
            throw Unknown(description: "no issue number")
        }
        return n
    }

    /// `PATCH /repos/{o}/{r}/issues/{n}` to closed (the live tests' cleanup).
    func closeIssue(_ repo: GitHubRepoRef, number: Int) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["state": "closed"])
        _ = try await send("PATCH", url(repoPath(repo, "/issues/\(number)")), body: data)
    }

    /// `POST /repos/{o}/{r}/pulls/{n}/reviews` with `event: APPROVE` on `sha` (the teammate's review).
    func approve(_ repo: GitHubRepoRef, number: Int, sha: String) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["commit_id": sha, "event": "APPROVE", "body": "live test approval"])
        _ = try await send("POST", url(repoPath(repo, "/pulls/\(number)/reviews")), body: data)
    }

    /// `DELETE /repos/{o}/{r}/git/refs/heads/{branch}` (the live tests' cleanup of their own `brahma/` branches).
    func deleteBranch(_ repo: GitHubRepoRef, _ branch: String) async throws {
        _ = try await send("DELETE", url(repoPath(repo, "/git/refs/heads/\(branch)")))
    }
}
