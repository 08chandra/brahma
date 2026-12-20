import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

extension EngineConnectionTests {
    /// Final review F5: the boot with a pending migration while another engine holds the engine lock (an older app still
    /// open): the owner reads who may hold it and what to do, never the error's name; no schema choice is offered.
    @Test func bootUnderAHeldEngineLockSaysWhoHoldsItAndWhatToDo() async throws {
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in
            try ClientStore.open(build: BuildStamp(version: "1.2.0", build: "500.app"),
                                 store: { _ in throw StoreError.migrationPending(count: 1) }, service: { .none }, installer: { nil },
                                 askUpgrade: {}, migrate: { throw OrchestratorLockError.alreadyRunning })
        }, repoint: { _, _, _ in .done }, restartOnThisVersion: {})
        await boot.run()
        guard case .failure(let error)? = boot.outcome else { Issue.record("\(String(describing: boot.outcome))"); return }
        #expect(error.message == EngineHeldText.boot)
        #expect(!error.message.contains("alreadyRunning"))
        #expect(error.message.contains("older Brahma app") && error.message.contains("brahma run") && error.message.contains("Quit it"))
        #expect(!error.schemaMismatch)
    }

    /// Final review F9: one wording wherever the app says another engine holds the lock; none blames only `brahma run`.
    @Test func waitingForTheLockNamesEveryHolder() {
        for text in [EngineHeldText.boot, EngineHeldText.banner.text, EngineHeldText.state(pid: 7).text, EngineHeldText.state(pid: nil).text] {
            #expect(text.contains(EngineHeldText.holders), "\(text)")
        }
        #expect(EngineHeldText.menu.contains("older app") && EngineHeldText.menu.contains("brahma run"))
        let gate = DisplayGate.unread
        #expect(EngineStatus.waitingForLock(7).shown(gate: gate) == EngineHeldText.state(pid: 7))
        #expect(EngineStatus.waitingForLock(7).shown(gate: gate).text.contains("(pid 7)"))
        #expect(!EngineStatus.waitingForLock(nil).shown(gate: gate).text.contains("pid"))
    }
}
