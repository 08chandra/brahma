import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

/// Final review F4: a service that never comes up is not "Starting" for ever. After a few unanswered starts the app stops
/// starting it and says why and what to do; a data home no service can serve is said at once.
extension EngineConnectionTests {
    /// The service's recorded refusal, as the test sets it: written `age` seconds before the connection's clock says now
    /// (nil: at that moment).
    final class Text: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        private var storedAt: Date?
        var value: String? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
        var at: Date? { get { lock.withLock { storedAt } } set { lock.withLock { storedAt = newValue } } }
    }

    nonisolated static let day = Date(timeIntervalSince1970: 1_800_000_000)

    func quiet(_ paths: BrahmaPaths, client: FakeEngineClient, installer: FakeInstaller, refusal: Text = Text(),
               livePid: Int32? = nil, realSocketCheck: Bool = false, build: BuildStamp = appBuild,
               isExecutable: @escaping @Sendable (URL) -> Bool = { _ in true }) -> EngineConnection {
        let socketProblem: @Sendable (BrahmaPaths) -> String? = { realSocketCheck ? EngineConnection.socketPathProblem($0) : nil }
        return EngineConnection(paths: paths, client: client, installer: installer, program: Self.program, build: build,
                         ownerKeyStore: nil, ownerKey: { Data("k".utf8) }, pollInterval: .seconds(1), upgradeAsks: asks,
                         stoppedByOwner: { _ in false },
                         refusal: { _ in refusal.value.map { ServiceRefusal.Record(text: $0, at: refusal.at ?? Self.day.addingTimeInterval(5)) } },
                         wallClock: { Self.day }, isExecutable: isExecutable, livePid: { _ in livePid },
                         socketProblem: socketProblem,
                         sleep: { [clock = time] in try await clock.sleep($0) }, now: { [clock = time] in clock.now })
    }

    func failure(_ c: EngineConnection) -> String? {
        if case .failed(let why) = c.status { return why }
        return nil
    }

    @Test func afterThreeUnansweredStartsTheReasonIsShownAndNothingMoreIsStarted() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        let refusal = Text()
        refusal.value = "the secret or owner-key store did not open (keychain locked)"
        let c = quiet(paths, client: client, installer: installer, refusal: refusal)
        c.start()
        #expect(await until { self.failure(c) != nil })
        func launches() -> Int { installer.calls.filter { $0 == "launch" }.count }
        #expect(launches() == EngineConnection.quietLaunchLimit)
        #expect(failure(c) == "The engine service does not start: the secret or owner-key store did not open (keychain locked). "
            + "Fix that, then press Retry.")
        // Nothing more is started, however long it lasts; the reason is read again at each poll.
        refusal.value = "the data home is refused: mode 0755"
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 30 })
        #expect(launches() == EngineConnection.quietLaunchLimit)
        #expect(failure(c)?.contains("mode 0755") == true)
        // The owner's Retry starts it again, and a service that answers ends it.
        #expect(await c.recheck() == .requested)
        #expect(launches() == EngineConnection.quietLaunchLimit + 1)
        #expect(c.status == .starting)
        client.reachable = true
        #expect(await until { c.status == .service })
        // The count starts again once a service answered.
        client.reachable = false
        refusal.value = nil
        #expect(await until { self.failure(c) != nil })
        #expect(launches() == 2 * EngineConnection.quietLaunchLimit + 1)
        #expect(failure(c) == "The engine service was started 3 times and did not come up. In Terminal, run brahma engine logs --stderr "
            + "to see why (or brahma engine serve to watch it start), then press Retry.")
        await c.close()
    }

    /// Review L5: a record from before this connection's first unanswered start is another day's, maybe another cause's:
    /// it is not shown.
    @Test func aRefusalFromBeforeTheseStartsIsNotShown() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        let stale = Text()
        stale.value = "the data home is refused: yesterday's cause"
        stale.at = Self.day.addingTimeInterval(-86_400)
        let c = quiet(paths, client: client, installer: installer, refusal: stale)
        c.start()
        #expect(await until { self.failure(c) != nil })
        #expect(failure(c)?.hasPrefix("The engine service was started 3 times and did not come up.") == true, "\(failure(c) ?? "")")
        // One written since (the service refused one of these starts) is.
        stale.at = Self.day.addingTimeInterval(2)
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 2 })
        #expect(failure(c) == "The engine service does not start: the data home is refused: yesterday's cause. Fix that, then press Retry.")
        await c.close()
    }

    /// Review L6: when the start itself cannot be made, its error is what the owner reads.
    @Test func aStartThatCannotBeMadeSaysWhy() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        installer.launchError = .invalid("the engine program is inside the data home")
        let c = quiet(paths, client: client, installer: installer)
        c.start()
        #expect(await until { installer.calls.filter { $0 == "launch" }.count == EngineConnection.quietLaunchLimit })
        let mark = time.waits.count
        #expect(await until { self.time.waits.count > mark + 30 })
        #expect(installer.calls.filter { $0 == "launch" }.count == EngineConnection.quietLaunchLimit)
        let why = try #require(failure(c))
        #expect(why.hasPrefix("The engine service could not be started: ") && why.contains("the engine program is inside the data home")
            && why.hasSuffix("Fix that, then press Retry."), "\(why)")
        // A start that is made again forgets it.
        installer.launchError = nil
        #expect(await c.recheck() == .requested)
        #expect(await until { self.failure(c)?.hasPrefix("The engine service was started 3 times") == true })
        await c.close()
    }

    /// Review (a mutation that survived): an owner's action starts the count again. After the app gave up, Install starts
    /// the service once more and the monitor goes on from there.
    @Test func anOwnersActionStartsTheCountAgain() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        let c = quiet(paths, client: client, installer: installer)
        c.start()
        #expect(await until { self.failure(c) != nil })
        func launches() -> Int { installer.calls.filter { $0 == "launch" }.count }
        #expect(launches() == EngineConnection.quietLaunchLimit)
        await c.install()
        #expect(installer.calls.contains { $0.hasPrefix("install") })
        // Not given up any more: the monitor starts it again, up to the limit, before it says so again.
        #expect(await until { launches() == 2 * EngineConnection.quietLaunchLimit }, "\(installer.calls)")
        await c.close()
    }

    @Test func aLiveServiceThatDoesNotAnswerIsCalledThatWithTheWayOut() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        let stale = Text()
        stale.value = "an earlier refusal"
        let c = quiet(paths, client: client, installer: installer, refusal: stale, livePid: 4711)
        c.start()
        #expect(await until { self.failure(c) != nil })
        #expect(failure(c) == "The engine service is running (pid 4711) but does not answer. In Terminal, run brahma engine kill "
            + "to end it, then press Retry.")
        await c.close()
    }

    @Test func aSocketPathThatIsTooLongIsSaidAtOnceAndNothingIsStarted() async throws {
        let base = try tempDir()
        let home = base.appending(path: String(repeating: "h", count: 120), directoryHint: .isDirectory)
        let paths = BrahmaPaths(home: home, workspaces: base.appending(path: "ws", directoryHint: .isDirectory))
        let bytes = paths.serviceSocket.path.utf8.count
        #expect(bytes > LocalSocket.maxPathBytes)
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        client.reachable = false
        let c = quiet(paths, client: client, installer: installer, realSocketCheck: true)
        c.start()
        #expect(await until(max: 3) { self.failure(c) != nil }, "at the first look")
        let why = try #require(failure(c))
        #expect(why.hasPrefix("The engine can't run for this data home: the engine socket ")
            && why.contains("is \(bytes) bytes long, and macOS allows at most \(LocalSocket.maxPathBytes)") && why.contains("set BRAHMA_HOME to a shorter data home"))
        #expect(!installer.calls.contains("launch"))
        await c.close()
    }
}
