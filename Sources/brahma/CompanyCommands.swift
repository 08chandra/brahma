import ArgumentParser
import Foundation
import BrahmaCore

struct CompanyGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "company", abstract: "Create and manage companies.",
        subcommands: [Create.self, List.self, Pause.self, Resume.self, Mode.self, Weight.self, Reserve.self, Autonomy.self, Auto.self,
                      SetSetting.self, CompanyProfile.self, TrustImport.self, Landing.self, Models.self])

    struct Create: ParsableCommand {
        @Argument(help: "Company name.") var name: String
        @Option(help: "What the company is for (optional with --demo live).") var goal: String?
        @Option(help: "Agents in the full org shape (0 for an empty company, otherwise 5 to 500; default 6).") var agents: Int?
        @Option(help: "Industry pack id (default software).") var pack: String?
        @Flag(help: "Print the org that would be created and change nothing.") var dryRun = false
        @Option(help: "A demo company. live: a four-agent org, hosting on the default provider, the hosting-account task and the owner's kickoff for a one-page waitlist site.")
        var demo: Demo?
        @Option(name: .customLong("from-repo"),
                help: "Start from an existing repo: a local folder or an https:// URL. Brahma clones it into the company workspace; the original is never changed or pushed to.")
        var fromRepo: String?
        @Option(name: .customLong("api-key-provider"),
                help: ArgumentHelp("Bill this company on a provider key: the provider whose caps --monthly-cap sets (see brahma providers).",
                                   valueName: "provider"))
        var apiKeyProvider: String?
        @Option(name: .customLong("monthly-cap"), help: ArgumentHelp("With --api-key-provider: the monthly cap in USD (daily: a twentieth).",
                                                                  valueName: "usd"))
        var monthlyCap: Double?

        enum Demo: String, ExpressibleByArgument { case live }

        func run() throws {
            let owner = try requireOwnerShell()
            guard (apiKeyProvider == nil) == (monthlyCap == nil) else { throw fail("--api-key-provider and --monthly-cap go together") }
            if let monthlyCap, !(monthlyCap.isFinite && monthlyCap >= 0) { throw fail("caps must be zero or more dollars") }
            if apiKeyProvider != nil, demo != nil || dryRun { throw fail("--api-key-provider can't be combined with --demo or --dry-run") }
            if let demo {
                guard fromRepo == nil else { throw fail("--demo \(demo.rawValue) can't be combined with --from-repo") }
                // The demo builds its own org; a dry run of it would still create a company and post the kickoff.
                guard !dryRun, agents == nil, pack == nil else {
                    throw fail("--demo \(demo.rawValue) can't be combined with --dry-run, --agents or --pack")
                }
                switch demo {
                case .live:
                    let (store, paths) = try openStore()
                    let (c, task) = try DemoSeed.live(store: store, paths: paths, name: name, goal: goal, log: {
                        FileHandle.standardError.write(Data("brahma: \(safe($0))\n".utf8))
                    }, owner: owner)
                    print(shownLine("Created \(c.name) with \(DemoSeed.liveHires.count) agents. Do Inbox task \(task.ref) (hosting account) now; "
                               + "approve the brief and the deploy when they arrive."))
                }
                return
            }
            guard let goal else { throw fail("--goal is required (or use --demo live)") }
            // Checked before anything is planned or fetched (Task 14).
            let source: RepoSource?
            do { source = try fromRepo.map(RepoSource.parse) } catch { throw fail(text: safe(error.localizedDescription)) }
            let agents = agents ?? 6
            let pack = pack ?? "software"
            guard agents == 0 || OrgGenerator.range.contains(agents) else {
                throw fail("--agents must be 0 or between \(OrgGenerator.range.lowerBound) and \(OrgGenerator.range.upperBound)")
            }
            let paths = BrahmaPaths.fromEnvironment()
            let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            guard let industry = catalog.pack(pack) else { throw fail("unknown pack '\(pack)'") }
            var staffed: (seated: OrgPlan, vacancies: [PlannedAgent])?
            var full: OrgPlan?
            if agents > 0 {
                if agents > 50 { print("Note: org sizes over 50 are experimental.") }
                let plan = try OrgGenerator.generate(goal: goal, count: agents, pack: industry)
                full = plan
                // The seat budget follows the plan tier; a dry run on a fresh home uses the default tier.
                let seats = FileManager.default.fileExists(atPath: paths.database.path)
                    ? try openStore().0.seatBudget() : PlanTier.max5x.seatBudget
                staffed = OrgGenerator.staff(plan: plan, pack: industry, readyWidth: 0, seatBudget: seats)
            }
            if dryRun {
                if let source { print(safe("Would import \(source.importedFrom) (nothing is fetched in a dry run).")) }
                guard let full, let staffed else { print("(empty company)"); return }
                for line in full.treeLines(vacant: Set(staffed.vacancies.map(\.handle))) { print(safe(line)) }
                return
            }
            let (store, paths2) = try openStore()
            // Plan X1 Task 14: the provider is checked before the company exists; its key name comes from its record.
            var keyProvider: Provider?
            if let apiKeyProvider {
                guard let p = try store.provider(id: apiKeyProvider) else {
                    throw fail("no such provider: \(apiKeyProvider) (see brahma providers)")
                }
                guard let keyName = p.keySecret, Provider.isKeyName(keyName) else { throw fail("provider \(p.id) has no key secret") }
                keyProvider = p
            }
            // The engine's own fetch (never an agent turn), refused before the company exists: size, file count, Git LFS.
            let staged: RepoImport.Staged?
            do { staged = try source.map { try RepoImport.stage($0, paths: paths2) } } catch { throw fail(text: safe(error.localizedDescription)) }
            defer { staged?.discard() }
            let c = try store.createCompany(name: name, goal: goal, workspacesRoot: paths2.workspaces, packId: pack, importing: staged)
            // The engine-owned pre-commit hook (Task 5a); a refusal is reported, the company stands.
            do {
                let layout = SandboxLayout(paths: paths2, company: c, agentHandle: "engine")
                try CompanyHooks.install(layout: layout, git: GitWorkspace(root: layout.workspace, exportHome: paths2.home))
            } catch { FileHandle.standardError.write(Data("brahma: could not install the pre-commit hook: \(shownLine("\(error)"))\n".utf8)) }
            // Brahma's built-in extensions (Task 10b); the engine also writes them at start.
            do { try BuiltinExtensions.materialize(workspace: URL(fileURLWithPath: c.workspacePath, isDirectory: true)) } catch {
                FileHandle.standardError.write(Data("brahma: could not write the built-in extensions: \(shownLine("\(error)"))\n".utf8))
            }
            // Final review half B: the workspace path is company text (its folder is named from the company), gated like every line.
            print(shownLine("\(fixed: c.id)  \(c.workspacePath)"))
            if let p = keyProvider, let cap = monthlyCap, let keyName = p.keySecret {
                try store.setProviderCaps(ProviderCaps(monthlyUSD: cap), companyId: c.id, provider: p.id)
                // Secrets are per company, so a new company has no key yet: it starts in personal mode (Ruling 72) unless its key is
                // already there (and, for api-key billing, the caps are the anthropic ones it needs).
                let keySet = try store.secrets(companyId: c.id).contains { $0.name == keyName && !$0.isTest }
                if keySet, p.id == LaunchAuth.anthropic {
                    try store.setBillingMode(.apiKey, companyId: c.id)
                    print(safe("billing api-key on the \(p.id) provider key; caps \(BillingCommand.money(cap))/month"))
                } else {
                    // Task 15 fix-in (T14 minor): billing api-key needs the anthropic caps; another provider's key is used by
                    // routing a model class to it.
                    let then = p.id == LaunchAuth.anthropic ? "brahma billing \(c.slug) api-key"
                        : "route a model class to it with brahma company models \(c.slug) <class>=\(p.id)/<model>"
                    print(shownLine("caps for \(p.id): \(BillingCommand.money(cap))/month. Next: set the key with brahma secret set \(c.slug) "
                               + "\(keyName), then \(then)"))
                }
            }
            if let staffed {
                let hired = try store.applyOrg(companyId: c.id, plan: staffed.seated, pack: industry, vacancies: staffed.vacancies)
                print("hired \(hired.count) of \(agents); \(staffed.vacancies.count) seats vacant")
            }
            if let staged {
                let done = try RepoImport.onboard(store: store, company: try store.company(id: c.id) ?? c, staged: staged)
                let commits = "\(done.commits) commit\(done.commits == 1 ? "" : "s")" + (staged.shallow ? ", shallow" : "")
                let survey = done.assignee.map { "\(done.spike.key) asks @\($0.name) to survey it." }
                    ?? "\(done.spike.key) waits for someone to survey it."
                print(safe("Imported \(staged.source.importedFrom) at \(staged.head.prefix(7)) (\(commits)); \(survey)"))
                if let ask = done.scanAsk { print("Secret scan: \(done.findings) findings, see Inbox \(ask.ref).") }
                print(safe("Everything imported is outside content: every work turn here runs with its high-risk tools off until you "
                           + "have read the survey and trust the repo (brahma company trust-import \(c.slug) --yes)."))
            }
        }
    }

    struct TrustImport: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "trust-import",
            abstract: "Trust an imported repo (owner only), after you have read it or its survey.",
            discussion: "Until then every turn of the company is tainted at launch (its high-risk tools are off: decisions, "
                + "owner requests, sprint plans, preview, smoke and deploy config, deploy proposals, review verdicts). Without "
                + "--yes it shows what you would trust (the source, the imported commit, the secret scan) and changes nothing. "
                + "Trusting ends every tainted session; agents' labs stay marked until 'brahma lab clear-taint'. Stop the engine "
                + "first. A new import is tainted again.")
        @Argument(help: "Company name or slug.") var company: String
        @Flag(help: "Trust it now (otherwise only show what would be trusted).") var yes = false

        func run() throws {
            let owner = try requireOwnerShell()
            let (store, paths) = try openStore()
            let c = try resolveCompany(store, company)
            guard let summary = try RepoImport.trustSummary(store: store, companyId: c.id) else {
                print(shownLine("\(c.name) carries no import mark")); return
            }
            let gate = CLITextGate.of(store)
            for line in summary { print(gate.line(gate(line))) }
            guard yes else {
                print(shownLine("Nothing changed. To trust it: brahma company trust-import \(c.slug) --yes"))
                return
            }
            let source: String?
            do { source = try RepoImport.trust(store: store, paths: paths, companyId: c.id, owner: owner) }
            catch let e as LabProvenance.ClearRefused { throw fail("refused: \(e.message)") }
            print(gate.line(source.map { "\(gate(c.name)): trusted the imported repo (\(gate($0))); every agent starts a fresh session" }
                       ?? "\(gate(c.name)) carries no import mark"))
        }
    }

    struct List: ParsableCommand {
        func run() throws {
            let (store, _) = try openStore()
            print("name  status  mode  weight  agents(running/ready/blocked/sleeping)")
            for c in try store.companies() {
                let agents = try store.agents(companyId: c.id)
                func n(_ s: AgentState) -> Int { agents.filter { $0.state == s }.count }
                let gate = CLITextGate.of(store)
                print(gate.line("\(gate(c.name))  \(c.status.rawValue)  \(c.usageMode.rawValue)  \(c.priorityWeight)  "
                      + "\(n(.running))/\(n(.ready))/\(n(.blocked))/\(n(.sleeping))"))
            }
        }
    }

    struct Pause: ParsableCommand {
        @Argument var company: String
        func run() throws { try requireOwnerShell(); try set(company, .paused) }
    }

    struct Resume: ParsableCommand {
        @Argument var company: String
        func run() throws { try requireOwnerShell(); try set(company, .running) }
    }

    struct Mode: ParsableCommand {
        @Argument var company: String
        @Argument(help: "low, balanced or max.") var mode: UsageMode
        func run() throws { try requireOwnerShell(); try update(company) { $0.usageMode = mode } }
    }

    struct Weight: ParsableCommand {
        @Argument var company: String
        @Argument(help: "Scheduling weight (1 or more).") var weight: Int
        func run() throws {
            try requireOwnerShell()
            guard weight >= 1 else { throw fail("weight must be at least 1") }
            try update(company) { $0.priorityWeight = weight }
        }
    }

    struct Reserve: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Override the share of the weekly allowance kept for you, for one company (advanced; see 'brahma settings share').")
        @Argument var company: String
        @Argument(help: "0.0 to 0.9, or 'default' to follow the owner-wide share.") var reserve: String

        func run() throws {
            try requireOwnerShell()
            let value: Double?
            if reserve.lowercased() == "default" {
                value = nil
            } else if let v = Double(reserve), (0.0...0.9).contains(v) {
                value = v
            } else {
                throw fail("reserve must be between 0.0 and 0.9, or 'default'")
            }
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            try store.setOwnerReserve(companyId: c.id, value)
            print(shownLine("\(c.name): reserve \(value.map { String(format: "%.2f", $0) } ?? "default (\(Int(((1 - store.weeklyShare()) * 100).rounded()))%)")"))
        }
    }

    struct Autonomy: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "How much you are asked: everything, important (default) or auto. Reserved matters always come to you.")
        @Argument var company: String
        @Argument(help: "everything, important or auto.") var preset: AutonomyPreset
        func run() throws { let owner = try requireOwnerShell(); try CompanyGroup.setAutonomy(company, preset, owner: owner) }
    }

    struct Auto: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shorthand: 'auto on' is autonomy auto, 'auto off' is important.")
        @Argument var company: String
        @Argument(help: "on or off.") var state: OnOff
        func run() throws { let owner = try requireOwnerShell(); try CompanyGroup.setAutonomy(company, state == .on ? .auto : .important, owner: owner) }
    }

    enum OnOff: String, ExpressibleByArgument { case on, off }

    struct SetSetting: ParsableCommand {
        /// Ruling 91 (CLI freeze): the abstract, the argument help and the usage line are main's, byte for byte; `auth` and
        /// `--unattended` (Plan X1) are documented in the discussion only, and the flag is hidden from the usage line.
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Change a company setting. auto-merge-small: small, lead-configured tier S changes whose allowlisted check "
                + "passes land without a review turn and are audited after (off until you switch it on; 'brahma settings "
                + "auto-merge' must be on too).",
            discussion: "auth subscription [--unattended]: run the company on your Claude subscription; --unattended records your "
                + "opt-in to unattended runs on it (owner away, scheduled or overnight; otherwise those need an API key). For "
                + "api-key or fallback billing use brahma billing.")
        enum Setting: String, ExpressibleByArgument { case autoMergeSmall = "auto-merge-small", auth }
        @Argument var company: String
        @Argument(help: "auto-merge-small.") var setting: Setting
        @Argument(help: "on or off.") var value: String
        @Flag(help: ArgumentHelp("With auth subscription: let the company run unattended on your subscription.", visibility: .hidden))
        var unattended = false

        /// Ruling 91: an on/off key's invalid value is refused at parse time with main's exact message (exit 64), as when
        /// `value` was parsed as `OnOff`.
        func validate() throws {
            if setting == .autoMergeSmall, OnOff(rawValue: value) == nil {
                throw ValidationError(Self.invalidOnOff(value))
            }
        }

        /// main's ArgumentParser text for a value `OnOff` cannot parse (its `Help:` line included).
        static func invalidOnOff(_ value: String) -> String {
            "The value '\(value)' is invalid for '<value>'\nHelp:  <value>  on or off."
        }

        func run() throws {
            try requireOwnerShell()
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            switch setting {
            case .autoMergeSmall:
                guard let on = OnOff(rawValue: value) else { throw ValidationError(Self.invalidOnOff(value)) }   // `validate` refused it
                guard !unattended else { throw fail("--unattended goes with auth subscription") }
                try store.setAutoMergeSmall(companyId: c.id, on == .on)
                print(shownLine("\(c.name): auto-merge-small \(fixed: on.rawValue) (owner-wide auto-merge: \(store.autoMergeEnabled() ? "on" : "off"))"))
            case .auth:
                // Plan X1 Ruling 7′: the opt-in is recorded with its time; without --unattended it is cleared.
                guard value == BillingMode.subscription.rawValue else {
                    throw fail("auth sets the subscription only; for api-key or fallback use brahma billing \(c.slug) <mode> --monthly-cap <usd>")
                }
                try store.setBillingMode(.subscription, companyId: c.id)
                try store.setUnattendedSubscription(unattended, companyId: c.id)
                print(shownLine("\(c.name): auth subscription (\(BillingCommand.personalMode)); unattended runs on it: "
                           + (unattended ? "on (recorded)" : "off (they need an API key)")))
            }
        }
    }

    private static func setAutonomy(_ query: String, _ preset: AutonomyPreset, owner: OwnerPrincipal) throws {
        let (store, _) = try openStore()
        let c = try resolveCompany(store, query)
        try store.setAutonomy(companyId: c.id, preset, owner: owner)
        print(shownLine("\(c.name) autonomy: \(fixed: preset.rawValue)"))
    }

    private static func set(_ query: String, _ status: CompanyStatus) throws {
        try update(query) { $0.status = status }
    }

    private static func update(_ query: String, _ change: (inout Company) -> Void) throws {
        let (store, _) = try openStore()
        var c = try resolveCompany(store, query)
        change(&c)
        try store.updateCompany(c)
        print(shownLine("\(c.name): \(fixed: c.status.rawValue), \(fixed: c.usageMode.rawValue) mode, weight \(c.priorityWeight)"))
    }
}

extension UsageMode: ExpressibleByArgument {}
