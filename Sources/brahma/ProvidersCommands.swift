import ArgumentParser
import Foundation
import BrahmaCore

/// Plan X1 Task 11: the model providers the gateway may reach, owner-wide. Listing refuses inside an agent turn (Ruling 21);
/// adding and removing need the owner shell. A provider's key lives in each company's vault, engine-held, under the name the
/// provider gives (`brahma secret set <company> <NAME>`); this command never reads or shows a key value, and makes no
/// network call.
struct ProvidersGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "providers",
        abstract: "List, add and remove the model providers the gateway may reach.",
        discussion: """
            A provider is an adapter, an https base URL whose host is the only one the gateway reaches for it, and the name \
            of the secret holding its key. Keys are set per company with `brahma secret set`, engine-held: agents never \
            receive them. The four built-in providers cannot be removed.

            EXAMPLES:
              brahma providers
              brahma providers list --company acme
              brahma providers add openrouter-eu --adapter openai-compatible --base-url https://eu.openrouter.ai/api/v1 --key-secret BRAHMA_KEY_OPENROUTER_EU
              brahma providers remove openrouter-eu
              brahma providers probe openrouter-eu anthropic/claude-sonnet-5-5 --company acme --wait
            """,
        subcommands: [List.self, Add.self, Remove.self, Probe.self],
        defaultSubcommand: List.self)

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List every provider: id, adapter, pinned host, key secret name; with --company, whether that company's key is set.",
            discussion: """
                Shows whether a key is set, never its value. A PROBES section follows when any model was probed or a probe is \
                queued: per (provider, model) the level (agent, textOnly, unavailable), each step's score and the probe date.

                EXAMPLES:
                  brahma providers list
                  brahma providers list --company acme
                """)

        @Option(help: ArgumentHelp("Company name or slug: also show whether its key for each provider is set.", valueName: "company"))
        var company: String?

        func run() throws {
            try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
            let (store, _) = try openStore()
            let selected = try company.map { try resolveCompany(store, $0) }
            let secrets = try selected.map { try store.secrets(companyId: $0.id) } ?? []
            for p in try store.providers() {
                var parts = [p.id, p.adapter, p.host, p.keySecret ?? "none", p.builtin ? "built-in" : "added"]
                if p.lan { parts.append("LAN") }
                if let selected {
                    let row = p.keySecret.flatMap { key in secrets.first { $0.name == key } }
                    switch row {
                    case nil: parts.append("key not set for \(selected.name)")
                    case let s? where s.isTest: parts.append("key flagged test in \(selected.name): refused until set engine-held")
                    case .some: parts.append("key set for \(selected.name)")
                    }
                }
                print(safe(parts.joined(separator: "  ")))
            }
            try Self.printProbes(store)
        }

        /// The PROBES section (decision 20): every probe record (provider, model, level, each step's score, the probe date and
        /// the version key it stands for), then every open request. Nothing when there is neither.
        static func printProbes(_ store: Store) throws {
            let records = try store.probeRecords()
            let open = try store.openProbeRequests()
            guard !records.isEmpty || !open.isEmpty else { return }
            print("PROBES")
            let day = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: .current).year().month().day()
            for r in records {
                let line = ["\(r.provider)/\(r.model)", r.level.rawValue, ModelProbe.summary(r.steps), r.probedAt.formatted(day),
                            "claude \(r.cliVersion) adapter \(r.adapterVersion)"]
                print(safe(line.joined(separator: "  ")))
            }
            for q in open {
                print(safe("\(q.provider)/\(q.model)  \(q.status.rawValue)  requested by \(q.requestedBy)"))
            }
        }
    }

    struct Probe: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Queue a capability probe of a model (owner only): streaming, context, tool calls and an agentic smoke turn.",
            discussion: """
                The engine runs the probe at its next tick, charging the named company's caps through its key (no turn). The \
                record is owner-wide (`brahma providers` shows it). A model that lets the provider search the web is refused. \
                With --wait, polls until the probe is done and prints its level.

                EXAMPLES:
                  brahma providers probe anthropic claude-sonnet-5-5 --company acme
                  brahma providers probe openrouter anthropic/claude-sonnet-5-5 --company acme --wait
                """)

        @Argument(help: ArgumentHelp("Provider id.", valueName: "id")) var id: String
        @Argument(help: ArgumentHelp("The provider's model id.", valueName: "model")) var model: String
        @Option(help: ArgumentHelp("Company whose key and caps the probe uses.", valueName: "company")) var company: String
        @Flag(help: "Wait for the result (polls the record; up to 20 minutes).") var wait = false

        /// Longer than the four steps' timeouts together (3 × 120 s + 300 s) plus a queue wait.
        static let waitLimit: TimeInterval = 20 * 60
        static let pollInterval: UInt32 = 1_000_000

        func run() throws {
            try refuseInsideAgentTurn()  // first (Ruling 21)
            try requireOwnerShell()
            let (store, _) = try openStore()
            guard let provider = try store.provider(id: id) else { throw fail("no such provider: \(id) (see `brahma providers`)") }
            if let why = ModelProbe.refusal(provider: provider, model: model) { throw fail(text: why) }
            let selected = try resolveCompany(store, company)
            let requestId: String
            do { requestId = try store.queueProbe(provider: id, model: model, requestedBy: "owner", companyId: selected.id) } catch { throw fail("\(error)") }
            print(shownLine("probe queued: \(id)/\(model) under \(selected.name)'s key and caps (request \(requestId))"))
            guard wait else { return }
            // The queued line reaches the owner (or a pipe) before the long poll starts.
            fflush(stdout)
            // Awake time (a sleeping Mac does not count), and the record this request produced: the newest one for (provider,
            // model) saved at or after the request was made — the engine's version key (adapter and claude version, which only
            // the engine knows) is the one it just wrote, never an older key's record.
            let started = AwakeTime.uptime()
            while AwakeTime.uptime() - started < Self.waitLimit {
                guard let request = try store.probeRequest(id: requestId) else { throw fail("the probe request vanished") }
                if !request.status.isOpen {
                    guard request.status == .done,
                          let record = try store.probeRecords()
                            .filter({ $0.provider == id && $0.model == model && $0.probedAt >= request.createdAt })
                            .max(by: { $0.probedAt < $1.probedAt }) else {
                        throw fail("the probe did not run (see the owner notices)")
                    }
                    print(safe("\(id)/\(model): \(record.level.rawValue) (\(ModelProbe.summary(record.steps)))"))
                    return
                }
                // T16 follow-up (Ruling 85): the engine holds every probe's smoke canary (subscription turns off by policy, or
                // the owner away): no answer comes until that changes, so the wait stops with the engine's reason (the request
                // stays queued and runs once it can).
                if let held = try store.modelProbeBlocked() {
                    throw fail("probe \(id)/\(model) is still queued: \(held) (see the owner notices)")
                }
                usleep(Self.pollInterval)
            }
            throw fail("the probe is still \(try store.probeRequest(id: requestId)?.status.rawValue ?? "open") after \(Int(Self.waitLimit / 60)) minutes")
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a provider (owner only). Makes no network call.",
            discussion: """
                The base URL must be https://<host name> (never an IP address or localhost) on port 443, with no user name, \
                password, query or fragment; its host is the only one the gateway reaches for this provider, and a redirect \
                away from it is refused. The key secret is ANTHROPIC_API_KEY (sent only to api.anthropic.com, through the \
                anthropic adapter) or BRAHMA_KEY_<PROVIDER>; a built-in provider's key (BRAHMA_KEY_OPENAI, \
                BRAHMA_KEY_OPENROUTER, BRAHMA_KEY_GROQ) goes only to that provider's domain. Set its value per company with \
                `brahma secret set <company> <NAME>`, never --test. LAN providers arrive with local servers in X1b.

                EXAMPLES:
                  brahma providers add openrouter-eu --adapter openai-compatible --base-url https://eu.openrouter.ai/api/v1 --key-secret BRAHMA_KEY_OPENROUTER_EU
                  brahma secret set acme BRAHMA_KEY_OPENROUTER_EU
                """)

        @Argument(help: ArgumentHelp("Provider id: 2-32 of a-z, 0-9 and -, starting with a letter.", valueName: "id"))
        var id: String
        @Option(help: ArgumentHelp("The adapter: openai-compatible or anthropic.", valueName: "adapter"))
        var adapter: String
        @Option(name: .customLong("base-url"), help: ArgumentHelp("The provider's https base URL, e.g. https://eu.openrouter.ai/api/v1.", valueName: "url"))
        var baseURL: String
        @Option(name: .customLong("key-secret"), help: ArgumentHelp("The name of the secret holding the key: ANTHROPIC_API_KEY or BRAHMA_KEY_<PROVIDER>.", valueName: "NAME"))
        var keySecret: String?

        func run() throws {
            try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
            guard Provider.isValidId(id) else { throw fail(CLIMessage(fixed: Provider.idRule)) }
            guard let url = URL(string: baseURL, encodingInvalidCharacters: false) else { throw fail("--base-url is not a URL") }
            let host: String
            switch ProviderHost.validate(baseURL: url, adapter: AdapterId(rawValue: adapter), lan: false, keySecret: nil) {
            case .failure(let refusal): throw fail(text: refusal.reason)
            case .success(let pinned): host = pinned
            }
            if let keySecret {
                guard SecretName.isValid(keySecret) else { throw fail(CLIMessage(fixed: SecretError.invalidName.message)) }
                guard ProviderHost.isProviderKeyName(keySecret) else {
                    throw fail("--key-secret must be \(Provider.anthropicKeyName) or \(Provider.keyNamePrefix)<PROVIDER>: "
                               + "use \(Self.suggestedKeyName(for: keySecret, id: id, host: host, adapter: AdapterId(rawValue: adapter)))")
                }
                // The key-to-host binding (Ruling X1-38), the same rule the store and the gateway apply.
                if let why = ProviderHost.bindingRefusal(keySecret: keySecret, host: host, adapter: AdapterId(rawValue: adapter)) {
                    throw fail(text: why)
                }
            }
            try requireOwnerShell()
            let (store, _) = try openStore()
            let provider = Provider(id: id, adapter: adapter, baseURL: url, host: host, keySecret: keySecret, createdAt: Date())
            do { try store.addProvider(provider) } catch { throw fail("\(error)") }
            let key = keySecret ?? "none"
            print(safe("added provider \(id): \(adapter) \(url.absoluteString) (host \(host), key \(key))"))
            if let keySecret {
                print(safe("set its key per company, engine-held: brahma secret set <company> \(keySecret)"))
            } else {
                print("it has no key secret: the gateway refuses it until one is named")
            }
        }

        /// The provider key name to suggest for a refused `--key-secret`: its stem (`OPENROUTER_API_KEY` → `OPENROUTER`) under
        /// `BRAHMA_KEY_` when that name may go to `host` (the key-to-host binding), else the provider id's.
        static func suggestedKeyName(for name: String, id: String, host: String, adapter: AdapterId) -> String {
            var stem = name
            for suffix in ["_API_KEY", "_API_TOKEN", "_KEY", "_TOKEN", "_SECRET"] where stem.hasSuffix(suffix) {
                stem.removeLast(suffix.count)
                break
            }
            let fromName = Provider.keyNamePrefix + stem
            if !["", "API"].contains(stem), !name.hasPrefix("BRAHMA_"), !name.hasPrefix("ANTHROPIC_"), Provider.isKeyName(fromName),
               ProviderHost.bindingRefusal(keySecret: fromName, host: host, adapter: adapter) == nil {
                return fromName
            }
            return Provider.keyNamePrefix + id.uppercased().replacingOccurrences(of: "-", with: "_")
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove an added provider (owner only). Refused for a built-in, and while a route or cap names it.",
            discussion: """
                EXAMPLES:
                  brahma providers remove openrouter-eu
                """)

        @Argument(help: ArgumentHelp("Provider id.", valueName: "id")) var id: String

        func run() throws {
            try refuseInsideAgentTurn()  // first (Ruling 21)
            try requireOwnerShell()
            let (store, _) = try openStore()
            do { try store.removeProvider(id: id) } catch { throw fail("\(error)") }
            print(safe("removed provider \(id)"))
        }
    }
}
