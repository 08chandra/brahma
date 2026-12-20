import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Settings › Engine (Plan R Task 19): the engine service's state, holds, doctor and canary; the login service (install,
/// remove, start at login); Start, Stop, Restart and Recheck; and the last lines of its log. Every service-supplied text is
/// drawn from `AppModel.engineSettings`, gated.
struct EngineSettingsPanel: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                if let settings = model.engineSettings {
                    statusPanel(settings)
                    if !settings.holds.isEmpty { holdsPanel(settings) }
                    loginPanel(settings)
                    logPanel(settings)
                } else {
                    Panel(title: "Engine", content: {
                        Text(verbatim: "Brahma is not connected to its engine.").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    })
                }
            }
            .padding(BrahmaTheme.spaceS)
        }
        .background(BrahmaTheme.bg0)
        .task {
            // The log is reread while the panel is open.
            while !Task.isCancelled {
                await model.refreshEngineLog()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func statusPanel(_ settings: ShownEngineSettings) -> some View {
        Panel(title: "Engine", accessory: {
            HStack(spacing: BrahmaTheme.spaceS) {
                if settings.working { ProgressView().controlSize(.small) }
                Button("Recheck") { Task { await model.recheckEngine() } }.buttonStyle(.brahma)
                if settings.isRunning {
                    Button("Restart") { Task { await model.engine?.restartService() } }.buttonStyle(.brahma)
                    Button("Stop") { Task { await model.engine?.stopService() } }.buttonStyle(.brahma)
                } else {
                    Button("Start") { Task { await model.engine?.startService() } }.buttonStyle(.brahmaPrimary)
                }
            }
            .disabled(settings.working)
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                GatedText(settings.state).font(BrahmaTheme.body)
                    .foregroundStyle(settings.isProblem ? BrahmaTheme.danger : BrahmaTheme.text0)
                KeyValueGrid(rows: settings.rows.map { KeyValueRow(label: $0.label, value: $0.value, mono: true) })
                actionPrompt(settings)
                if let problem = settings.problem {
                    GatedText(problem).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger).textSelection(.enabled)
                }
                Text(verbatim: "Quitting Brahma leaves the engine running, so agents keep working. ⌥ Quit stops it first.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
            }
        })
    }

    /// Install, Restart, Remove or Stop asked while work runs: what it would interrupt, and the wait for it.
    @ViewBuilder private func actionPrompt(_ settings: ShownEngineSettings) -> some View {
        if let question = settings.question {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: question).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.warning)
                Spacer(minLength: BrahmaTheme.spaceS)
                Button("Cancel") { model.engine?.cancelPending() }.buttonStyle(.brahma)
                if settings.pendingAction == .stop {
                    Button("Stop now") { Task { await model.engine?.proceedNow() } }.buttonStyle(.brahma)
                } else {
                    Button("Interrupt") { Task { await model.engine?.proceedNow() } }.buttonStyle(.brahma)
                    Button("Wait") { Task { await model.engine?.proceedWhenIdle() } }
                        .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
                }
            }
        }
        if let waiting = settings.waiting {
            HStack(spacing: BrahmaTheme.spaceS) {
                ProgressView().controlSize(.small)
                Text(shown: waiting).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                Spacer(minLength: BrahmaTheme.spaceS)
                Button("Cancel") { model.engine?.cancelPending() }.buttonStyle(.brahma)
            }
        }
    }

    private func holdsPanel(_ settings: ShownEngineSettings) -> some View {
        Panel(title: "Holds", content: {
            KeyValueGrid(rows: settings.holds.map { KeyValueRow(label: $0.label, value: $0.value, mono: true) })
        })
    }

    private func loginPanel(_ settings: ShownEngineSettings) -> some View {
        Panel(title: "Login service", accessory: {
            HStack(spacing: BrahmaTheme.spaceS) {
                if settings.canInstall {
                    Button("Install") { Task { await model.engine?.install() } }.buttonStyle(.brahmaPrimary)
                }
                if settings.canUninstall {
                    Button("Remove") { Task { await model.engine?.uninstall() } }.buttonStyle(.brahma)
                }
            }
            .disabled(settings.working)
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                Text(verbatim: "Installed, the engine runs as a login service: it starts when you log in and restarts after a crash, with Brahma open or not.")
                    .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                if settings.canUninstall {
                    Toggle("Start the engine when I log in", isOn: Binding(
                        get: { settings.autostart },
                        set: { on in Task { await model.engine?.setAutostart(on) } }))
                    .disabled(settings.working)
                }
                if let repoint = settings.repoint {
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(repoint).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                        Spacer(minLength: BrahmaTheme.spaceS)
                        Button("Use this app's engine") { Task { await model.engine?.repoint() } }.buttonStyle(.brahmaPrimary)
                        if !settings.repointKept, !settings.repointGone {
                            Button("Keep") { model.engine?.keepRecordedProgram() }.buttonStyle(.brahma)
                        }
                    }
                }
            }
        })
    }

    private func logPanel(_ settings: ShownEngineSettings) -> some View {
        Panel(title: "Log", content: {
            VStack(alignment: .leading, spacing: 2) {
                if settings.logLines.isEmpty {
                    Text(verbatim: "NO LOG YET").font(BrahmaTheme.monoSmall).tracking(BrahmaTheme.labelTracking)
                        .foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(Array(settings.logLines.suffix(80).enumerated()), id: \.offset) { _, line in
                    GatedText(line).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                        .lineLimit(1).truncationMode(.tail).textSelection(.enabled)
                }
            }
        })
    }
}
