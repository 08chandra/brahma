import Foundation

/// One comment on a GitHub issue (`GET`/`POST /repos/{o}/{r}/issues/{number}/comments`, Plan X8 Task 9): its id, its body as
/// GitHub holds it, and the login GitHub names as its author (nil when it names none). The engine only ever looks for its own
/// marker in `body` (`IssueComment.marker`); the text is never shown to an agent.
public struct GitHubIssueComment: Equatable, Sendable {
    public var id: Int
    public var body: String
    public var userLogin: String?

    public init(id: Int, body: String, userLogin: String?) {
        self.id = id; self.body = body; self.userLogin = userLogin
    }
}
