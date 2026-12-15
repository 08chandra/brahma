import ArgumentParser
import Foundation
import BrahmaCore

/// Plan O Task O11 (spec §6.5, §8): `brahma approvals <company> [--json]`, the "What needs your approval" page, generated from
/// the autonomy policy and the grant ledger. Owner shell only. Company text (a grant's value, the handle or item in its words) is gated
/// against every company's stored values, in both forms, as `brahma results` gates its own.
struct ApprovalsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "approvals",
        abstract: "What needs your approval: your setting, what is always yours, what depends on it, standing permissions and spending limits.")

    @Argument(help: "Company name or slug.") var company: String
    @Flag(help: "Print JSON.") var json = false

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = cliTimeZone
        let page = ApprovalPolicyText.gated(try ApprovalPolicyText.page(store: store, companyId: c.id, calendar: calendar),
                                            gate: CLITextGate.of(store).textGate)
        if json {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(safe(String(decoding: try e.encode(page), as: UTF8.self)))
            return
        }
        for line in ApprovalPolicyText.lines(page) { print(safe(line)) }
    }
}
