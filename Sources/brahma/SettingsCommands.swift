import ArgumentParser
import Foundation
import BrahmaCore

struct SettingsGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "settings", abstract: "Owner-wide settings: time zone, plan tier and weekly share.",
        // Plan S final minors (11): the abstract is main's frozen text (SettingsCLITests); the hold is named after it.
        discussion: "Also the hold on claude updates: 'brahma settings claude-updates hold|allow'.",
        subcommands: [TimeZoneSetting.self, Plan.self, Share.self, HotPaths.self, AutoMerge.self, AutoMergePaths.self, UltraShare.self,
                      ModelPrice.self, ProviderPolicy.self, Pacing.self, ClaudeUpdates.self])

    /// Plan X1 Ruling 7b: the owner-wide provider-policy switch. Off, no company runs a subscription turn (api-key turns and a
    /// fallback company's key turns go on). Showing refuses inside an agent turn; setting needs the owner shell.
    struct ProviderPolicy: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "provider-policy",
            abstract: "Show or switch whether any company may run turns on your Claude subscription.",
            discussion: "Off: every subscription turn is refused ('subscription turns are off by provider policy'); companies on "
                + "api-key, and fallback companies on their key, keep running. \(BillingCommand.onboarding)\n\n"
                + "EXAMPLES:\n  brahma settings provider-policy\n  brahma settings provider-policy subscription off")
        @Argument(help: ArgumentHelp("subscription (the one route the switch covers).", valueName: "route")) var route: String?
        @Argument(help: "on or off; omit to show.") var value: CompanyGroup.OnOff?

        func run() throws {
            try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
            if let route, route != "subscription" { throw fail("the provider policy covers 'subscription' only") }
            if let value {
                guard route != nil else { throw fail("usage: brahma settings provider-policy subscription on|off") }
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setSubscriptionAllowed(value == .on)
            }
            let (store, _) = try openStore()
            print("provider policy: subscription turns \(try store.subscriptionAllowed() ? "on" : "off")")
        }
    }

    struct TimeZoneSetting: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "timezone", abstract: "Show or set the time zone used for every clock time (an IANA id such as Asia/Kolkata).")
        @Argument(help: "IANA time zone id; omit to show the current one.") var id: String?

        func run() throws {
            if let id {
                try requireOwnerShell()
                let (store, _) = try openStore()
                do { try store.setOwnerTimeZone(id) } catch { throw fail("unknown time zone '\(id)'") }
                print("time zone: \(store.ownerTimeZone().identifier)")
            } else {
                let (store, _) = try openStore()
                print("time zone: \(store.ownerTimeZone().identifier)")
            }
        }
    }

    struct Plan: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "plan", abstract: "Show or set the Claude plan tier, which sets concurrency (pro: 1/1/2, max5x: 1/3/8, max20x: 2/6/16).")
        @Argument(help: "max5x (default), max20x or pro; omit to show the current one.") var tier: PlanTier?

        func run() throws {
            if let tier {
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setPlanTier(tier)
            }
            let (store, _) = try openStore()
            let t = store.planTier()
            print("plan: \(t.rawValue) (low \(t.modeCap(.low)) / balanced \(t.modeCap(.balanced)) / max \(t.modeCap(.max)) concurrent turns, "
                  + "\(t.seatBudget) seats for a new company)")
        }
    }

    struct Share: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "share", abstract: "Show or set the percentage of the weekly allowance the companies may use (10-100; the rest is yours).")
        @Argument(help: "Percent, 10 to 100; omit to show the current one.") var percent: Int?

        func run() throws {
            if let percent {
                guard (10...100).contains(percent) else { throw fail("share must be between 10 and 100 percent") }
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setWeeklyShare(Double(percent) / 100)
            }
            let (store, _) = try openStore()
            print("weekly share: \(Int((store.weeklyShare() * 100).rounded()))%")
        }
    }
}

extension SettingsGroup {
    struct HotPaths: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "hot-paths",
            abstract: "Show or set the globs that serialize merges (lockfiles, manifests, migrations, routers): an item touching one waits for the others that do.")
        @Argument(help: "Globs to use instead, or 'default'; omit to show the current ones.") var globs: [String] = []

        func run() throws {
            if !globs.isEmpty {
                try requireOwnerShell()
                let (store, _) = try openStore()
                do { try store.setHotPaths(globs.count == 1 && globs[0] == "default" ? nil : globs) }
                catch let SettingsError.invalid(why) { throw fail("invalid hot paths: \(why)") }
            }
            let (store, _) = try openStore()
            let gate = CLITextGate.of(store)
            for g in store.hotPaths() { print(gate.line(gate(g))) }
        }
    }
}

extension PlanTier: ExpressibleByArgument {}

extension SettingsGroup {
    enum Switch: String, ExpressibleByArgument, CaseIterable { case on, off }

    struct AutoMerge: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "auto-merge",
            abstract: "Show or switch risk-tiered auto-merge owner-wide: small, lead-configured tier S changes that pass an allowlisted check land without a review turn and are audited after. The master switch: each company must also be switched on ('brahma company set <company> auto-merge-small on').")
        @Argument(help: "on or off; omit to show the current setting.") var value: Switch?

        func run() throws {
            if let value {
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setAutoMerge(value == .on)
            }
            let (store, _) = try openStore()
            print("auto-merge: \(store.autoMergeEnabled() ? "on" : "off")")
        }
    }

    struct AutoMergePaths: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "auto-merge-paths",
            abstract: "Show or set the directories an auto-merged change may touch (every changed path must lie under one).")
        @Argument(help: "Directories to use instead, or 'default'; omit to show the current ones.") var paths: [String] = []

        func run() throws {
            if !paths.isEmpty {
                try requireOwnerShell()
                let (store, _) = try openStore()
                do { try store.setAutoMergePaths(paths.count == 1 && paths[0] == "default" ? nil : paths) }
                catch let SettingsError.invalid(why) { throw fail("invalid auto-merge paths: \(why)") }
            }
            let (store, _) = try openStore()
            let company = try store.companies().first
            let gate = CLITextGate.of(store)
            for p in store.autoMergePaths(companyId: company?.id ?? "") { print(gate.line(gate(p))) }
        }
    }

    enum UpdateHold: String, ExpressibleByArgument, CaseIterable { case hold, allow }

    /// Plan S Task S7c (addendum §7, B17): the hold on claude updates. Held, every `claude` Brahma starts carries
    /// `DISABLE_AUTOUPDATER=1`, and no agent turn of any profile or concierge run starts on a CLI build without a sandbox canary
    /// pass (the exempt diagnostic and zero-inference launches are listed in the spec's addendum §7, S7c fix round 2, m3).
    struct ClaudeUpdates: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "claude-updates",
            abstract: "Show or set the hold on claude updates: held, Brahma's claude processes never update the CLI themselves (a manual 'claude update' still works) and no agent or concierge turn runs on a claude build the sandbox canary has not passed.")
        @Argument(help: "hold or allow; omit to show the current setting.") var value: UpdateHold?

        func run() throws {
            if let value {
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setHoldClaudeUpdates(value == .hold)
            }
            let (store, _) = try openStore()
            let held: Bool
            do { held = try store.holdClaudeUpdates() } catch { throw fail("could not read the hold on claude updates: \(error)") }
            print("claude updates: \(held ? "held" : "allowed")")
        }
    }
}
