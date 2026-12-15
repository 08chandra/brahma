import ArgumentParser
import Foundation
import BrahmaCore

/// A company's hosting: `brahma hosting <company>` shows it; `brahma hosting set` (owner only) chooses the provider, project,
/// account and production URL. The build, output folder and smoke checks are an ops agent's (`set_deploy_config`); the
/// provider token is a secret (`brahma secret set <company> CLOUDFLARE_API_TOKEN` or `VERCEL_TOKEN`).
struct HostingCommand: AsyncParsableCommand {
    /// Agent text on one line, at most `max` characters (then `safe()` before printing).
    static func oneLine(_ s: String, max: Int) -> String {
        let flat = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }

    static let configuration = CommandConfiguration(
        commandName: "hosting", abstract: "Show or set a company's hosting (Cloudflare Pages or Vercel).",
        subcommands: [Show.self, Set.self, Probe.self], defaultSubcommand: Show.self)

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a company's hosting.")
        @Argument(help: "Company name or slug.") var company: String

        func run() throws {
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            let s = try store.hosting(companyId: selected.id)
            let provider = s?.provider ?? .default
            let adapter = HostingAdapters.adapter(provider)
            let tokenName = adapter.tokenSecret
            // The listing only: the token itself is never read for this line.
            let token = try store.secrets(companyId: selected.id).contains { $0.name == tokenName }
            let gate = CLITextGate.of(store)
            let project = gate(s?.project ?? selected.slug)
            func shown(_ text: String?) -> String { gate.line(text ?? "none") }
            if s == nil { print("not configured yet (defaults below)") }
            print("provider: \(provider.title) (\(provider.rawValue)), \(adapter.cli), unverified: needs the owner's provider token"
                  + (provider == .cloudflarePages ? " (the provider probe covers Vercel only)" : ""))
            print("project: \(gate.line(project))")
            print("account: \(shown(gate(s?.accountId)))")
            print("production URL: \(shown(gate(s?.productionURL)))")
            print("domain: \(shown(gate(s?.customDomain)))")
            print("build: \(shown(gate(s?.build).map { HostingCommand.oneLine($0, max: 300) }))")
            print("output: \(shown(gate(s?.outputDir)))")
            let smoke = (s?.smoke ?? []).map { r in
                gate(([r.method, r.path] + (r.body.map { [$0] } ?? []) + (r.expectStatus.map { ["\($0)"] } ?? [])).joined(separator: " "))
            }
            print("smoke: \(gate.line(smoke.isEmpty ? "none" : smoke.map { HostingCommand.oneLine($0, max: 200) }.joined(separator: "; ")))")
            if let expect = s?.expectText { print("expect text: \(gate.line(HostingCommand.oneLine(gate(expect), max: 200)))") }
            print("token: \(token ? "present" : "missing") (\(tokenName))")
            if provider == .vercel {
                print("note: \(VercelAdapter.hobbyNote)")
                print(gate.line("note: \(VercelAdapter.projectNote(project: project))"))
            }
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Set a company's hosting (owner only).")
        @Argument(help: "Company name or slug.") var company: String
        @Option(help: "cloudflare-pages or vercel.") var provider: String?
        @Option(help: "Provider project name: 2–58 lowercase letters, digits and dashes.") var project: String?
        @Option(name: .customLong("account-id"), help: "Cloudflare account ID, or Vercel team/account ID (empty clears).")
        var accountId: String?
        @Option(name: .customLong("production-url"), help: "The site's https:// URL (empty clears).") var productionURL: String?

        func run() throws {
            try requireOwnerShell()
            let chosen: HostingProviderID?
            if let provider {
                guard let p = HostingProviderID(rawValue: provider.lowercased()) else {
                    throw fail("provider must be one of: \(HostingProviderID.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                chosen = p
            } else {
                chosen = nil
            }
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            let s: HostingSettings
            do {
                s = try store.setHosting(companyId: selected.id, by: .owner, provider: chosen, project: project, accountId: accountId,
                                         productionURL: productionURL)
            } catch let e as WorkError {
                throw fail(text: e.message)
            }
            print(shownLine("hosting for \(selected.name): \(fixed: s.provider.title) project \(s.project)"))
            if s.provider == .vercel {
                print("note: \(VercelAdapter.hobbyNote)")
                print(shownLine("note: \(fixed: VercelAdapter.projectNote(project: CLITextGate.of(store)(s.project)))"))
            }
        }
    }

    /// Plan L Task 15 (builder-check 9): the owner's live provider probe against Vercel, hidden and owner only. The owner's
    /// explicit run is the approval; it needs the company's engine-held `VERCEL_TOKEN` (never argv, never printed) and account
    /// ID, and refuses in an agent turn. Prints the verdict lines (redacted, the token pinned out) and the throwaway project.
    struct Probe: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "probe",
            abstract: "Owner only: deploy a throwaway marker page to Vercel to verify the CLI pin, hosts and output formats, then remove it.",
            shouldDisplay: false)
        @Argument(help: "Company name or slug (hosting provider vercel, VERCEL_TOKEN stored, account ID set).") var company: String

        func run() async throws {
            try requireOwnerShell()
            let (store, paths) = try openStore()
            let selected = try resolveCompany(store, company)
            let report: ProviderProbe.Report
            do {
                report = try await ProviderProbe.run(store: store, paths: paths, companyId: selected.id,
                                                     vault: try cliSecretVault(interactive: false))
            } catch let e as WorkError { throw fail(text: e.message) }
            let gate = CLITextGate.of(store)
            for line in report.lines { print(gate.line(gate(line))) }
            if !report.ok { throw ExitCode.failure }
        }
    }
}
