import Foundation
import Testing
@testable import BrahmaAppModel

/// SVC-9 fix-check N1, N3: what a quit asks and what ends the question. The AppKit half (`AppQuit`: the alert, the Apple event,
/// the reply) is the app's.
@Suite(.scratch) @MainActor struct QuitFlowTests {
    private static func quitEvent(reason: OSType? = nil, asParameter: Bool = false, id: AEEventID = QuitRequest.quitEvent.id) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: QuitRequest.quitEvent.eventClass, eventID: id, targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            let value = NSAppleEventDescriptor(enumCode: reason)
            if asParameter { event.setParam(value, forKeyword: QuitRequest.reasonKeyword) } else {
                event.setAttribute(value, forKeyword: QuitRequest.reasonKeyword)
            }
        }
        return event
    }

    /// The keyword and codes are the system's; a quit event with a reason is the session's end, one without another program's.
    @Test func theQuitEventSaysWhoAsks() {
        #expect(QuitRequest.reasonKeyword == AEKeyword(kAEQuitReason))
        #expect(QuitRequest.quitEvent.eventClass == AEEventClass(kCoreEventClass) && QuitRequest.quitEvent.id == AEEventID(kAEQuitApplication))
        for reason in [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown, kAEQuitAll] {
            #expect(QuitRequest.read(event: Self.quitEvent(reason: OSType(reason)), option: true) == .sessionEnd)
            #expect(QuitRequest.read(event: Self.quitEvent(reason: OSType(reason), asParameter: true), said: .signal, option: false) == .sessionEnd)
        }
        #expect(QuitRequest.read(event: Self.quitEvent(), option: true) == .program, "an updater's quit: its ⌥ is not ours")
        #expect(QuitRequest.read(event: Self.quitEvent(id: 0x6F61_7070), option: true) == .owner(option: true), "not a quit event")
        #expect(QuitRequest.read(event: nil, option: true) == .owner(option: true))
        #expect(QuitRequest.read(event: nil, option: false) == .owner(option: false))
        #expect(QuitRequest.read(event: nil, said: .signal, option: true) == .signal)
    }

    @Test func onlyTheOwnersOwnQuitAsks() {
        func plan(_ request: QuitRequest, chosen: Bool = false, unattended: Bool = false) -> QuitFlow.Plan {
            QuitFlow.plan(request, stopChosen: chosen, unattended: unattended)
        }
        #expect(plan(.owner(option: false)) == .leaveEngine)
        #expect(plan(.owner(option: true)) == .askThenStop)
        #expect(plan(.owner(option: false), chosen: true) == .askThenStop)
        for request in [QuitRequest.program, .signal, .sessionEnd] {
            #expect(plan(request) == .leaveEngine)
            #expect(plan(request, chosen: true) == .leaveEngine, "nobody can confirm it")
        }
        #expect(plan(.owner(option: false), chosen: true, unattended: true) == .stopEngine)
    }

    /// One quit with its question open until `answer`, `flow`'s dismissal, or never.
    @MainActor private final class Quit {
        private(set) var log: [String] = []
        private(set) var flow: QuitFlow!
        private var answer: CheckedContinuation<Bool, Never>?
        private var reading: CheckedContinuation<String?, Never>?
        private var stopped: CheckedContinuation<Void, Never>?
        private var done = false
        private var result: Task<Bool, Never>!

        init() {
            flow = QuitFlow(dismiss: { [unowned self] in
                log.append("dismiss")
                reply(false)
            }, sending: { [unowned self] in log.append("send") })
        }

        /// `readHangs`: the engine does not say what runs; `stopHangs`: it does not answer the stop before `endStop`.
        func start(running: String? = "2 turns", readHangs: Bool = false, stopHangs: Bool = false) {
            flow.begin(.askThenStop)
            result = Task { @MainActor in
                defer { done = true }
                return await flow.finish(.askThenStop, question: { [self] in
                    log.append("read")
                    return readHangs ? await withCheckedContinuation { reading = $0 } : running
                }, ask: { [self] _ in
                    log.append("ask")
                    return await withCheckedContinuation { answer = $0 }
                }, stop: { [self] in
                    log.append("stop")
                    if stopHangs { await withCheckedContinuation { stopped = $0 } }
                })
            }
        }

        func reply(_ yes: Bool) { answer?.resume(returning: yes); answer = nil }
        func until(_ entry: String) async { while !log.contains(entry) { await Task.yield() } }
        var quits: Bool { get async { await result.value } }
        /// Whether the quit went on with the engine's answer still out (which only then comes).
        func quitsUnanswered() async -> Bool {
            for _ in 0..<10_000 where !done { await Task.yield() }
            let early = done
            endStop()
            let quits = await result.value
            return early && quits
        }
        private func endStop() { stopped?.resume(); stopped = nil }
        func endRead() { reading?.resume(returning: "late"); reading = nil }
    }

    @Test func theOwnersAnswerDecides() async {
        let yes = Quit()
        yes.start()
        await yes.until("ask")
        #expect(yes.flow.phase == .asking)
        yes.reply(true)
        #expect(await yes.quits && yes.log == ["read", "ask", "stop"])
        #expect(yes.flow.phase == .leaving)

        let no = Quit()
        no.start()
        await no.until("ask")
        no.reply(false)
        #expect(await !no.quits && no.log == ["read", "ask"])
        #expect(!no.flow.isQuitting, "the next quit starts over")
        no.start(running: nil)
        #expect(await no.quits && no.log == ["read", "ask", "read", "stop"], "nothing runs: not asked")
    }

    /// A logout (its notice, or its quit event), another program's quit and a signal end the open question: the app quits, the
    /// engine is not stopped, and a Cancel can no longer call it off.
    @Test func whatCannotWaitEndsTheQuestion() async {
        let enders: [@MainActor (QuitFlow) -> Void] = [
            { $0.sessionEnds() }, { $0.joined(by: .sessionEnd) }, { $0.joined(by: .program) }, { #expect($0.signalled(total: 1) == .goOn) },
        ]
        for end in enders {
            let quit = Quit()
            quit.start()
            await quit.until("ask")
            quit.flow.joined(by: .owner(option: true))
            #expect(quit.log == ["read", "ask"], "the owner's own second ⌘Q changes nothing")
            end(quit.flow)
            quit.flow.sessionEnds()
            #expect(await quit.quits)
            #expect(quit.log == ["read", "ask", "dismiss"])

            // Before the question is up: an engine that does not answer is not waited for, and nothing is asked.
            let early = Quit()
            early.start(readHangs: true)
            await early.until("read")
            end(early.flow)
            #expect(await early.quits)
            #expect(early.log == ["read", "dismiss"])
            early.endRead()
        }
    }

    /// Stop and Quit was clicked and, before the answer is read, something that cannot wait ends the question: the engine is told
    /// to stop all the same, and the quit does not wait for its answer. So too when it comes while the stop is waited for.
    @Test func theOwnersYesStandsWhenTheQuestionEnds() async {
        let enders: [@MainActor (QuitFlow) -> Void] = [
            { $0.sessionEnds() }, { $0.joined(by: .sessionEnd) }, { $0.joined(by: .program) }, { #expect($0.signalled(total: 1) == .goOn) },
        ]
        for end in enders {
            let quit = Quit()
            quit.start(stopHangs: true)
            await quit.until("ask")
            quit.reply(true)
            end(quit.flow)
            #expect(await quit.quitsUnanswered())
            #expect(quit.log == ["read", "ask", "dismiss", "stop", "send"])
        }
        for end in enders.prefix(3) {
            let late = Quit()
            late.start(stopHangs: true)
            await late.until("ask")
            late.reply(true)
            await late.until("stop")
            late.flow.joined(by: .owner(option: false))
            #expect(late.log == ["read", "ask", "stop"], "the owner's second ⌘Q changes nothing")
            end(late.flow)
            #expect(await late.quitsUnanswered())
            #expect(late.log == ["read", "ask", "stop", "send"], "no question is left to take away")
        }
    }

    /// The app menu's Quit keeps its title and ⌘Q and goes through `AppDelegate.requestQuit`, as the menu bar's does. AppKit's own
    /// `terminate` is called only there, and by the screens that come before there is a model (nothing to ask or stop).
    @Test func everyQuitOfTheAppGoesThroughRequestQuit() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/BrahmaApp")
        let menu = try String(contentsOf: app.appending(path: "BrahmaApp.swift"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let group = try #require(menu.firstIndex(of: "CommandGroup(replacing: .appTermination) {"))
        #expect(menu[(group + 1)...].prefix(2) == [#"Button("Quit Brahma") { AppDelegate.requestQuit() }"#, #".keyboardShortcut("q", modifiers: .command)"#])
        var callers: Set<String> = []
        for case let file as URL in try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)) where file.pathExtension == "swift" {
            if try String(contentsOf: file, encoding: .utf8).contains("terminate(nil)") { callers.insert(file.lastPathComponent) }
        }
        #expect(callers == ["AppQuit.swift", "AppDelegate.swift", "BootProgressView.swift", "StartupErrorView.swift"])
    }

    /// N3: the first signal quits, or ends the question; a second one, or one while the app closes, exits at once.
    @Test func aSecondSignalAlwaysForces() async {
        let quit = Quit()
        #expect(quit.flow.signalled(total: 1) == .quit)
        #expect(quit.flow.signalled(total: 2) == .force)
        quit.start()
        await quit.until("ask")
        #expect(quit.flow.signalled(total: 1) == .goOn)
        #expect(quit.flow.signalled(total: 2) == .force, "while the question goes away")
        #expect(await quit.quits)
        #expect(quit.flow.signalled(total: 1) == .force, "the app is closing")
        let both = Quit()
        both.start()
        await both.until("ask")
        #expect(both.flow.signalled(total: 2) == .force, "two at once, the question open")
        both.reply(false)
        _ = await both.quits
    }
}
