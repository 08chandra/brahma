import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// C6 fix round 3, controller Rulings C6-3 (I-1) and C6-4: agent mode binds `mint` whatever its arguments, and every public owner
/// entry point the final wave hasn't tokenised yet refuses in an agent process before any lookup (`ProcessRole.refuseInAgentProcess`).
/// Agent mode is simulated for the test's own task (`simulatingAgentProcess`), so the process-wide mode of the test process is never
/// touched.
@MainActor @Suite(.scratch) struct AgentModeGuardTests {
    nonisolated static let entryPoints = ["ownerDecide", "ownerAnswer", "ownerRescind", "acknowledge", "vouchFile(companyId)", "vouchFile(alertAskId)",
                                          "vouchResource", "purgeResource", "setResourceScope", "approveAccess", "provideSecret",
                                          "declineFileRequest", "answerFileRequest",
                                          // Final wave B1 (C6-4 + FR I-2 + C7b m-7): every owner API takes the principal, and refuses in
                                          // agent mode even when handed one.
                                          "ownerReplan", "kbVouch", "vouchRestoredCommits", "exportRef", "sendFileAsk", "ownerDrop",
                                          "createShowRequest", "cancelShowRequest", "addResources", "addLink", "setPreset",
                                          "clearTaintHolds", "vouchItem", "extensionApprove", "extensionRemove", "extensionRollback",
                                          // Fix round 1: the autonomy preset.
                                          "setAutonomy",
                                          // Re-review I-1.
                                          "trustImport", "clearCompanyLabTaint", "clearLabTaint", "clearMachineLabTaint", "acceptMainCommit",
                                          "adoptMain", "takeOutOfMain", "completeHumanTask", "declineHumanTask",
                                          // Final wave B3 (item 28, FW-B1 re-review Named risk 3): the interim guard on every remaining
                                          // owner mutator that takes a plain `.owner` sender or no sender at all (Plan S threads the principal).
                                          "updateCompany(row)", "updateCompany(closure)", "setAutoMerge", "setAutoMergeSmall", "setMergeSettings",
                                          "requestMergeRetry", "resumeMergeQueue", "requestManualSmoke", "requestRollback", "setHosting",
                                          "deleteArtifact", "upsertPreviewSurface(owner)", "removePreviewSurface(owner)",
                                          "requestPreviewRestart(owner)", "readoptBranch(owner)", "setPlanTier", "setWeeklyShare",
                                          "setOwnerReserve", "setManager", "hire",
                                          // Final wave B4 (item 28 remainder, B3 re-review m-3): the lower-value owner mutators.
                                          "kbRollback", "kbSetStatus", "ownerDeleteMemory", "inheritMemory", "setActingCEO",
                                          // Plan O Task O13 fix round: What next.
                                          "requestNextTasks", "ownerChoose",
                                          // Plan O Task O15: the setup card's dismissal.
                                          "dismissSetup", "restoreSetup"]

    @Test func mintRefusesInAgentModeWhateverTheArguments() throws {
        // The simulation exists only in debug builds (round 5, R4-1): a release test build (`swift test -c release -Xswiftc
        // -enable-testing`, the perf command) compiles this test without it and still runs the owner-mode half.
        #if DEBUG
        try OwnerPrincipal.simulatingAgentProcess {
            #expect(OwnerPrincipal.processRole == .agent)
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint() }
            // I-1: the seam can't lift agent mode.
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint(role: .owner, environment: [:], ancestors: [1], runningTurnPids: []) }
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint(role: .unknown, environment: [:], ancestors: [1], runningTurnPids: []) }
            #expect(throws: WorkError.self) { try ProcessRole.refuseInAgentProcess() }
        }
        #endif
        // An owner surface: both work.
        _ = try OwnerPrincipal.mint()
        try ProcessRole.refuseInAgentProcess()
        // The seam still simulates an agent role for a test of the refusal itself.
        #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint(role: .agent, environment: [:], ancestors: [1], runningTurnPids: []) }
    }

    /// Round 4, N-1: the test override can only force agent mode, never lift it. A process whose stored role is `.agent` is an
    /// agent's whatever the simulation says (`effectiveRole` is what `processRole`, `mint` and the guard read); a nested simulation
    /// stays agent; and the override is a private `Bool` nothing outside `OwnerPrincipal.swift` names, so no code can bind it to
    /// `.owner` (or to anything but agent mode).
    @Test func overrideNeverLiftsAgentMode() throws {
        for simulated in [false, true] {
            #expect(OwnerPrincipal.effectiveRole(stored: .agent, simulatedAgent: simulated) == .agent, "stored agent, simulated \(simulated)")
            for stored in [ProcessRole.unknown, .owner] {
                #expect(OwnerPrincipal.effectiveRole(stored: stored, simulatedAgent: simulated) == (simulated ? .agent : stored), "\(stored), \(simulated)")
            }
        }
        #if DEBUG
        try OwnerPrincipal.simulatingAgentProcess {
            try OwnerPrincipal.simulatingAgentProcess { #expect(OwnerPrincipal.processRole == .agent) }
            #expect(OwnerPrincipal.processRole == .agent)
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint() }
            for role: ProcessRole? in [.owner, .unknown, nil] {
                #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint(role: role, environment: [:], ancestors: [], runningTurnPids: []) }
            }
            #expect(throws: WorkError.self) { try ProcessRole.refuseInAgentProcess() }
        }
        #endif
        // Test-scoped: no source file but `OwnerPrincipal.swift` names the override, and that file binds it only to `true`.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appending(path: "Sources")
        let walker = try #require(FileManager.default.enumerator(atPath: sources.path))
        var owner = ""
        for case let rel as String in walker where rel.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appending(path: rel), encoding: .utf8)
            if rel.hasSuffix("Principal/OwnerPrincipal.swift") { owner = text; continue }
            for token in ["simulatedAgent", "simulatingAgentProcess", "roleOverride"] { #expect(!text.contains(token), "\(rel) names \(token)") }
        }
        #expect(!owner.contains("roleOverride"))
        #expect(owner.contains("@TaskLocal private static var simulatedAgent = false"))
        #expect(owner.components(separatedBy: "$simulatedAgent.withValue(").count == 2)
        #expect(owner.contains("$simulatedAgent.withValue(true, operation: body)"))
    }

    @Test(arguments: entryPoints) func ownerEntryPointsRefuseInAgentMode(_ api: String) throws {
        let w = try RefWorld()
        let s = w.store, cId = w.company.id, paths = w.paths, now = w.now
        let vault = ContentVault(paths: paths)
        // Minted in owner mode, before the simulation: a principal that leaked into an agent process still refuses there.
        let owner = try OwnerPrincipal.mint()
        let drop = ResourceDrop(context: .cli, scope: .company)
        func call() throws {
            switch api {
            case "ownerDecide": _ = try s.ownerDecide(askId: "nope", approve: true, now: now, owner: owner)
            case "ownerAnswer": _ = try s.ownerAnswer(askId: "nope", text: "x", now: now, owner: owner)
            case "ownerRescind": _ = try s.ownerRescind(askId: "nope", now: now, owner: owner)
            case "acknowledge": _ = try s.acknowledge(askId: "nope", now: now, owner: owner)
            case "vouchFile(companyId)": _ = try s.vouchFile(companyId: cId, fileId: "nope", sha256: "00", now: now, owner: owner)
            case "vouchFile(alertAskId)": _ = try s.vouchFile(alertAskId: "nope", now: now, owner: owner)
            case "vouchResource": _ = try s.vouchResource(companyId: cId, number: 999, contentVault: vault, paths: paths, now: now, owner: owner)
            case "purgeResource": _ = try s.purgeResource(companyId: cId, number: 999, backups: [], contentVault: vault, paths: paths, now: now, owner: owner)
            case "setResourceScope": try s.setResourceScope(companyId: cId, number: 999, scope: .company, futureHolders: false, contentVault: vault, paths: paths, owner: owner)
            case "approveAccess": _ = try s.approveAccess(askId: "nope", scope: .once, duration: .turn, now: now, owner: owner)
            case "provideSecret": _ = try s.provideSecret(askId: "nope", value: "v", isTest: true, vault: MemoryVault(), now: now, owner: owner)
            case "declineFileRequest": _ = try s.declineFileRequest(companyId: cId, askId: "nope", note: "", now: now, owner: owner)
            case "answerFileRequest":
                _ = try s.answerFileRequest(companyId: cId, askId: "nope", plan: DropPlan(), contentVault: vault, secretVault: MemoryVault(),
                                            knownValues: [], paths: paths, now: now, owner: owner)
            case "ownerReplan": _ = try s.ownerReplan(askId: "nope", text: "x", now: now, owner: owner)
            case "kbVouch": try s.kbVouch(companyId: cId, path: "Nope/Page", now: now, owner: owner)
            case "vouchRestoredCommits": _ = try s.vouchRestoredCommits(companyId: cId, epochIds: ["nope"], now: now, owner: owner)
            case "exportRef":
                _ = try s.exportRef(companyId: cId, ref: WorkRef(kind: .resource, id: "999"), to: paths.home, knownValues: [], paths: paths,
                                    now: now, owner: owner)
            case "sendFileAsk": _ = try s.sendFileAsk(companyId: cId, toHandle: "@nope", description: "x", itemKey: nil, now: now, owner: owner)
            case "ownerDrop":
                _ = try s.ownerDrop(companyId: cId, context: .cli, plan: DropPlan(), drop: drop, contentVault: vault, secretVault: MemoryVault(),
                                    knownValues: [], paths: paths, now: now, owner: owner)
            case "createShowRequest":
                _ = try s.createShowRequest(companyId: cId, kind: .show, query: "x", attachedRef: nil,
                                            routed: RoutedTarget(target: .concierge, reason: "x", busy: false), candidates: [], now: now, owner: owner)
            case "cancelShowRequest": try s.cancelShowRequest(companyId: cId, id: "nope", now: now, owner: owner)
            case "addResources":
                _ = try s.addResources(companyId: cId, plan: DropPlan(), drop: drop, contentVault: vault, secretVault: MemoryVault(),
                                       knownValues: [], paths: paths, now: now, owner: owner)
            case "addLink": _ = try s.addLink(companyId: cId, url: "https://example.com", drop: drop, contentVault: vault, now: now, owner: owner)
            case "setPreset": try s.setPreset(companyId: "nope", .autoModeLowRisk, enabled: true, owner: owner)
            case "clearTaintHolds": _ = try s.clearTaintHolds(companyId: "nope", now: now, owner: owner)
            case "vouchItem": try s.vouchItem(itemId: "nope", now: now, owner: owner)
            case "setAutonomy": try s.setAutonomy(companyId: "nope", .auto, owner: owner)
            case "trustImport": _ = try s.trustImport(companyId: "nope", now: now, owner: owner)
            case "clearCompanyLabTaint": _ = try s.clearCompanyLabTaint(companyId: "nope", now: now, owner: owner)
            case "clearLabTaint": _ = try s.clearLabTaint(companyId: cId, agentId: "nope", now: now, owner: owner)
            case "clearMachineLabTaint": _ = try s.clearMachineLabTaint(now: now, owner: owner)
            case "acceptMainCommit": _ = try s.acceptMainCommit(companyId: "nope", ref: "nope", owner: owner)
            case "adoptMain": _ = try s.adoptMain(companyId: "nope", now: now, owner: owner)
            case "takeOutOfMain": _ = try s.takeOutOfMain(companyId: "nope", now: now, owner: owner)
            case "completeHumanTask": _ = try s.completeHumanTask(companyId: cId, askId: "nope", values: [:], vault: MemoryVault(), now: now, owner: owner)
            case "declineHumanTask": _ = try s.declineHumanTask(companyId: cId, askId: "nope", note: "", now: now, owner: owner)
            case "extensionApprove": try ExtensionLibrary.approve(askId: "nope", roles: nil, store: s, paths: paths, now: now, owner: owner)
            case "extensionRemove": try ExtensionLibrary.remove(companyId: cId, id: "nope", store: s, paths: paths, now: now, owner: owner)
            case "extensionRollback": try ExtensionLibrary.rollback(companyId: cId, id: "nope", store: s, paths: paths, now: now, owner: owner)
            // Item 28: a bogus company or id where there is one; a real company only for the two owner-settings writes that take none.
            case "updateCompany(row)":
                var copy = try #require(try s.company(id: cId))
                copy.id = "nope"
                try s.updateCompany(copy)
            case "updateCompany(closure)": _ = try s.updateCompany(id: "nope") { $0.priorityWeight = 2 }
            case "setAutoMerge": try s.setAutoMerge(true, now: now)
            case "setAutoMergeSmall": try s.setAutoMergeSmall(companyId: "nope", true, now: now)
            case "setMergeSettings": try s.setMergeSettings(companyId: "nope", MergeSettings(), by: .owner, now: now)
            case "requestMergeRetry": try s.requestMergeRetry(requestId: "nope", by: .owner, now: now)
            case "resumeMergeQueue": _ = try s.resumeMergeQueue(companyId: "nope", by: .owner, now: now)
            case "requestManualSmoke": _ = try s.requestManualSmoke(companyId: "nope", by: .owner, now: now)
            case "requestRollback": _ = try s.requestRollback(companyId: cId, releaseRef: "R-999", by: .owner, now: now)
            case "setHosting": _ = try s.setHosting(companyId: "nope", by: .owner, project: "p", now: now)
            case "deleteArtifact": try s.deleteArtifact(id: "nope", by: .owner, now: now)
            case "upsertPreviewSurface(owner)": _ = try s.upsertPreviewSurface(companyId: "nope", by: .owner, PreviewDraft(name: "web", run: "x", url: nil), now: now)
            case "removePreviewSurface(owner)": _ = try s.removePreviewSurface(companyId: "nope", name: "web", by: .owner, now: now)
            case "requestPreviewRestart(owner)": try s.requestPreviewRestart(surfaceId: "nope", by: .owner, now: now)
            case "readoptBranch(owner)": _ = try s.readoptBranch(itemId: "nope", by: .owner, head: nil, now: now)
            case "setPlanTier": try s.setPlanTier(s.planTier())
            case "setWeeklyShare": try s.setWeeklyShare(s.weeklyShare())
            case "setOwnerReserve": try s.setOwnerReserve(companyId: "nope", nil)
            case "setManager": try s.setManager(agentId: "nope", managerId: nil)
            case "hire": _ = try s.hire(companyId: "nope", name: "nobody", role: "r", model: "m")
            case "kbRollback": _ = try s.kbRollback(companyId: cId, path: "Nope/Page", to: 1, now: now)
            case "kbSetStatus": try s.kbSetStatus(companyId: cId, path: "Nope/Page", status: .deprecated, now: now)
            case "ownerDeleteMemory": _ = try s.ownerDeleteMemory(companyId: cId, number: 999, now: now)
            case "inheritMemory": _ = try s.inheritMemory(companyId: cId, from: "nope", to: "nope-2", now: now)
            case "setActingCEO": _ = try s.setActingCEO(companyId: cId, agentId: "nope", now: now)
            case "requestNextTasks": _ = try s.requestNextTasks(companyId: cId, now: now, owner: owner)
            case "ownerChoose": _ = try s.ownerChoose(askId: "nope", option: 1, now: now, owner: owner)
            case "dismissSetup": try s.dismissSetup(companyId: cId, now: now, owner: owner)
            case "restoreSetup": try s.restoreSetup(companyId: cId, owner: owner)
            default: Issue.record("unknown entry point \(api)")
            }
        }
        // Agent mode: the generic refusal, before any lookup (the ids are bogus on purpose: a lookup would say so instead).
        // Debug builds only, where the simulation exists (round 5, R4-1).
        #if DEBUG
        try OwnerPrincipal.simulatingAgentProcess {
            do {
                try call()
                Issue.record("\(api) ran in agent mode")
            } catch let e as WorkError {
                #expect(e.message == Store.refUnavailable, "\(api): \(e.message)")
            } catch {
                Issue.record("\(api) failed in agent mode with \(error), not the generic refusal")
            }
        }
        #endif
        // Owner mode: the guard is silent; the call fails on its bogus id (never with the generic refusal) or works. (`exportRef`
        // answers a ref that doesn't exist with the generic text itself, as every ref read does.)
        do { try call() } catch let e as WorkError { if api != "exportRef" { #expect(e.message != Store.refUnavailable, "\(api)") } } catch {}
    }

    /// Item 28: the four mutators an agent legitimately calls through its tools (`PreviewTools`, `LeadTools`) keep their agent-sender
    /// path in an agent process; only a forged `.owner` sender is refused there.
    @Test func agentSenderMutatorsStillRunInAgentMode() throws {
        let w = try RefWorld()
        let s = w.store, cId = w.company.id, now = w.now
        #if DEBUG
        try OwnerPrincipal.simulatingAgentProcess {
            func notTheGenericRefusal(_ body: () throws -> Void) -> Bool {
                do { try body(); return true } catch let e as WorkError { return e.message != Store.refUnavailable } catch { return true }
            }
            // The agent's own preview surface: upsert, restart and remove run (the draft is validated and stored as the agent's).
            let surface = try s.upsertPreviewSurface(companyId: cId, by: .agent(w.eng1.id), PreviewDraft(name: "web", run: "npm start", url: "http://localhost:3000"), now: now)
            try s.requestPreviewRestart(surfaceId: surface.id, by: .agent(w.eng1.id), now: now)
            _ = try s.removePreviewSurface(companyId: cId, name: "web", by: .agent(w.eng1.id), now: now)
            // A lead's re-adopt fails on its own rule (the item isn't leased), never with the generic refusal.
            #expect(notTheGenericRefusal { _ = try s.readoptBranch(itemId: w.item.id, by: .agent(w.eng1.id), head: nil, now: now) })
            // The same calls with a forged `.owner` sender are refused before any lookup.
            #expect(throws: WorkError.self) { _ = try s.upsertPreviewSurface(companyId: cId, by: .owner, PreviewDraft(name: "web", run: "x", url: nil), now: now) }
            #expect(throws: WorkError.self) { _ = try s.readoptBranch(itemId: w.item.id, by: .owner, head: nil, now: now) }
        }
        #endif
    }

    /// Item 28 (FW-B1 re-review Named risk 3): `updateCompany` can no longer reach the `autonomy` or `autoMergeSmall` columns, so
    /// the only writers are the guarded setters (`setAutonomy` with the owner principal; `setAutoMergeSmall`). The row form keeps
    /// the stored values (a stale copy never overwrites them); the closure form refuses a change outright.
    @Test func updateCompanyRoutesAutonomyThroughTheSetters() throws {
        let w = try RefWorld()
        let s = w.store, cId = w.company.id
        var copy = try #require(try s.company(id: cId))
        #expect(copy.autonomy == .important && !copy.autoMergeSmall)
        copy.autonomy = .auto
        copy.priorityWeight = 3
        try s.updateCompany(copy)
        var stored = try #require(try s.company(id: cId))
        #expect(stored.autonomy == .important && stored.priorityWeight == 3, "the row form writes the other fields, never autonomy")
        #expect(throws: WorkError.self) { _ = try s.updateCompany(id: cId) { $0.autonomy = .auto } }
        #expect(throws: WorkError.self) { _ = try s.updateCompany(id: cId) { $0.autoMergeSmall = true } }
        stored = try #require(try s.company(id: cId))
        #expect(stored.autonomy == .important && !stored.autoMergeSmall && stored.priorityWeight == 3)
        // The setters are the way.
        try s.setAutonomy(companyId: cId, .auto, owner: try OwnerPrincipal.mint())
        try s.setAutoMergeSmall(companyId: cId, true)
        stored = try #require(try s.company(id: cId))
        #expect(stored.autonomy == .auto && stored.autoMergeSmall)
        // And a later row update keeps what the setters wrote.
        copy = stored
        copy.autonomy = .everything
        copy.autoMergeSmall = false
        try s.updateCompany(copy)
        stored = try #require(try s.company(id: cId))
        #expect(stored.autonomy == .auto && stored.autoMergeSmall)
    }
}
