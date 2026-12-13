import SwiftUI
import BrahmaCore
import BrahmaAppModel
import BrahmaKeychain

struct StartupErrorView: View {
    let error: BootError
    @State private var phase: Phase = .idle
    @State private var confirming = false

    private enum Phase: Equatable {
        case idle, working
        case restored(CompanyText)
        case failed(String)
        case stopped(String)
    }

    var body: some View {
        Panel(title: error.integrityProblem == nil ? "Startup error" : "DATABASE CHECK FAILED") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(error.integrityProblem == nil ? BrahmaTheme.warning : BrahmaTheme.danger)
                    Text(shown: error.integrityProblem == nil
                         ? .engine("Brahma couldn't open its database.")
                         : .engine("Brahma's database failed its integrity check and was not opened."))
                        .font(BrahmaTheme.bodyLarge.weight(.semibold))
                        .foregroundStyle(BrahmaTheme.text0)
                }
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Path", value: BootText.line(error.path), mono: true),
                    error.integrityProblem == nil
                        ? KeyValueRow(label: "Error", value: BootText.line(error.message), mono: true, valueColor: BrahmaTheme.text1)
                        : KeyValueRow(label: "Check", value: BootText.line(error.integrityProblem ?? ""), mono: true, valueColor: BrahmaTheme.text1),
                ])
                switch phase {
                case .idle, .working: EmptyView()
                case .restored(let name):
                    StatusChip(label: "restored", color: BrahmaTheme.success)
                    Text(shown: BootText.line("Restored from " + name + ". Your previous database was kept next to it as brahma.sqlite.pre-restore-…"))
                        .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                case .failed(let message):
                    StatusChip(label: "restore failed", color: BrahmaTheme.danger)
                    Text(shown: BootText.line(message)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1)
                case .stopped(let message):
                    StatusChip(label: "agents stopped", color: BrahmaTheme.warning)
                    Text(shown: BootText.line(message)).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                }
                HStack {
                    Spacer()
                    if error.integrityProblem != nil, case .restored = phase {
                        Button("Relaunch") { relaunch() }
                            .buttonStyle(.brahmaPrimary)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        if error.integrityProblem != nil {
                            Button("Restore latest good backup…") { confirming = true }
                                .buttonStyle(.brahmaPrimary)
                                .disabled(phase == .working)
                        }
                        if error.schemaMismatch {
                            Button("Stop agents") { stopAgents() }
                                .buttonStyle(.brahma)
                                .disabled(phase == .working)
                        }
                        Button("Quit") { NSApp.terminate(nil) }
                            .buttonStyle(error.integrityProblem == nil ? .brahmaPrimary : .brahma)
                            .keyboardShortcut(error.integrityProblem == nil ? .defaultAction : .cancelAction)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 560)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrahmaTheme.bg0)
        .confirmationDialog("Restore the latest good backup?", isPresented: $confirming) {
            Button("Restore") { restore() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: "The newest snapshot that passes its integrity check replaces the database. The current file is kept next to it. Work done after that snapshot is lost from the database; git repositories are not touched.")
        }
    }

    private func restore() {
        phase = .working
        let paths = BrahmaPaths.fromEnvironment()
        Task {
            let result: Phase = await Task.detached {
                // Fix round 1 (I-3): the app's vault (non-interactive) lets the restore scrub purged names' redacted spellings; without
                // one the restore still runs and its note says so (`StartupRestore`).
                let vault = (try? PlatformSecretVault.resolve(paths: paths))?.vault
                do {
                    let outcome = try StartupRestore.restoreLatest(paths: paths, vault: vault)
                    return .restored(outcome.gatedSnapshotName)
                } catch { return .failed("\(error)") }
            }.value
            phase = result
        }
    }

    /// DB1-R16 wave: the engine that holds the lock (another Brahma, `brahma run`) is asked to quit and every turn, check and
    /// merge group it recorded is signalled. No stop can be recorded in a database this build cannot open.
    private func stopAgents() {
        phase = .working
        let paths = BrahmaPaths.fromEnvironment()
        Task {
            let (signalled, engine) = await Task.detached { EmergencyStop.signalWithoutDatabase(paths: paths) }.value
            let asked = engine.map { "Asked the running engine (pid \($0)) to quit. " } ?? "No running engine found. "
            phase = .stopped(asked + "Signalled \(signalled.terminated.count) turn, check or merge process group(s). "
                             + "Nothing keeps them stopped: open the Brahma build that matches this database to stop for good.")
        }
    }

    /// Starts a fresh copy of the app and quits this one.
    private func relaunch() {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", Bundle.main.bundleURL.path]
        try? open.run()
        NSApp.terminate(nil)
    }
}
