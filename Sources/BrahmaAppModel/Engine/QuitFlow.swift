import Foundation

/// Where a quit came from: what it may ask, and whether ⌥ means "stop the engine too".
public enum QuitRequest: Equatable, Sendable {
    /// The owner, in this app: ⌘Q or a menu (`option`: ⌥ held).
    case owner(option: Bool)
    /// Another program's quit event: an updater that starts the app again, the Dock, a script. A ⌥ held then is not for us.
    case program
    /// SIGTERM or SIGINT.
    case signal
    /// macOS logs out, restarts or shuts down.
    case sessionEnd

    /// A quit event's reason (`kAEQuitReason`, 'why?'): there only when the session ends. The event and its class are
    /// `kAEQuitApplication` ('quit') and `kCoreEventClass` ('aevt').
    static let reasonKeyword: AEKeyword = 0x7768_793F
    static let quitEvent: (eventClass: AEEventClass, id: AEEventID) = (0x6165_7674, 0x7175_6974)

    /// `event`: the Apple event being handled, if any; `said`: what this app's own code quits for; `option`: ⌥ is down.
    public static func read(event: NSAppleEventDescriptor?, said: QuitRequest? = nil, option: Bool) -> QuitRequest {
        if let event, event.eventClass == quitEvent.eventClass, event.eventID == quitEvent.id {
            let reason = event.attributeDescriptor(forKeyword: reasonKeyword) ?? event.paramDescriptor(forKeyword: reasonKeyword)
            return reason == nil ? .program : .sessionEnd
        }
        return said ?? .owner(option: option)
    }

    /// Only the owner's own quit may be asked about, or called off.
    var mayAsk: Bool { if case .owner = self { true } else { false } }
}

/// One quit of the app (SVC-9 fix-check N1, N3): whether the engine stops with it, the question before that, and what ends the
/// question without an answer. A logout, another program's quit and a signal are never asked about and never called off: they
/// leave the engine running (launchd ends it with the session), and end a question that is already open the same way. A stop the
/// owner already confirmed still goes out, but none of them waits for it.
@MainActor public final class QuitFlow {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Reading what runs, or the question is open.
        case asking
        /// The quit goes on: the engine is told to stop, or the app closes.
        case leaving
    }

    public enum Plan: Equatable, Sendable { case leaveEngine, stopEngine, askThenStop }

    /// What a SIGTERM or SIGINT does now.
    public enum SignalStep: Equatable, Sendable {
        /// Nothing quits yet: quit.
        case quit
        /// It ended the question: the quit goes on, the engine left running.
        case goOn
        /// Exit at once.
        case force
    }

    public private(set) var phase: Phase = .idle
    private var ended = false
    private var reading: CheckedContinuation<String?, Never>?
    private var stopping: CheckedContinuation<Void, Never>?
    /// Takes the open question off the screen; its answer no longer counts.
    private let dismiss: @MainActor () -> Void
    /// How long a quit that may not be held up still gives the stop the owner confirmed, so that the request goes out before the
    /// app is gone (the engine answers before it stops, within milliseconds).
    private let sending: @MainActor () async -> Void

    public init(dismiss: @escaping @MainActor () -> Void,
                sending: @escaping @MainActor () async -> Void = { do { try await Task.sleep(for: .seconds(1)) } catch {} }) {
        self.dismiss = dismiss
        self.sending = sending
    }

    public var isQuitting: Bool { phase != .idle }

    /// `stopChosen`: Stop Engine and Quit; `unattended`: a smoke run, which has nobody to ask.
    public static func plan(_ request: QuitRequest, stopChosen: Bool, unattended: Bool) -> Plan {
        if unattended, stopChosen { return .stopEngine }
        guard case .owner(let option) = request, stopChosen || option else { return .leaveEngine }
        return .askThenStop
    }

    /// Begins the quit; `finish` carries it out.
    public func begin(_ plan: Plan) {
        ended = false
        phase = plan == .askThenStop ? .asking : .leaving
    }

    /// Asks when `plan` says so (`question`: nil when nothing runs; `ask`: true to stop the engine) and stops the engine.
    /// The owner's yes counts even when something that cannot wait ended the question in the same moment; the engine's answer is
    /// then not waited for. False when the owner called the quit off.
    public func finish(_ plan: Plan, question: @escaping @MainActor () async -> String?, ask: @MainActor (String) async -> Bool,
                       stop: @escaping @MainActor () async -> Void) async -> Bool {
        guard plan != .leaveEngine else { return true }
        if plan == .askThenStop {
            let text = await read(question)
            // Nothing runs: not asked. Ended before the question was up: nobody said yes.
            var yes = !ended
            if yes, let text {
                yes = await ask(text)
                if !yes, !ended {
                    phase = .idle
                    return false
                }
            }
            phase = .leaving
            guard yes else { return true }
        }
        await run(stop)
        return true
    }

    /// `stop`, waited for until it is done or, once the quit may not be held up, for `sending` at most.
    private func run(_ stop: @escaping @MainActor () async -> Void) async {
        await withCheckedContinuation { continuation in
            stopping = continuation
            Task { await stop(); stopWaiting() }
            if ended { hurry() }
        }
    }

    private func hurry() { Task { await sending(); stopWaiting() } }

    private func stopWaiting() {
        stopping?.resume()
        stopping = nil
    }

    /// A second quit while one runs. The reply it waits for is the first one's; one that may not be held up ends the question.
    public func joined(by request: QuitRequest) {
        if !request.mayAsk { endQuestion() }
    }

    /// macOS is about to log out, restart or shut down.
    public func sessionEnds() { endQuestion() }

    /// `total`: signals so far, this one included. A second one always exits at once, and so does one while the app is already
    /// closing (the owner's second request).
    public func signalled(total: Int) -> SignalStep {
        if total > 1 || phase == .leaving { return .force }
        guard phase == .asking else { return .quit }
        endQuestion()
        return .goOn
    }

    private func endQuestion() {
        guard phase != .idle, !ended else { return }
        ended = true
        if stopping != nil { hurry() }
        guard phase == .asking else { return }
        answerRead(nil)
        dismiss()
    }

    /// `question`, or nil as soon as the question is ended: a quit that may not wait does not wait for the engine's answer.
    private func read(_ question: @escaping @MainActor () async -> String?) async -> String? {
        guard !ended else { return nil }
        return await withCheckedContinuation { continuation in
            reading = continuation
            Task { answerRead(await question()) }
        }
    }

    private func answerRead(_ text: String?) {
        reading?.resume(returning: text)
        reading = nil
    }
}
