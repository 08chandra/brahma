import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// O19 fix round 3: `brahma items confirm-client` prints the exact text it confirms, and confirms no other: it asks on a terminal,
/// and without one it takes `--digest`, the digest it printed with the text.
@Suite(.scratch, .processTier) struct ConfirmClientCommandTests {
    struct Rig {
        let home: PlanOCommandGateTests.Home
        let item: WorkItem, ask: Ask
        var store: Store { home.store }

        init(title: String = "Add export", description: String = "First line\nSecond line") throws {
            let home = try PlanOCommandGateTests.Home()
            try home.client("laptop")
            let principal = OwnerClientPrincipal.testing(clientId: "laptop", name: "laptop")
            (item, ask) = try OwnerPrincipal.simulatingOwnerClientProcess {
                (try home.store.proposeItemFromClient(companyId: home.company.id, title: title, description: description, type: .task,
                                                      principal: principal),
                 try home.store.fileClientAsk(companyId: home.company.id, kind: .info, category: nil, title: "Which region?",
                                              question: "EU or US", principal: principal))
            }
            self.home = home
        }
        func confirmed() throws -> Bool { try store.workItem(id: item.id)?.clientConfirmedAt != nil }
        func digest(_ ref: String) throws -> String { try store.clientProposalText(companyId: home.company.id, ref: ref).digest }
    }

    @Test func withoutATerminalItShowsTheTextAndNamesTheDigest() throws {
        let r = try Rig()
        let digest = try r.digest(r.item.key)
        let shown = try r.home.run("items", "confirm-client", "Acme", r.item.key)
        #expect(shown.status != 0 && shown.stderr.contains("--digest \(digest)"), "\(shown.stderr)")
        #expect(shown.stdout.contains("Title:\n  | Add export\n") && shown.stdout.contains("Description:\n  | First line\n  | Second line\n"),
                "\(shown.stdout)")
        #expect(try !r.confirmed())
        // A yes on a pipe is not a terminal's.
        let piped = try planOBrahma(["items", "confirm-client", "Acme", r.item.key], home: r.home.owner.url, stdin: "y\n")
        #expect(try piped.status != 0 && !r.confirmed())

        let wrong = try r.home.run("items", "confirm-client", "Acme", r.item.key, "--digest", String(repeating: "0", count: 64))
        #expect(wrong.status != 0 && wrong.stderr.contains("the text changed since you read it; read it again"), "\(wrong.stderr)")
        #expect(try !r.confirmed())
        let done = try r.home.run("items", "confirm-client", "Acme", r.item.key, "--digest", digest)
        #expect(done.status == 0 && done.stdout.contains("confirmed \(r.item.key): agents read this text as confirmed by you"), "\(done)")
        #expect(try r.confirmed())
    }

    /// On a terminal it asks, under the text; only `y` confirms.
    @Test func onATerminalItAsks() throws {
        let r = try Rig()
        func answer(_ line: String) throws -> String {
            let p = Process(), input = Pipe(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            p.arguments = ["-q", "/dev/null", brahmaExecutableURL().path, "items", "confirm-client", "Acme", r.item.key]
            p.environment = cliEnvironment(home: r.home.owner.url)
            p.standardInput = input; p.standardOutput = out; p.standardError = out
            try p.run()
            input.fileHandleForWriting.write(Data(line.utf8))
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            try? input.fileHandleForWriting.close()
            TestReap.wait(p, limit: TestReap.runLimit)
            return text
        }
        for no in ["n\n", "\n"] {
            let out = try answer(no)
            #expect(out.contains("  | Second line") && out.contains("confirm this text? [y/N]") && out.contains("nothing was confirmed"), "\(out)")
            #expect(try !r.confirmed())
        }
        let out = try answer("y\n")
        #expect(try out.contains("agents read this text as confirmed by you") && r.confirmed(), "\(out)")
    }

    @Test func anEditAfterTheOwnerReadItIsRefused() throws {
        let r = try Rig()
        let digest = try r.digest(r.item.key)
        _ = try r.store.updateWorkItem(id: r.item.id, by: .owner, patch: WorkItemPatch(description: "Other editmark"))
        let late = try r.home.run("items", "confirm-client", "Acme", r.item.key, "--digest", digest)
        #expect(late.status != 0 && late.stderr.contains("the text changed since you read it; read it again"), "\(late.stderr)")
        #expect(late.stdout.contains("  | Other editmark") && late.stdout.contains("edited after it was filed"), "\(late.stdout)")
        #expect(try !r.confirmed())
    }

    /// What the terminal would hide is written out, and no line of the text can pass for the command's own.
    @Test func hiddenCharactersAreShown() throws {
        let r = try Rig(title: "Add\u{200B} export\u{202E}", description: "a\rb\u{1B}[2J\n--digest 00")
        let out = try r.home.run("items", "confirm-client", "Acme", r.item.key).stdout
        #expect(out.contains("  | Add<U+200B> export<U+202E>\n") && out.contains("  | a<U+000D>b<U+001B>[2J\n  | --digest 00\n"), "\(out.debugDescription)")
    }

    /// A text the gate withholds can't be read, so it can't be confirmed either.
    @Test func aTextThatHoldsAStoredValueIsNotConfirmed() throws {
        let r = try Rig(description: "use \(PlanOCommandGateTests.stored) now")
        let digest = try r.digest(r.item.key)
        try r.home.store(PlanOCommandGateTests.stored)
        for args in [["items", "confirm-client", "Acme", r.item.key], ["items", "confirm-client", "Acme", r.item.key, "--digest", digest]] {
            let out = try planOBrahma(args, home: r.home.owner.url)
            #expect(out.status != 0 && !(out.stdout + out.stderr).contains(PlanOCommandGateTests.stored) && !out.stderr.contains(digest), "\(out)")
        }
        #expect(try !r.confirmed())
    }

    /// Another company's stored value is refused too, and nothing is confirmed while any company's can't be read.
    @Test func anotherCompanysStoredValueIsNotConfirmed() throws {
        let r = try Rig(description: "use \(PlanOCommandGateTests.stored) now")
        let digest = try r.digest(r.item.key)
        let other = try r.store.createCompany(name: "Other", goal: "g", workspacesRoot: ownerPaths(r.home.owner.url).workspaces)
        try r.store.setSecret(companyId: other.id, name: "OTHER_KEY", value: PlanOCommandGateTests.stored, isTest: false,
                              vault: FileVault(home: ownerPaths(r.home.owner.url).home))
        let out = try r.home.run("items", "confirm-client", "Acme", r.item.key, "--digest", digest)
        #expect(out.status != 0 && out.stderr.contains("holds a stored value") && !(out.stdout + out.stderr).contains(PlanOCommandGateTests.stored), "\(out)")
        try r.home.addUnreadable(companyId: other.id)
        let held = try r.home.run("items", "confirm-client", "Acme", r.ask.ref, "--digest", try r.digest(r.ask.ref))
        #expect(held.status != 0 && held.stderr.contains("can't be checked") && !held.stdout.contains("Which region?"), "\(held)")
        #expect(try !r.confirmed())
    }

    /// Nothing an agent reads changes when an ask is confirmed, and the command says so.
    @Test func confirmingAnAskSaysItChangesNothingForAgents() throws {
        let r = try Rig()
        let note = "agents are shown the ask as they were before"
        let help = try r.home.run("items", "confirm-client", "--help").stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(help.contains(note), "\(help)")
        let done = try r.home.run("items", "confirm-client", "Acme", r.ask.ref, "--digest", try r.digest(r.ask.ref))
        #expect(done.status == 0 && done.stdout.contains("  | Which region?\n") && done.stdout.contains("  | EU or US\n") && done.stdout.contains(note),
                "\(done)")
        #expect(!done.stdout.contains("client's words") && !done.stdout.contains("agents read"), "\(done.stdout)")
    }
}
