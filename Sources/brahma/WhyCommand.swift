import ArgumentParser
import Foundation
import BrahmaCore

/// Read-only: why little or nothing is running in a company.
struct Why: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Explain why a company has nothing running.")
    @Argument var company: String

    func run() throws {
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let report = try store.stallReport(companyId: c.id)
        print("\(report.running) running.")
        print("pacing \(store.activePacing().name.rawValue)")   // Plan X1 Task 15: the preset in force, always
        let gate = CLITextGate.of(store)
        for reason in report.reasons { print(gate.line(gate(reason))) }
    }
}
