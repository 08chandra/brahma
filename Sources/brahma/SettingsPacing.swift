import ArgumentParser
import Foundation
import BrahmaCore

extension SettingsGroup {
    /// Plan X1 Task 15: the owner-wide pacing preset. Showing refuses inside an agent turn (Ruling 21); setting needs the owner
    /// shell. Both forms print the preset's effective numbers; `full` also prints the terms reminder.
    struct Pacing: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "pacing",
            abstract: "Show or set how much of your plan Brahma uses: conservative (default), standard or full.",
            discussion: """
                An owner-wide ceiling over every company's usage mode; it narrows a mode and never widens it. conservative: 2 \
                turns at once across all companies, the five-hour gate at 60%, at least 50% of the week reserved, a daily share \
                of the week with no catch-up, and no audits or standups on days nothing landed. standard: each mode's own caps \
                and thresholds, your weekly reserve. full: the hard cap, 97%, your reserve with a 10% floor. Presets pace your \
                subscription; companies on an API key follow their dollar caps, and the concurrency ceiling covers them too. \
                The engine applies a change on its next tick.

                EXAMPLES:
                  brahma settings pacing
                  brahma settings pacing standard
                  brahma settings pacing conservative
                """)

        @Argument(help: ArgumentHelp("conservative, standard or full; omit to show the current preset.", valueName: "preset"))
        var preset: String?

        func run() throws {
            try refuseInsideAgentTurn()  // first, in both forms: inside a turn nothing else is checked (Ruling 21)
            if let preset {
                guard let name = PacingPresetName(rawValue: preset) else {
                    throw fail("unknown pacing preset '\(preset)': conservative, standard or full")
                }
                try requireOwnerShell()
                let (store, _) = try openStore()
                try store.setPacingPreset(name)
                // The saved doctor report's `pacing` item follows the change (round-1 re-review), as a new `brahma doctor` would.
                if var report = try store.latestProbe(), let i = report.items.firstIndex(where: { $0.name == "pacing" }) {
                    report.items[i] = BrahmaCore.Doctor.pacingItem(.named(name), ownerReserve: 1 - store.weeklyShare())
                    try store.saveProbe(report)
                }
            }
            let (store, _) = try openStore()
            let current = PacingPreset.named(try store.pacingPreset())
            for line in current.lines(ownerReserve: 1 - store.weeklyShare(), planTier: store.planTier(), timeZone: store.ownerTimeZone()) {
                print(line)
            }
            if current.name == .full { print(PacingPreset.fullReminder) }
        }
    }
}
