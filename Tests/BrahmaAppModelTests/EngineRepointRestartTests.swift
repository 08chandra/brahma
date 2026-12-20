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
            #expect(c.status == .updatePending)
            #expect(!client.requests.contains("RestartForUpgrade"), "\(client.requests)")
            if keep {
                c.keepRecordedProgram()
                let waits = clock.waits.count
                #expect(await until(clock) { clock.waits.count >= waits + 5 })
                #expect(!client.requests.contains("RestartForUpgrade"), "kept: \(client.requests)")
                #expect(!installer.calls.contains { $0.hasPrefix("install") })
            }
            await c.close()
        }
        #expect(asks.claim(), "the once-per-launch ask was never spent on a restart that changes nothing")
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
        #expect(installer.calls.filter { $0 == "ensureCurrent" }.count == 1, "the LaunchAgent is looked at once: \(installer.calls)")
        await c.close()
    }
}
