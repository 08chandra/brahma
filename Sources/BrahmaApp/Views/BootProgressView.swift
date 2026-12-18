import SwiftUI
import BrahmaAppModel

/// The window while the store opens (review B2): what the boot waits for, and the owner's choice when it needs one
/// (review B1: re-point the login service at this app's engine; restart another build on this version).
struct BootProgressView: View {
    let boot: StoreBoot?

    var body: some View {
        ZStack {
            GridBackground()
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                switch boot?.phase ?? .starting {
                case .starting, .finished:
                    progress(.engine("Starting Brahma…"))
                case .updating:
                    progress(.engine("Updating the engine: its running work finishes first, then it restarts on this version of Brahma…"))
                case .migrating:
                    progress(.engine("Updating the database for this version of Brahma…"))
                case .choice(let choice):
                    choiceView(choice)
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

    @ViewBuilder private func choiceView(_ choice: BootChoice) -> some View {
        Text(shown: BootText.choice(choice))
            .font(BrahmaTheme.body)
            .foregroundStyle(BrahmaTheme.text0)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Not now") { Task { await boot?.choose(false) } }.buttonStyle(.brahma)
            switch choice {
            case .repoint:
                Button("Use this app's engine") { Task { await boot?.choose(true) } }
                    .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
            case .restartOtherBuild:
                Button("Restart engine on this version") { Task { await boot?.choose(true) } }
                    .buttonStyle(.brahmaPrimary).keyboardShortcut(.defaultAction)
            }
        }
    }
}
