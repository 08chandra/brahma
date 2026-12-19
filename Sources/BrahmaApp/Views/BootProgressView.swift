import SwiftUI
import AppKit
import BrahmaAppModel

/// The window while the store opens (review B2): what the boot waits for, and the owner's choice when it needs one
/// (review B1: re-point the login service at this app's engine, waiting for its running turns or interrupting them;
/// restart another build on this version). An "Updating" that goes on past `StoreBoot.slowAfter` offers
/// Retry, Quit and the engine's state, with a way to stop it now (fix-check: the owner is never stuck on "Updating").
struct BootProgressView: View {
    let boot: StoreBoot?
    @State private var showEngine = false

    var body: some View {
        ZStack {
            GridBackground()
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                switch boot?.phase ?? .starting {
                case .starting, .finished:
                    progress(.engine("Starting Brahma…"))
                case .updating:
                    if let waiting = boot?.waitingForTurnsShown {
                        progress(waiting)
                    } else {
                        progress(.engine("Updating the engine: its running work finishes first, then it restarts on this version of Brahma…"))
                    }
                    if boot?.slow == true { slowControls }
                case .migrating:
                    progress(.engine("Updating the database for this version of Brahma…"))
                case .choice(let choice):
                    choiceView(choice)
                }
                if let problem = boot?.problem {
                    Text(shown: problem.shown).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.warning)
                }
            }
            .padding(BrahmaTheme.spaceL)
            .frame(maxWidth: 560, alignment: .leading)
        }
    }

    private func progress(_ text: Shown) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            ProgressView().controlSize(.small)
            Text(shown: text).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
        }
    }

    @ViewBuilder private var slowControls: some View {
        Text(shown: .engine("This is taking a while. The engine may still be finishing long turns."))
            .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
        HStack {
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.brahma)
            Button("Engine settings") {
                showEngine.toggle()
                if showEngine { Task { await boot?.refreshEngine() } }
            }.buttonStyle(.brahma)
            Spacer()
            Button("Retry") { Task { await boot?.retry() } }.buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
        }
        if showEngine {
            Panel(title: "Engine", content: {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    if let engine = boot?.engine {
                        Text(shown: engine.shown).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                        HStack {
                            Text(shown: engine.stopHint)
                                .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text2)
                            Spacer()
                            Button("Stop the engine now") { Task { await boot?.stopEngineNow() } }.buttonStyle(.brahma)
                        }
                    } else {
                        Text(shown: .engine("No engine answers right now.")).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    }
                    Button("Refresh") { Task { await boot?.refreshEngine() } }.buttonStyle(.brahma)
                }
            })
        }
    }

    @ViewBuilder private func choiceView(_ choice: BootChoice) -> some View {
        Text(shown: choice.shown)
            .font(BrahmaTheme.body)
            .foregroundStyle(BrahmaTheme.text0)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Not now") { Task { await boot?.choose(.decline) } }.buttonStyle(.brahma)
            switch choice {
            case .repoint where choice.mayInterrupt:
                Button("Interrupt them") { Task { await boot?.choose(.acceptInterrupting) } }.buttonStyle(.brahma)
                Button("Wait for them") { Task { await boot?.choose(.accept) } }
                    .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
            case .repoint:
                Button("Use this app's engine") { Task { await boot?.choose(.accept) } }
                    .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
            case .restartOtherBuild:
                Button("Restart engine on this version") { Task { await boot?.choose(.accept) } }
                    .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
            }
        }
    }
}
