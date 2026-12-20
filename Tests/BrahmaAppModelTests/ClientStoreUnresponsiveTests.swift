import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel

/// Final review, a mutation that survived: under a live service that does not answer (`service.lock` names it; its build
/// is unknown) the app never migrates the database. It waits, and gives up with `updatePending`; it migrates only once no
/// service is there.
extension EngineConnectionTests {
    @Test func appNeverMigratesUnderAServiceThatDoesNotAnswer() throws {
        let (store, _) = try makeHome()
        let app = BuildStamp(version: "1", build: "11.new")
        var policies: [MigrationPolicy] = [], migrated = 0, clock = 0.0, progress: [ClientStore.Progress] = [], looks = 0
        #expect(throws: ClientStoreError.updatePending) {
            _ = try ClientStore.open(build: app, store: { policy in
                policies.append(policy)
                throw StoreError.migrationPending(count: 1)
            }, service: { looks += 1; return .unresponsive },
            installer: { Issue.record("the LaunchAgent is not looked at for a service whose build is unknown"); return nil },
            askUpgrade: { Issue.record("a service that does not answer cannot be asked") },
            migrate: { migrated += 1; return store }, asks: UpgradeAsks(), progress: { progress.append($0) }, wait: .seconds(30),
            pause: { clock += Double($0.components.seconds) + 0.5 }, now: { clock })
        }
        #expect(migrated == 0, "never migrated under a live service")
        #expect(looks > 10, "it kept looking for the whole wait: \(looks)")
        #expect(!policies.isEmpty && policies.allSatisfy { $0 == .refuseIfPending })
        #expect(!progress.isEmpty && progress.allSatisfy { $0 == .waitingForUpgrade })

        // The service went (killed, or it ended): now the app migrates, with the engine suspended.
        var asked = 0
        looks = 0
        let opened = try ClientStore.open(build: app, store: { policy in
            if policy == .refuseIfPending { throw StoreError.migrationPending(count: 1) }
            return store
        }, service: { looks += 1; return looks < 3 ? .unresponsive : .none }, installer: { nil }, askUpgrade: { asked += 1 },
        migrate: { migrated += 1; return store }, asks: UpgradeAsks(), pause: { _ in }, now: { 0 })
        guard case .opened(let got) = opened else { Issue.record("\(opened)"); return }
        #expect(got === store && migrated == 1 && asked == 0 && looks == 3)
    }
}
