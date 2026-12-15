import ArgumentParser
import Foundation
import BrahmaCore

/// Plan O Task O13 (spec §6.6, §8): `brahma next <company>`. Asks the concierge for 2-3 next-task options; they arrive in
/// the Inbox as one "Next task" ask (`brahma inbox choose`). Owner shell only; one open at a time, at most 3 a day.
struct NextCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "next",
        abstract: "Ask the concierge what to do next; 2-3 options arrive in your Inbox as one ask (owner only).")

    @Argument(help: "Company name or slug.") var company: String

    func run() throws {
        let owner = try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        do {
            let r = try store.requestNextTasks(companyId: c.id, owner: owner)
            print(safe("asked the concierge; the options will arrive in your Inbox (S-\(r.number))"))
        } catch let e as WorkError { throw fail(text: e.message) }
    }
}
