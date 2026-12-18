import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// A native NSMenu (`.menuBarExtraStyle(.menu)`): the theme does not apply. Plan G11: every data line is the summary's
/// gated `Shown` (each row through its own company's gate).
struct MenuBarContent: View {
    let delegate: AppDelegate

    var body: some View {
        if let model = delegate.model {
            let summary = model.menuBar
            // The owner's emergency stop (Task 7c): first, with the global shortcut ⌃⌥⌘. while the menu is open.
            if let line = summary.shownStopLine {
                Text(shown: line)
                Button("Resume") { Task { await model.resumeAfterStop() } }
            } else {
                Button(shown: EngineLabels.stopButton) {
                    if delegate.confirmEmergencyStop() { Task { await model.stopEverything() } }
                }
                .keyboardShortcut(".", modifiers: [.control, .option, .command])
            }
            Divider()
            Text(shown: summary.shownTotals)
            Text(shown: summary.shownPending)
            Text(shown: summary.shownEngine)
            Divider()
            ForEach(summary.rows) { row in
                Button {
                    Task { await model.setCompanyRunning(!row.isRunning, companyId: row.id) }
                } label: {
                    Text(shown: row.shownToggleTitle)
                }
                // Why nothing is running, under the company's name.
                if row.isRunning, let stall = row.shownStall { Text(verbatim: "    ") + Text(shown: stall) }
            }
            if !summary.rows.isEmpty { Divider() }
        }
        if let model = delegate.model {
            // A native menu item: the theme does not reach an NSMenu, so there is nothing of BrahmaTheme to apply here.
            Toggle("Prevent sleep while agents run", isOn: Binding(
                get: { model.preventSleep },
                set: { value in Task { await model.setPreventSleep(value) } }))
            // Plan S Task S7c (B17): Brahma's claude processes never update the CLI themselves, and no turn runs on a build the
            // sandbox canary has not passed; the tested and installed builds under it.
            Toggle("Hold claude updates for agents", isOn: Binding(
                get: { model.holdClaudeUpdates },
                set: { value in Task { await model.setHoldClaudeUpdates(value) } }))
            if let line = model.shownClaudeBuildLine { Text(shown: line) }
        }
        Button("Open Brahma") { delegate.openMainWindowFromMenu() }
            .keyboardShortcut("o")
        // Same safe path as the signal handlers: terminate from a run-loop source, never a main-queue block. Quit leaves the
        // engine service running (Plan R Task 19, RQ1); Stop Engine and Quit (or ⌥ Quit) stops it first.
        Button("Quit Brahma") { AppDelegate.requestQuit() }
            .keyboardShortcut("q")
        Button("Stop Engine and Quit") { delegate.stopEngineAndQuit() }
            .keyboardShortcut("q", modifiers: [.command, .option])
    }
}
