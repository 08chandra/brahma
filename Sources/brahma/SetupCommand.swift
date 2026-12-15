import ArgumentParser
import Foundation
import BrahmaCore

/// Plan O Task O15 (spec §6.7, decision 9): `brahma setup <company> [--dismiss | --restore]`. Prints the six stages of the
/// derived setup checklist; --dismiss hides the app's card and --restore brings it back (owner shell only).
struct SetupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Show the company's setup checklist (six stages, derived from what has happened).")

    @Argument(help: "Company name or slug.") var company: String
    @Flag(help: "Hide the app's setup card (owner only).") var dismiss = false
    @Flag(help: "Show the app's setup card again (owner only).") var restore = false

    func validate() throws {
        if dismiss && restore { throw ValidationError("give --dismiss or --restore, not both") }
    }

    func run() throws {
        let owner: OwnerPrincipal? = dismiss || restore ? try requireOwnerShell() : nil
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        do {
            if dismiss, let owner {
                try store.dismissSetup(companyId: c.id, owner: owner)
                print(shownLine("setup checklist hidden for \(c.slug); brahma setup \(c.slug) --restore shows it again"))
                return
            }
            if restore, let owner {
                try store.restoreSetup(companyId: c.id, owner: owner)
                print(shownLine("setup checklist shown again for \(c.slug)"))
                return
            }
            for line in SetupChecklist.lines(try SetupChecklist.derive(store: store, companyId: c.id)) { print(safe(line)) }
        } catch let e as WorkError { throw fail(text: e.message) }
    }
}
