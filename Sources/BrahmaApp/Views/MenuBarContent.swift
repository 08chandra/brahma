import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// A native NSMenu (`.menuBarExtraStyle(.menu)`): the theme does not apply. Data lines are `Text(verbatim:)`
/// because company names are owner/agent-controlled.
struct MenuBarContent: View {
    let delegate: AppDelegate

    var body: some View {
        if let model = delegate.model {
            let summary = model.menuBar
            // The owner's emergency stop (Task 7c): first, with the global shortcut ⌃⌥⌘. while the menu is open.
            if let line = summary.stopLine {
                Text(verbatim: line)
                Button("Resume") { Task { await model.resumeAfterStop() } }
            } else {
                Button(EmergencyStop.buttonTitle) {
                    if delegate.confirmEmergencyStop() { Task { await model.stopEverything() } }
                }
                .keyboardShortcut(".", modifiers: [.control, .option, .command])
            }
            Divider()
            Text(verbatim: summary.totals)
            Text(verbatim: summary.pending)
            Text(verbatim: summary.engine)
            Divider()
            ForEach(summary.rows) { row in
                Button {
                    Task { await model.setCompanyRunning(!row.isRunning, companyId: row.id) }
                } label: {
                    Text(verbatim: row.toggleTitle)
                }
                // Why nothing is running, under the company's name.
                if row.isRunning, let stall = row.stallLine { Text(verbatim: "    " + stall) }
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
            if let line = model.claudeBuildLine { Text(verbatim: "    " + line) }
        }
        Button("Open Brahma") { delegate.openMainWindowFromMenu() }
            .keyboardShortcut("o")
        // Same safe path as the signal handlers: terminate from a run-loop source, never a main-queue block.
        Button("Quit Brahma") { AppDelegate.requestQuit() }
            .keyboardShortcut("q")
    }
}
