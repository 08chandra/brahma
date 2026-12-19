import AppKit
import BrahmaAppModel

/// The app's quit in AppKit's terms, over `QuitFlow`: the request read from the Apple event, the question's alert, the reply.
@MainActor
final class AppQuit: NSObject {
    /// What the quit needs of the app.
    struct Hooks {
        /// What the owner is asked before the engine stops, or nil when nothing runs.
        var question: @MainActor () async -> String?
        var stopEngine: @MainActor () async -> Void
        /// Before the app exits.
        var close: @MainActor () async -> Void
        /// The owner kept the app open.
        var calledOff: @MainActor () -> Void
    }

    private let alert: StopEngineAlert
    let flow: QuitFlow
    /// What the app's own code quits for (a signal); nil: the owner.
    private var said: QuitRequest?

    override init() {
        let alert = StopEngineAlert()
        self.alert = alert
        flow = QuitFlow(dismiss: { alert.end() })
        super.init()
        // Posted when a logout, restart or shutdown begins: a question still open may not hold it up.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sessionEnds(_:)),
                                                          name: NSWorkspace.willPowerOffNotification, object: nil)
    }

    @objc private func sessionEnds(_ note: Notification) { flow.sessionEnds() }

    /// `terminate` from a run-loop source (`AppDelegate.requestQuit` says why). While a quit runs, another changes nothing.
    func terminate(for request: QuitRequest?) {
        guard !flow.isQuitting else { return }
        said = request
        NSApp.terminate(nil)
        said = nil
    }

    /// `applicationShouldTerminate`. Replies false only when the owner called off their own quit.
    func shouldTerminate(_ app: NSApplication, stopChosen: Bool, unattended: Bool, hooks: Hooks) -> NSApplication.TerminateReply {
        let request = QuitRequest.read(event: NSAppleEventManager.shared().currentAppleEvent, said: said,
                                       option: NSEvent.modifierFlags.contains(.option))
        // Re-entered while a quit runs: the pending reply below completes both.
        if flow.isQuitting {
            flow.joined(by: request)
            return .terminateLater
        }
        let plan = QuitFlow.plan(request, stopChosen: stopChosen, unattended: unattended)
        flow.begin(plan)
        Task { @MainActor in
            guard await flow.finish(plan, question: hooks.question, ask: { await alert.ask($0) }, stop: hooks.stopEngine) else {
                hooks.calledOff()
                app.reply(toApplicationShouldTerminate: false)
                return
            }
            await hooks.close()
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// "Stop the engine and quit?", asked while work runs. It runs from a run-loop source, never inside a main-queue block: the
/// main queue goes on being served, so signals are heard while it is open.
@MainActor
final class StopEngineAlert: NSObject {
    private var open = false
    private var ended = false
    /// The owner's click, kept here: an `end` right after it would replace the modal's own result.
    private var answer: Bool?

    /// True to stop the engine and quit; false when cancelled, or ended (`end`) before a click.
    func ask(_ question: String) async -> Bool {
        ended = false
        return await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { continuation.resume(returning: self.run(question)) }
            }
        }
    }

    private func run(_ question: String) -> Bool {
        guard !ended else { return false }
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop the engine and quit?"
        alert.informativeText = question
        alert.addButton(withTitle: "Stop and Quit").action = #selector(stopAndQuit(_:))
        alert.addButton(withTitle: "Cancel").action = #selector(cancel(_:))
        for button in alert.buttons { button.target = self }
        answer = nil
        open = true
        defer { open = false }
        _ = alert.runModal()
        return answer == true
    }

    @objc private func stopAndQuit(_ sender: Any?) { close(with: true) }
    @objc private func cancel(_ sender: Any?) { close(with: false) }

    private func close(with yes: Bool) {
        answer = yes
        NSApp.stopModal()
    }

    /// Closes the alert, if it is open or about to open, without an answer. One already clicked closes with its answer.
    func end() {
        ended = true
        guard open, answer == nil else { return }
        NSApp.stopModal(withCode: .abort)
        // The modal loop looks at the stop only after an event.
        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(wake, atStart: true)
        }
    }
}
