import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaTestSupport

/// Plan O Task O2 (spec §6.1.3, M4): `ProcessRole.ownerClient` is sticky, can never mint an `OwnerPrincipal`, and every
/// owner-only Store API refuses in it with the generic refusal.
@Suite(.scratch) struct OwnerClientRoleTests {
    @Test func mintRefusedInOwnerClient() throws {
        _ = try OwnerPrincipal.test   // the owner test process can mint…
        OwnerPrincipal.simulatingOwnerClientProcess {
            #expect(OwnerPrincipal.processRole == .ownerClient)
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint() }
            #expect(throws: OwnerPrincipalError.self) { try OwnerPrincipal.mint(runningTurnPids: []) }
            #expect(throws: OwnerPrincipalError.self) {
                try OwnerPrincipal.mint(role: nil, environment: [:], ancestors: [], runningTurnPids: [])
            }
        }
        #expect(throws: OwnerPrincipalError.self) {
            try OwnerPrincipal.mint(role: .ownerClient, environment: [:], ancestors: [], runningTurnPids: [])
        }
    }

    @Test func roleIsSticky() {
        // ownerClient → owner: stays ownerClient; agent → ownerClient: stays agent; ownerClient → agent: narrows to agent.
        #expect(OwnerPrincipal.transition(from: .ownerClient, entering: .owner) == .ownerClient)
        #expect(OwnerPrincipal.transition(from: .ownerClient, entering: .unknown) == .ownerClient)
        #expect(OwnerPrincipal.transition(from: .agent, entering: .ownerClient) == .agent)
        #expect(OwnerPrincipal.transition(from: .agent, entering: .owner) == .agent)
        #expect(OwnerPrincipal.transition(from: .ownerClient, entering: .agent) == .agent)
        #expect(OwnerPrincipal.transition(from: .owner, entering: .ownerClient) == .ownerClient)
        #expect(OwnerPrincipal.transition(from: .unknown, entering: .ownerClient) == .ownerClient)
        // The effective role only narrows, whatever the seams say.
        #expect(OwnerPrincipal.effectiveRole(stored: .ownerClient, simulatedAgent: false) == .ownerClient)
        #expect(OwnerPrincipal.effectiveRole(stored: .agent, simulatedAgent: false, simulatedOwnerClient: true) == .agent)
        #expect(OwnerPrincipal.effectiveRole(stored: .owner, simulatedAgent: false, simulatedOwnerClient: true) == .ownerClient)
        #expect(OwnerPrincipal.effectiveRole(stored: .ownerClient, simulatedAgent: true) == .agent)
    }

    /// The seam cannot lift a role: inside a simulated agent, a simulated owner client is still an agent.
    @Test func seamOnlyNarrows() {
        OwnerPrincipal.simulatingAgentProcess {
            OwnerPrincipal.simulatingOwnerClientProcess { #expect(OwnerPrincipal.processRole == .agent) }
        }
    }

    @Test func refusalIsGeneric() throws {
        let agentText: String? = OwnerPrincipal.simulatingAgentProcess {
            do { try ProcessRole.refuseInAgentProcess(); return nil } catch let e as WorkError { return e.message } catch { return "\(error)" }
        }
        let clientText: String? = OwnerPrincipal.simulatingOwnerClientProcess {
            do { try ProcessRole.refuseUnlessOwnerProcess(); return nil } catch let e as WorkError { return e.message } catch { return "\(error)" }
        }
        #expect(agentText != nil)
        #expect(agentText == clientText)   // no oracle about which role refused
    }

    @Test func forgedOwnerSenderRefused() {
        OwnerPrincipal.simulatingOwnerClientProcess {
            #expect(throws: WorkError.self) { try ProcessRole.refuseForgedOwner(.owner) }
            #expect(throws: Never.self) { try ProcessRole.refuseForgedOwner(.system) }
        }
    }

    // MARK: EveryOwnerApiRefusesOwnerClientRole

    /// Every `public func` in `Sources/BrahmaCore` whose signature takes an `OwnerPrincipal` or whose body calls one of the
    /// owner-process guards (comments blanked).
    static func guardedApis() throws -> [String] {
        // Plan R: BrahmaCore and every target split out of it (`MovedPaths.targetRoots`), and the engine client (Task 14).
        let roots = (MovedPaths.targetRoots(of: "Sources/BrahmaCore") + ["Sources/BrahmaEngineClient", "Sources/BrahmaService"]).map { planORepoRoot().appending(path: $0) }
        var names: [String] = []
        for root in roots {
            for case let file as URL in try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)) where file.pathExtension == "swift" {
                let code = planOCommentBlanked(try String(contentsOf: file, encoding: .utf8))
                let lines = code.components(separatedBy: "\n")
                var i = 0
                while i < lines.count {
                    let line = lines[i]
                    guard let r = line.range(of: "public func "), !line.contains("static func refuse") else { i += 1; continue }
                    let indent = line.prefix { $0 == " " }.count
                    let name = String(line[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                    var body = line
                    var j = i + 1
                    while j < lines.count {
                        body += "\n" + lines[j]
                        if lines[j].hasPrefix(String(repeating: " ", count: indent) + "}") { break }
                        j += 1
                    }
                    let signature = body.components(separatedBy: "{").first ?? ""
                    if signature.contains("OwnerPrincipal") || body.contains("refuseInAgentProcess()") || body.contains("refuseUnlessOwnerProcess()")
                        || body.contains("refuseForgedOwner(") {
                        names.append("\(file.deletingPathExtension().lastPathComponent).\(name)")
                    }
                    i = j + 1
                }
            }
        }
        return names.sorted()
    }

    @Test func everyOwnerApiIsGuarded() throws {
        let apis = try Self.guardedApis()
        // The 20 APIs `OwnerPrincipal.swift:11-15` lists (and more since): the scan must find at least those.
        #expect(apis.count >= 20, "\(apis)")
        for needle in ["ownerDecide", "ownerAnswer", "ownerRescind", "acknowledge", "vouchFile", "vouchResource", "vouchItem",
                       "purgeResource", "setResourceScope", "approveAccess", "provideSecret", "declineFileRequest", "answerFileRequest",
                       "setAutonomy", "setAutoMerge", "setAutoMergeSmall", "updateCompany", "setUltraShare", "pairOwnerClient",
                       "revokeOwnerClient", "setOwnerClientOnWeakProfiles"] {
            #expect(apis.contains { $0.hasSuffix("." + needle) }, "\(needle) is not guarded")
        }
    }

    /// The enumerated call leg: each owner API, called in the `ownerClient` role (with a principal minted before the role was
    /// entered, the strongest case), throws `WorkError.forbidden` before any lookup (the ids do not exist).
    @Test func EveryOwnerApiRefusesOwnerClientRole() throws {
        let store = try Store.inMemory()
        let owner = try OwnerPrincipal.test
        let dir = try tempDir()
        let paths = BrahmaPaths(home: dir.appending(path: "home"), workspaces: dir.appending(path: "ws"))
        let keys = InMemoryOwnerClientKeyStore()
        let now = Date()
        let calls: [(String, () throws -> Void)] = [
            ("ownerDecide", { _ = try store.ownerDecide(askId: "x", approve: true, owner: owner) }),
            ("ownerAnswer", { _ = try store.ownerAnswer(askId: "x", text: "t", owner: owner) }),
            ("ownerReplan", { _ = try store.ownerReplan(askId: "x", text: "t", owner: owner) }),
            ("ownerRescind", { _ = try store.ownerRescind(askId: "x", owner: owner) }),
            ("acknowledge", { _ = try store.acknowledge(askId: "x", owner: owner) }),
            ("vouchItem", { try store.vouchItem(itemId: "x", now: now, owner: owner) }),
            ("vouchFile", { _ = try store.vouchFile(alertAskId: "x", now: now, owner: owner) }),
            ("approveAccess", { _ = try store.approveAccess(askId: "x", scope: .agent, duration: .turn, owner: owner) }),
            ("setAutonomy", { try store.setAutonomy(companyId: "x", .auto, owner: owner) }),
            ("setAutoMerge", { try store.setAutoMerge(true) }),
            ("setAutoMergeSmall", { try store.setAutoMergeSmall(companyId: "x", true) }),
            ("updateCompany", { _ = try store.updateCompany(id: "x") { _ in } }),
            ("setUltraShare", { try store.setUltraShare(companyId: "x", percent: 10) }),
            ("clearTaintHolds", { _ = try store.clearTaintHolds(companyId: "x", now: now, owner: owner) }),
            ("pairOwnerClient", { _ = try store.pairOwnerClient(name: "c", owner: owner, keys: keys, paths: paths) }),
            ("revokeOwnerClient", { _ = try store.revokeOwnerClient(name: "c", owner: owner, keys: keys, paths: paths) }),
            ("setOwnerClientOnWeakProfiles", { try store.setOwnerClientOnWeakProfiles(true, owner: owner) }),
            ("refuseForgedOwner", { try ProcessRole.refuseForgedOwner(.owner) }),
            // Plan O Task O13 fix round.
            ("requestNextTasks", { _ = try store.requestNextTasks(companyId: "x", owner: owner) }),
            ("ownerChoose", { _ = try store.ownerChoose(askId: "x", option: 1, owner: owner) }),
            // Plan O Task O15.
            ("dismissSetup", { try store.dismissSetup(companyId: "x", owner: owner) }),
            ("restoreSetup", { try store.restoreSetup(companyId: "x", owner: owner) }),
        ]
        var notRefused: [String] = []
        OwnerPrincipal.simulatingOwnerClientProcess {
            for (name, call) in calls {
                do { try call(); notRefused.append(name) } catch let e as WorkError {
                    if case .forbidden = e {} else { notRefused.append("\(name): \(e)") }
                } catch { notRefused.append("\(name): \(error)") }
            }
        }
        #expect(notRefused.isEmpty, "\(notRefused)")
        #expect(calls.count >= 18)
    }
}
