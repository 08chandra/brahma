import SwiftUI
import BrahmaAppModel

/// Shown above the detail pane when the engine service is not simply running (Plan R Task 19).
struct EngineBanner: View {
    let engine: EngineStatus?
    /// Plan G11: the engine's failure line, gated (`AppModel.shownEngineFailure`).
    var engineFailure: Shown?
    /// The reason an owner command paused the engine, gated (`AppModel.shownEngineSuspension`).
    var engineSuspension: Shown?
    /// The service's Recheck (a failed or crash-looping service starts again from its doctor).
    var recheckEngine: () -> Void = {}
    /// Starts a stopped service.
    var startEngine: () -> Void = {}
    /// Opens Settings › Engine.
    var openEngineSettings: () -> Void = {}
    var notice: Shown?
    /// The engine hold (offline, logged out, CLI changed, disk low), in `danger`.
    var hold: Shown?
    /// An account or CLI hold has something to retry.
    var canRetryHold = false
    var retryHold: () -> Void = {}
    /// Agents are paused until the secrets load; the button asks the owner (a Keychain prompt may follow).
    var secrets: Shown?
    var loadSecrets: () -> Void = {}
    /// "Sandbox check failed or pending for claude <v> — see Inbox", while that engine alert waits in the Inbox.
    var sandbox: Shown?
    var openInbox: () -> Void = {}
    /// The owner's emergency stop (Task 7c), in `danger`, with Resume.
    var stopped: Shown?
    var resume: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            if let stopped {
                bar(color: BrahmaTheme.danger, icon: "stop.circle.fill") {
                    GatedText(stopped).textSelection(.enabled)
                    Spacer(minLength: 12)
                    Button("Resume", action: resume).buttonStyle(.brahmaPrimary)
                }
            }
            if let notice {
                bar(color: BrahmaTheme.warning, icon: "exclamationmark.triangle.fill") { GatedText(notice) }
            }
            if let sandbox {
                bar(color: BrahmaTheme.danger, icon: "shield.lefthalf.filled") {
                    GatedText(sandbox)
                    Spacer(minLength: 12)
                    Button("Open Inbox", action: openInbox).buttonStyle(.brahma)
                }
            }
            if let secrets {
                bar(color: BrahmaTheme.danger, icon: "key.fill") {
                    GatedText(secrets)
                    Spacer(minLength: 12)
                    Button("Load secrets", action: loadSecrets).buttonStyle(.brahma)
                }
            }
            if let hold {
                bar(color: BrahmaTheme.danger, icon: "exclamationmark.octagon.fill") {
                    GatedText(hold)
                    Spacer(minLength: 12)
                    if canRetryHold { Button("Retry", action: retryHold).buttonStyle(.brahma) }
                }
            }
            engineBar
        }
    }

    @ViewBuilder private var engineBar: some View {
        if let engine {
            switch engine {
            case .waitingForLock:
                bar(color: BrahmaTheme.ready, icon: "terminal") {
                    GatedText(EngineHeldText.banner)
                }
            case .failed:
                bar(color: BrahmaTheme.warning, icon: "exclamationmark.triangle.fill") {
                    GatedText(engineFailure ?? .withheldLine)
                    Spacer(minLength: 12)
                    Button("Retry", action: recheckEngine).buttonStyle(.brahma)
                    Button("Engine settings", action: openEngineSettings).buttonStyle(.brahma)
                }
            case .crashLoop:
                bar(color: BrahmaTheme.danger, icon: "exclamationmark.octagon.fill") {
                    Text(verbatim: "The engine stopped after repeated crashes. Recheck starts it again; its log is in Settings › Engine.")
                    Spacer(minLength: 12)
                    Button("Recheck", action: recheckEngine).buttonStyle(.brahma)
                    Button("Engine settings", action: openEngineSettings).buttonStyle(.brahma)
                }
            case .updatePending:
                bar(color: BrahmaTheme.ready, icon: "arrow.triangle.2.circlepath") {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "Updating the engine: running work finishes first, then it restarts on this version of Brahma.")
                }
            case .olderElsewhere(let kept):
                // Kept (review M1): no question is open, so nothing is said here; Settings › Engine names the engine kept.
                if !kept {
                    bar(color: BrahmaTheme.warning, icon: "questionmark.circle") {
                        Text(verbatim: "An older Brahma engine from another copy of Brahma is running. Choose in Settings › Engine which one runs the engine.")
                        Spacer(minLength: 12)
                        Button("Engine settings", action: openEngineSettings).buttonStyle(.brahma)
                    }
                }
            case .newerEngine:
                bar(color: BrahmaTheme.warning, icon: "arrow.down.circle") {
                    Text(verbatim: "A newer Brahma engine is running — update this app. Until then Brahma shows what it can and leaves the engine alone.")
                    Spacer(minLength: 12)
                    Button("Engine settings", action: openEngineSettings).buttonStyle(.brahma)
                }
            case .otherBuild:
                bar(color: BrahmaTheme.warning, icon: "questionmark.circle") {
                    Text(verbatim: "Another build of Brahma runs the engine, and Brahma can't tell which is newer. Settings › Engine has the way to run this version.")
                    Spacer(minLength: 12)
                    Button("Engine settings", action: openEngineSettings).buttonStyle(.brahma)
                }
            case .suspended:
                bar(color: BrahmaTheme.ready, icon: "pause.circle") {
                    Text(verbatim: "Engine paused for an owner command:")
                    GatedText(engineSuspension ?? .withheldLine)
                }
            case .stopped:
                bar(color: BrahmaTheme.warning, icon: "stop.circle") {
                    Text(verbatim: "The engine is stopped: agents don't run until it starts.")
                    Spacer(minLength: 12)
                    Button("Start engine", action: startEngine).buttonStyle(.brahma)
                }
            case .stopping:
                bar(color: BrahmaTheme.text1, icon: nil) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "Stopping agents…")
                }
            case .starting, .service:
                EmptyView()
            }
        }
    }

    private func bar<Content: View>(color: Color, icon: String?, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).font(.system(size: 11)).foregroundStyle(color) }
            content()
        }
        .font(BrahmaTheme.body)
        .foregroundStyle(BrahmaTheme.text0)
        .padding(.horizontal, BrahmaTheme.spaceM)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: BrahmaTheme.panelHeaderHeight, alignment: .leading)
        .background(color.opacity(0.15))
        .background(BrahmaTheme.bg0)
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
        .overlay(alignment: .bottom) { Hairline() }
    }
}
