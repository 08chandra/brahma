import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Task 9 review minors (Ruling X8-49): the engine's squash title neutralises what GitHub reads in a commit title (references,
/// mentions, links, skip-CI tokens, hidden characters), the closing-keyword check misses no spelling GitHub could fold, and the
/// merge card shows the whole title.
@Suite(.scratch) struct EngineTextTests {
    static let wj = PRBody.neutralizer

    @Test func titleIsNeutralisedLikeThePRTitle() {
        let see = MergePullRequest.engineText(key: "APP-1", title: "see #5 and @octo at https://x.example, GH-7", number: 4, tainted: false).title
        #expect(see == "APP-1: see #\(Self.wj)5 and @\(Self.wj)octo at https:\(Self.wj)//x.example, GH\(Self.wj)-7 (PR 4)")
        #expect(!see.contains("#5") && !see.contains("@octo") && !see.contains("://") && !see.contains("GH-7"))

        // Skip-CI tokens are removed, any case, wherever they stand.
        for token in ["[skip ci]", "[ci skip]", "[no ci]", "[skip actions]", "[actions skip]", "skip-checks: true", "[SKIP CI]",
                      "Skip-Checks:true", "[skip  ci]"] {
            let t = MergePullRequest.engineText(key: "APP-2", title: "Speed up \(token) build", number: 9, tainted: false).title
            #expect(t == "APP-2: Speed up build (PR 9)", "\(token): \(t)")
            #expect(!MergePullRequest.hasSkipCI(t))
        }
        // A title that is nothing but a token keeps the key alone.
        #expect(MergePullRequest.engineText(key: "APP-3", title: "[skip ci]", number: 2, tainted: false).title == "APP-3 (PR 2)")

        // Bidi and zero-width characters are dropped (the neutraliser is the only invisible character left).
        let bidi = MergePullRequest.engineText(key: "APP-4", title: "a\u{202E}b\u{200B}c\u{2066}d\u{FEFF}e", number: 1, tainted: false).title
        #expect(bidi == "APP-4: abcde (PR 1)")
        // Neither text can close an issue or skip CI.
        for title in ["see #5", "[skip ci] Fixes #3", "fix\u{200B}es #3"] {
            let text = MergePullRequest.engineText(key: "APP-5", title: title, number: 3, tainted: false)
            #expect(!GitHubClosing.mayClose(text.title) && !MergePullRequest.hasSkipCI(text.title + text.message), "\(title): \(text)")
        }
    }

    @Test func closingKeywordsFoldAndNeedNoBoundary() {
        for text in ["clo\u{017F}es #3", "hotfixes #3", "FIXES#3", "re\u{017F}olved #3", "ﬁxes #3", "clo\u{200B}ses #3"] {
            #expect(GitHubClosing.mayClose(text), "\(text)")
        }
        for text in ["Fix the login bug", "Add #hashtag support", "Fixtures and closets"] {
            #expect(!GitHubClosing.mayClose(text), "\(text)")
        }
        // Over-matching only costs the title: the engine falls back to the key.
        #expect(MergePullRequest.engineText(key: "APP-6", title: "hotfixes #3", number: 5, tainted: false).title == "APP-6 (PR 5)")
        #expect(MergePullRequest.engineText(key: "APP-6", title: "clo\u{017F}es #3", number: 5, tainted: false).title == "APP-6 (PR 5)")
    }

    /// (g) The fake closes issues for every reference form GitHub reads after a closing keyword.
    @Test func fakeReadsEveryReferenceForm() {
        #expect(FakeGitHub.closingReferences("Fixes #3") == [3])
        #expect(FakeGitHub.closingReferences("closes: #4") == [4])
        #expect(FakeGitHub.closingReferences("fixes acme/app#5") == [5])
        #expect(FakeGitHub.closingReferences("Resolves https://github.com/acme/app/issues/6") == [6])
        #expect(FakeGitHub.closingReferences("fix GH-7") == [7])
        #expect(FakeGitHub.closingReferences("Fixed #8 and resolved gh-9") == [8, 9])
        #expect(FakeGitHub.closingReferences("see #5").isEmpty)
        // Every engine text is clean under the stronger fake too.
        for title in ["fixes acme/app#5", "Resolves https://github.com/acme/app/issues/6", "fix GH-7", "see #5"] {
            let t = MergePullRequest.engineText(key: "APP-8", title: title, number: 2, tainted: false)
            #expect(FakeGitHub.closingReferences(t.title + "\n\n" + t.message).isEmpty, "\(title): \(t)")
        }
    }

    @Test func mergeCardShowsTheWholeTitle() {
        let long = String(repeating: "@#", count: 100)   // 200 characters, each neutralised: the title grows past 400
        let text = MergePullRequest.engineText(key: "APP-7", title: long, number: 12, tainted: false)
        #expect(text.title.count > 220)
        let merge = PRActionDigest.Merge(number: 12, head: String(repeating: "a", count: 40), method: .squash, base: "main",
                                         commitTitle: text.title, commitMessage: text.message)
        let line = PRActionCard.commitText(merge, tainted: false)
        #expect(line.contains(Store.flat(text.title, max: PRActionCard.commitTitleMax)))
        #expect(PRActionCard.commitTitleMax >= MergePullRequest.maxTitle)
        #expect(text.title.count <= MergePullRequest.maxTitle)
    }
}
