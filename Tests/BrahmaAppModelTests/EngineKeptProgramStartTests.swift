import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

/// Keep never turns into a silent switch: while this connection holds the owner's choice, every start from here (none
/// answers, Retry) runs the kept program. One that cannot be started is said, with the way to this app's engine, and this
/// app's program is not started in its place.
extension EngineConnectionTests {
    nonisolated static let keptOther = URL(fileURLWithPath: "/Users/x/old/Brahma.app/Contents/Helpers/brahma")
    static let keptOffer = " The engine you kept (/Users/x/old/Brahma.app/Contents/Helpers/brahma) is the one being started; "
        + "to run this app's instead, choose Use this app's engine in Settings › Engine."

    /// An older engine of the LaunchAgent's other program, kept by the owner, with the monitor running.
    func keptEngine(_ paths: BrahmaPaths, client: FakeEngineClient, installer: FakeInstaller, refusal: Text = Text(),
                    isExecutable: @escaping @Sendable (URL) -> Bool = { _ in true }, keep: Bool = true) async -> EngineConnection {
        client.build = BuildStamp(version: "1.2.0", build: "499.older")
        installer.ensure = .needsOwner(recorded: Self.keptOther)
        let c = quiet(paths, client: client, installer: installer, refusal: refusal, build: BuildStamp(version: "1.2.0", build: "500.app"),
                      isExecutable: isExecutable)
        c.start()
        #expect(await until { c.status == .olderElsewhere(kept: false) })
        if keep {
            c.keepRecordedProgram()
            #expect(c.status == .olderElsewhere(kept: true))
        }
        return c
    }

    static let backText = "The login service's engine (/Users/x/old/Brahma.app/Contents/Helpers/brahma) can be run again. Nothing was "
        + "started: choose in Settings › Engine whether to keep it or to use this app's engine."

    /// R2: while the question is open, every automatic start runs the program of the engine that last answered. With the
    /// login service turned off, the second start used to run this app's engine (the first had changed the status), which
    /// may migrate the database so that the other can no longer open it.
    @Test func whileTheQuestionIsOpenEveryAutomaticStartRunsTheSameProgram() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        let c = await keptEngine(paths, client: client, installer: installer, keep: false)
        client.reachable = false
        #expect(await until { self.failure(c) != nil })
        #expect(installer.launched == Array(repeating: Self.keptOther, count: EngineConnection.quietLaunchLimit), "\(installer.launched)")
        #expect(c.repointCandidate == Self.keptOther && !c.keptRecordedProgram, "the question stands")
        // Retry too.
        #expect(await c.recheck() == .requested)
        #expect(installer.launched.allSatisfy { $0 == Self.keptOther } && installer.launched.count == EngineConnection.quietLaunchLimit + 1)
        await c.close()
    }

    /// R2: the same with the other program gone after the first start: nothing more starts, this app's engine least of
    /// all, and the question stands.
    @Test func whileTheQuestionIsOpenAProgramGoneBetweenStartsEndsTheStarts() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value }, keep: false)
        client.reachable = false
        #expect(await until { installer.launched.count == 1 })
        gone.value = true
        #expect(await until { self.failure(c) == Self.goneText })
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 30 })
        #expect(installer.launched == [Self.keptOther], "\(installer.launched)")
        #expect(failure(c) == Self.goneText && c.repointCandidate == Self.keptOther && c.repointCandidateGone)
        await c.close()
    }

    /// R1: "gone" is looked at again when the owner acts. The program came back: Retry and Start say so and start nothing
    /// (not this app's engine either); the normal question is open again, and Keep then starts the program kept.
    @Test func aProgramThatCameBackIsAskedAboutAgainAndNothingStartsUntilTheOwnerChooses() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value })
        gone.value = true
        client.reachable = false
        #expect(await until { self.failure(c) == Self.goneText })
        gone.value = false
        // The monitor alone does not look again, and starts nothing.
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 10 })
        #expect(failure(c) == Self.goneText && installer.launched.isEmpty)
        #expect(await c.recheck() == .requested)
        #expect(failure(c) == Self.backText, "\(failure(c) ?? "")")
        #expect(!c.repointCandidateGone && !c.keptRecordedProgram && c.repointCandidate == Self.keptOther)
        await c.startService()
        #expect(failure(c) == Self.backText && installer.launched.isEmpty, "\(installer.launched)")
        let later = time.waits.count
        #expect(await until { self.time.waits.count > later + 10 })
        #expect(installer.launched.isEmpty, "no automatic start before the owner chose: \(installer.launched)")
        c.keepRecordedProgram()
        #expect(c.keptRecordedProgram)
        await c.startService()
        #expect(!installer.launched.isEmpty && installer.launched.allSatisfy { $0 == Self.keptOther }, "\(installer.launched)")
        await c.close()
    }

    /// R1: Keep itself looks again (a program that is back can be kept; one still gone cannot), and before "gone" is said
    /// the LaunchAgent is read again: `brahma engine install` may have made it this app's since, and then there is no
    /// question left.
    @Test func keepLooksAgainAndTheLaunchAgentIsReadAgainBeforeGoneIsSaid() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value })
        gone.value = true
        client.reachable = false
        #expect(await until { self.failure(c) == Self.goneText })
        c.keepRecordedProgram()
        #expect(!c.keptRecordedProgram && c.repointCandidateGone, "still gone")
        gone.value = false
        c.keepRecordedProgram()
        #expect(c.keptRecordedProgram && !c.repointCandidateGone)
        // Gone again; meanwhile the LaunchAgent was installed for this app's program from Terminal.
        gone.value = true
        installer.recorded = Self.program
        await c.startService()
        #expect(c.repointCandidate == nil && !c.keptRecordedProgram && !c.repointCandidateGone)
        #expect(installer.launched == [Self.program], "the LaunchAgent names this app's engine now: \(installer.launched)")
        await c.close()
    }

    /// R1: a Restart looks again as well, before anything is stopped.
    @Test func restartLooksAgainBeforeItStopsAnything() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value })
        gone.value = true
        await c.restartService()
        #expect(c.repointCandidateGone && !client.requests.contains("Shutdown(now)"))
        gone.value = false
        await c.restartService()
        #expect(!c.repointCandidateGone && !client.requests.contains("Shutdown(now)") && installer.launched.isEmpty)
        #expect(c.problem == Self.backText, "\(c.problem ?? "")")
        c.keepRecordedProgram()
        await c.restartService()
        #expect(client.requests.contains("Shutdown(now)") && installer.launched == [Self.keptOther], "\(installer.launched)")
        await c.close()
    }

    /// R3: a Remove that worked ends the choice, as an install does: nothing of the removed LaunchAgent is offered, and the
    /// app runs its own engine. A Remove that failed clears nothing.
    @Test func removeClearsTheChoiceOnlyWhenItWorked() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        let c = await keptEngine(paths, client: client, installer: installer)
        client.reachable = false
        installer.uninstallError = .invalid("the plist could not be removed")
        await c.uninstall()
        #expect(c.repointCandidate == Self.keptOther && c.keptRecordedProgram, "a failed Remove clears nothing")
        #expect(installer.launched.allSatisfy { $0 == Self.keptOther }, "\(installer.launched)")
        installer.uninstallError = nil
        let before = installer.launched.count
        await c.uninstall()
        #expect(c.repointCandidate == nil && !c.keptRecordedProgram && !c.repointCandidateGone)
        #expect(Array(installer.launched.dropFirst(before)) == [Self.program], "\(installer.launched)")
        await c.close()
    }

    /// The kept engine goes away: it is the kept program that is started, each time. One that starts and refuses says its
    /// reason, with the way to this app's engine; Retry starts the kept one again.
    @Test func aKeptEngineThatGoesAwayIsStartedAgainAndItsRefusalIsSaid() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), refusal = Text()
        let c = await keptEngine(paths, client: client, installer: installer, refusal: refusal)
        client.reachable = false
        refusal.value = "the data home is refused: mode 0755"
        #expect(await until { self.failure(c)?.hasPrefix("The engine service does not start") == true })
        #expect(installer.launched == Array(repeating: Self.keptOther, count: EngineConnection.quietLaunchLimit), "\(installer.launched)")
        #expect(failure(c) == "The engine service does not start: the data home is refused: mode 0755. Fix that, then press Retry."
            + Self.keptOffer)
        #expect(await c.recheck() == .requested)
        #expect(installer.launched.count == EngineConnection.quietLaunchLimit + 1 && installer.launched.allSatisfy { $0 == Self.keptOther })
        #expect(!installer.calls.contains { $0.hasPrefix("install") })
        await c.close()
    }

    static let goneText = "The login service's engine (/Users/x/old/Brahma.app/Contents/Helpers/brahma) is gone, or is no longer a program "
        + "that can be run, so it was not started. Brahma did not start its own engine in its place; to do that, choose "
        + "Use this app's engine in Settings › Engine."

    /// The kept program is gone (or no longer a program) when it is to be started: nothing is started, this app's least of
    /// all, and nothing is tried again. The state says so, the choice is over, and the owner is asked again with this
    /// app's engine offered; that switch works.
    @Test func aKeptProgramThatIsGoneIsSaidAndNothingIsStartedInItsPlace() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value })
        gone.value = true
        client.reachable = false
        #expect(await until { self.failure(c) != nil })
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 10 })
        #expect(failure(c) == Self.goneText)
        #expect(installer.launched.isEmpty, "\(installer.launched)")
        #expect(c.repointCandidate == Self.keptOther && !c.keptRecordedProgram && c.repointCandidateGone, "asked again")
        c.keepRecordedProgram()
        #expect(!c.keptRecordedProgram, "a program that is gone is not kept")
        // Start and Retry start nothing either.
        await c.startService()
        #expect(installer.launched.isEmpty && failure(c) == Self.goneText)
        await c.repoint()
        #expect(installer.calls.contains { $0.hasPrefix("install") })
        #expect(c.repointCandidate == nil && !c.keptRecordedProgram && !c.repointCandidateGone)
        await c.close()
    }

    /// Review P1: the LaunchAgent names a program that is gone, and the owner is to choose (`ensureCurrent` under running
    /// work): the same. Nothing is started in its place when the engine goes.
    @Test func aRecordedProgramThatIsGoneWhenReadIsAskedAboutAndNothingIsStarted() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        installer.ensure = .needsOwner(recorded: Self.keptOther)
        let c = quiet(paths, client: client, installer: installer, isExecutable: { _ in false })
        c.start()
        #expect(await until { c.repointCandidate == Self.keptOther })
        #expect(c.repointCandidateGone && !c.keptRecordedProgram)
        client.reachable = false
        #expect(await until { self.failure(c) != nil })
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 10 })
        #expect(failure(c) == Self.goneText && installer.launched.isEmpty, "\(installer.launched)")
        await c.close()
    }

    /// Review P1: Restart starts the kept program by the owner's choice, not by the status of the moment: also when the
    /// running engine has this app's build, when its build's order cannot be told, and when a poll just went unanswered.
    @Test(arguments: ["sameBuild", "otherBuild", "unanswered"])
    func restartStartsTheKeptProgramWhateverTheStatusIs(_ moment: String) async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        let c = await keptEngine(paths, client: client, installer: installer)
        switch moment {
        case "sameBuild":
            client.build = BuildStamp(version: "1.2.0", build: "500.app")
            #expect(await until { c.status == .service })
        case "otherBuild":
            client.build = BuildStamp(version: "1.2.0", build: "abc-no-number")
            #expect(await until { c.status == .otherBuild })
        default:
            client.reachable = false
            _ = await c.poll()
            client.reachable = true
        }
        await c.restartService()
        #expect(c.problem == nil, "\(c.problem ?? "")")
        #expect(!installer.launched.isEmpty && installer.launched.allSatisfy { $0 == Self.keptOther }, "\(moment): \(installer.launched)")
        #expect(c.repointCandidate == Self.keptOther && c.keptRecordedProgram)
        await c.close()
    }

    /// Review P1: a kept program that is gone is never restarted for. The running engine is not stopped; the owner is told
    /// and asked again.
    @Test func aRunningEngineIsNotStoppedForARestartOfAProgramThatIsGone() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser), gone = StopFlag()
        let c = await keptEngine(paths, client: client, installer: installer, isExecutable: { _ in !gone.value })
        gone.value = true
        await c.restartService()
        #expect(!client.requests.contains("Shutdown(now)") && installer.launched.isEmpty, "\(client.requests)")
        #expect(c.problem == Self.goneText.replacingOccurrences(of: "so it was not started", with: "so the engine was not restarted"))
        #expect(c.status == .olderElsewhere(kept: false) && !c.keptRecordedProgram && c.repointCandidateGone)
        #expect(c.repointCandidate == Self.keptOther)
        await c.close()
    }

    /// The start of the kept program is refused (launchd, or the launcher): its error is said, with the way to this app's
    /// engine, and this app's program is never started in its place.
    @Test func aKeptProgramWhoseStartIsRefusedIsSaidAndNothingIsStartedInItsPlace() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        let c = await keptEngine(paths, client: client, installer: installer)
        installer.launchError = .invalid("the engine program is inside the data home")
        client.reachable = false
        #expect(await until { self.failure(c)?.hasPrefix("The engine you kept") == true })
        let first = try #require(failure(c))
        #expect(first.hasPrefix("The engine you kept (\(Self.keptOther.path)) can't be started: ")
            && first.contains("the engine program is inside the data home")
            && first.hasSuffix("Brahma did not start its own engine in its place; to do that, choose Use this app's engine in Settings › Engine."),
                "\(first)")
        #expect(await until { installer.launched.count == EngineConnection.quietLaunchLimit })
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 30 })
        #expect(installer.launched == Array(repeating: Self.keptOther, count: EngineConnection.quietLaunchLimit), "\(installer.launched)")
        let last = try #require(failure(c))
        #expect(last.hasPrefix("The engine service could not be started: ") && last.hasSuffix(Self.keptOffer), "\(last)")
        await c.close()
    }
}
