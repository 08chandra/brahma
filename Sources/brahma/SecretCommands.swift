import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaKeychain

/// Owner-side secrets. Values go to the vault (the macOS Keychain; a dev/demo home's file store with
/// `BRAHMA_SECRET_STORE=file`), never to the database, and never into an agent's hands unless they are test keys.
struct SecretGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "secret", abstract: "Store, list and remove a company's secrets (owner only).",
        subcommands: [Set.self, List.self, Remove.self, Load.self, Provide.self])

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Store a secret. The value is read from standard input (or prompted for in a terminal).")
        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "Secret name: A-Z, 0-9 and _, for example STRIPE_KEY.") var name: String
        @Flag(help: "A test key: an agent working on an item may be given it in its environment. Without this the secret is engine-held.")
        var test = false
        @Flag(name: .customLong("protect-short"),
              help: "Protect a value shorter than \(Redactor.minLength) characters: it is withheld wherever it appears as a whole word (a common word or number withholds ordinary text too).")
        var protectShort = false

        func run() throws {
            try requireOwnerShell()
            guard SecretName.isValid(name) else { throw fail(CLIMessage(fixed: SecretError.invalidName.message)) }
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            let value: String
            do {
                if isatty(STDIN_FILENO) != 0 {
                    guard let line = getpass("Value for \(name): ") else { throw SecretError.emptyValue }
                    // Not `String(cString:)`, which would repair bytes that are not UTF-8 into a different value.
                    guard let typed = String(validatingCString: line) else { throw SecretError.notUTF8 }
                    value = typed
                    guard !value.isEmpty else { throw SecretError.emptyValue }
                } else {
                    value = try SecretInput.read(from: .standardInput)
                }
                try store.setSecret(companyId: selected.id, name: name, value: value, isTest: test, protectShort: protectShort,
                                    vault: try cliSecretVault(interactive: true))
            } catch let e as SecretError {
                throw fail(text: e.message)
            }
            print(shownLine("stored \(fixed: name) for \(selected.name) (\(fixed: test ? "test key: agents may be given it for an item" : "engine-held: agents never receive it"))"))
            // Final wave B4 item 7: the short-value note (never the value).
            let note = ShortSecretAdvice.note(value: value, protected: protectShort)
            if !note.isEmpty { print(note) }
            // Plan X1 Ruling 72: a provider key for a company still in personal mode that has run no turn: say how to switch.
            if !test, Provider.isKeyName(name), let c = try store.company(id: selected.id), c.billingMode == .subscription,
               try store.turnCount(companyId: c.id) == 0 {
                // Task 15 fix-in (T14 minor): only the Anthropic key switches the company's billing; another provider's key is used
                // by routing a model class to that provider.
                if name == Provider.anthropicKeyName {
                    print(shownLine("this company is in personal mode; switch with brahma billing \(c.slug) api-key --monthly-cap <usd>"))
                } else {
                    let provider = try store.providers().first { $0.keySecret == name }?.id ?? "<provider>"
                    print(safe("this company is in personal mode; to use this key, route a model class to it with brahma company models "
                               + "\(c.slug) <class>=\(provider)/<model> and set its caps with brahma billing \(c.slug) caps \(provider) --monthly-cap <usd>"))
                }
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List a company's secrets (names and flags; never values).")
        @Argument(help: "Company name or slug.") var company: String

        func run() throws {
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            let secrets = try store.secrets(companyId: selected.id)
            guard !secrets.isEmpty else { print("no secrets"); return }
            print("name  kind  created  updated  last used")
            for s in secrets {
                let parts = [s.name, (s.isTest ? "test" : "engine-held") + (s.protectShort ? ", short-protected" : ""), stamp(s.createdAt), stamp(s.updatedAt),
                             s.lastUsedAt.map(stamp) ?? "never"]
                print(safe(parts.joined(separator: "  ")))
            }
        }

        private func stamp(_ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = cliTimeZone
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: date)
        }
    }

    /// Loads every secret now, interactively: macOS may ask to allow access. Allow is enough: the item is stored again as
    /// this build's own (`KeychainVault.valueAsOwner`), so the engine and each turn's `brahma mcp`, which are the same program,
    /// retry at once and read it without asking, until `brahma` is rebuilt.
    struct Load: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Load every secret now (macOS may ask you to allow access) so paused agents resume.")
        @Argument(help: "Company name or slug (optional; every company's secrets are loaded).") var company: String?

        func run() throws {
            try requireOwnerShell()
            let (store, _) = try openStore()
            if let company { _ = try resolveCompany(store, company) }
            let report: (loaded: Int, failed: [(name: String, reason: String)])
            do { report = try store.ownerLoadSecrets(vault: try cliSecretVault(interactive: true)) } catch let e as SecretError {
                throw fail(text: e.message)
            }
            guard report.failed.isEmpty else {
                for f in report.failed { FileHandle.standardError.write(Data("brahma: \(safe(f.name)): \(safe(f.reason))\n".utf8)) }
                guard store.secretsHeld else { throw fail("could not load \(report.failed.count) secret(s)") }
                throw fail("could not load \(report.failed.count) secret(s); agents stay paused")
            }
            print("loaded \(report.loaded) secret\(report.loaded == 1 ? "" : "s")")
        }
    }

    /// Answers an agent's `request_secret` ask (`A-<n>`): the value goes to the vault, the ask is approved as "provided".
    struct Provide: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Provide the secret an agent asked for (ask A-<n>). The value is read from standard input (or prompted for in a terminal).")
        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "The ask, for example A-3.") var ask: String
        @Flag(help: "Store it as a test key (the agent may take it into its environment with use_secret); default engine-held.")
        var test = false

        func run() throws {
            let owner = try requireOwnerShell()
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            guard let found = try store.ask(companyId: selected.id, ref: ask.uppercased()) else { throw fail("no ask \(ask) in \(selected.name)") }
            guard let request = SecretRequests.requested(found) else { throw fail("\(found.ref) is not a secret request") }
            let value: String
            do {
                if isatty(STDIN_FILENO) != 0 {
                    guard let line = getpass("Value for \(request.name): ") else { throw SecretError.emptyValue }
                    guard let typed = String(validatingCString: line) else { throw SecretError.notUTF8 }
                    value = typed
                    guard !value.isEmpty else { throw SecretError.emptyValue }
                } else {
                    value = try SecretInput.read(from: .standardInput)
                }
                _ = try store.provideSecret(askId: found.id, value: value, isTest: test, vault: try cliSecretVault(interactive: true), owner: owner)
            } catch let e as SecretError {
                throw fail(text: e.message)
            } catch let e as WorkError {
                throw fail(text: e.message)
            }
            print(shownLine("provided \(fixed: request.name) for \(selected.name) (\(fixed: test ? "test key" : "engine-held")); \(fixed: found.ref) approved"))
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rm", abstract: "Remove a secret.")
        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "Secret name.") var name: String

        func run() throws {
            try requireOwnerShell()
            guard SecretName.isValid(name) else { throw fail(CLIMessage(fixed: SecretError.invalidName.message)) }
            let (store, _) = try openStore()
            let selected = try resolveCompany(store, company)
            do {
                try store.deleteSecret(companyId: selected.id, name: name, vault: try cliSecretVault(interactive: true))
            } catch let e as SecretError {
                throw fail(text: e.message)
            }
            print(shownLine("removed \(fixed: name) from \(selected.name)"))
        }
    }
}

/// The app's saves and removals (`SecretHandoff`, `HelperSecretVault`): one request on standard input. The same owner checks as
/// every owner command, so it is refused inside a turn. No command of the tree (`Brahma.main` starts it), so no help names it: it
/// changes the vault without the row.
func runSecretHandoff() throws {
    try requireOwnerShell()
    do { try SecretHandoff.read(from: .standardInput).perform(vault: try cliSecretVault(interactive: true)) } catch let e as SecretError {
        // Fixed: gating it would open the database, which the app may be writing to.
        throw fail(CLIMessage(fixed: e.message))
    }
}
