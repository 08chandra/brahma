import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

extension EngineConnectionTests {
    /// Final review F6: an older service whose LaunchAgent names another `brahma` that exists is not asked to restart (launchd
    /// would only start that older program again, after its running work was drained for nothing): the owner is asked which
    /// engine to use first. Choosing this app's installs (which restarts it); keeping the other asks nothing either.
    @Test func olderServiceIsNotAskedToRestartWhileTheRepointQuestionIsOpen() async throws {
        let (_, paths) = try makeHome()
        let app = BuildStamp(version: "1.2.0", build: "500.app")
        let other = URL(fileURLWithPath: "/Users/x/old/Brahma.app/Contents/Helpers/brahma")
        for keep in [false, true] {
            let client = FakeEngineClient(), installer = FakeInstaller(.loaded), clock = FakeTime()
            client.build = BuildStamp(version: "1.2.0", build: "499.older")
            installer.ensure = .needsOwner(recorded: other)
            let c = connection(paths, client: client, installer: installer, time: clock, build: app)
            c.start()
            #expect(await until(clock) { c.repointCandidate == other })
            #expect(await until(clock) { clock.waits.count >= 5 })
            // Review L3: nothing is updating, and the window does not say so: an older engine of another program runs.
            #expect(c.status == .olderElsewhere(kept: false))
            #expect(c.status.isProblem)
            #expect(c.status.shown(gate: .unread).text == "An older Brahma engine from another copy of Brahma is running: choose in Engine settings which one runs")
            #expect(!client.requests.contains("RestartForUpgrade"), "\(client.requests)")
            if keep {
                c.keepRecordedProgram()
                let waits = clock.waits.count
                #expect(await until(clock) { clock.waits.count >= waits + 5 })
                #expect(!client.requests.contains("RestartForUpgrade"), "kept: \(client.requests)")
                #expect(!installer.calls.contains { $0.hasPrefix("install") })
                // Review M1: kept is said as kept. No question is open (no problem, the banner's case is silent), and the
                // program stays known, so Settings can still offer this app's engine.
                #expect(c.status == .olderElsewhere(kept: true), "kept: still not an update")
                #expect(!c.status.isProblem)
                #expect(c.status.shown(gate: .unread).text == "Running the older Brahma engine you kept, from another copy of Brahma")
                #expect(c.repointCandidate == other && c.keptRecordedProgram)
            }
            await c.close()
        }
        #expect(asks.claim(), "the once-per-launch ask was never spent on a restart that changes nothing")
    }

    /// Review M1: Settings › Engine around the choice. An older engine of the LaunchAgent's other program counts as running
    /// (Restart and Stop are offered); after Keep the line says which engine was kept and only this app's engine is offered;
    /// Restart then starts the recorded program again, also where this home runs the service unmanaged, and installs nothing.
    @Test func aKeptEngineIsNamedAndRestartedAsItIs() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths)
        await model.load()
        await model.refreshDisplayGates(force: true)
        defer { model.stopPolling() }
        let other = URL(fileURLWithPath: "/Users/x/old/Brahma.app/Contents/Helpers/brahma")
        let client = FakeEngineClient(), installer = FakeInstaller(.disabledByUser)
        client.build = BuildStamp(version: "1.2.0", build: "499.older")
        installer.ensure = .needsOwner(recorded: other)
        let c = connection(paths, client: client, installer: installer, build: BuildStamp(version: "1.2.0", build: "500.app"))
        model.engine = c
        #expect(await c.poll())
        var settings = try #require(model.engineSettings)
        #expect(settings.isRunning && settings.isProblem && !settings.repointKept)
        #expect(settings.repoint?.text == "The login service runs \(other.path). Use this app's engine instead?")

        c.keepRecordedProgram()
        settings = try #require(model.engineSettings)
        #expect(settings.isRunning && !settings.isProblem && settings.repointKept)
        #expect(settings.state.text == "Running the older Brahma engine you kept, from another copy of Brahma")
        #expect(settings.repoint?.text == "You kept the login service's engine: \(other.path). Restart starts that one again.")

        await c.restartService()
        #expect(client.requests.contains("Shutdown(now)"))
        #expect(installer.launched == [other], "the recorded engine, not this app's: \(installer.launched)")
        #expect(!installer.calls.contains { $0.hasPrefix("install") })
        #expect(c.status == .olderElsewhere(kept: true) && c.repointCandidate == other)

        // The owner's switch is still there, and ends the matter.
        await c.repoint()
        #expect(installer.calls.contains { $0.hasPrefix("install") })
        #expect(c.repointCandidate == nil && !c.keptRecordedProgram)
        #expect(try #require(model.engineSettings).repoint == nil)
    }

    /// Review M1: a service of another build whose order cannot be told counts as running, and Restart does what its line
    /// says: this app's engine starts. While the LaunchAgent names another program a restart could start either, so none is
    /// made, and the line names what does run this version.
    @Test func restartOfAnotherBuildRunsThisVersionOrSaysWhatDoes() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths)
        await model.load()
        await model.refreshDisplayGates(force: true)
        defer { model.stopPolling() }
        let other = URL(fileURLWithPath: "/Users/x/old/Brahma.app/Contents/Helpers/brahma")
        for recorded in [false, true] {
            let client = FakeEngineClient(), installer = FakeInstaller(.loaded), clock = FakeTime()
            client.build = BuildStamp(version: "1.2.0", build: "abc-no-number")
            if recorded { installer.ensure = .needsOwner(recorded: other) }
            let c = connection(paths, client: client, installer: installer, time: clock, build: BuildStamp(version: "1.2.0", build: "500.app"))
            model.engine = c
            c.start()
            #expect(await until(clock) { c.status == .otherBuild && installer.calls.contains("ensureCurrent") })
            let settings = try #require(model.engineSettings)
            #expect(settings.isRunning, "Restart and Stop are offered")
            await c.restartService()
            if recorded {
                #expect(settings.state.text == "Another build of Brahma runs the engine: Use this app's engine, below, runs this version")
                #expect(!client.requests.contains("Shutdown(now)") && installer.launched.isEmpty, "\(client.requests)")
                #expect(c.problem?.contains("choose Use this app's engine to run this version") == true, "\(c.problem ?? "")")
            } else {
                #expect(settings.state.text == "Another build of Brahma runs the engine: Restart runs this version")
                #expect(client.requests.contains("Shutdown(now)"))
                #expect(installer.launched == [Self.program], "\(installer.launched)")
            }
            await c.close()
        }
    }

    /// The other side: with the LaunchAgent naming this app's program (or none installed), the older service is asked, once.
    @Test func olderServiceOfThisProgramIsStillAskedToRestart() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded), clock = FakeTime()
        client.build = BuildStamp(version: "1.2.0", build: "499.older")
        let c = connection(paths, client: client, installer: installer, time: clock, build: BuildStamp(version: "1.2.0", build: "500.app"))
        c.start()
        #expect(await until(clock) { client.requests.contains("RestartForUpgrade") })
        #expect(await until(clock) { clock.waits.count >= 5 })
        #expect(client.requests.filter { $0 == "RestartForUpgrade" }.count == 1)
        #expect(c.status == .updatePending)
        #expect(installer.calls.filter { $0 == "ensureCurrent" }.count == 1, "the LaunchAgent is looked at once: \(installer.calls)")
        await c.close()
    }
}
