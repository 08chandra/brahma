import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension DisplayGateFreshnessTests {
    /// Plan G3: a log line written before its value was stored is withheld on the next poll.
    @Test func logLineStoredLaterIsWithheld() async throws {
        let w = try await WorkWorld.make()
        let surface = try LiveModelLayerTests.webSurface(w)
        let layout = EngineLayout(workspace: URL(fileURLWithPath: w.company.workspacePath, isDirectory: true))
        try FileManager.default.createDirectory(at: layout.previewLogs, withIntermediateDirectories: true)
        try "compiling\nusing key \(Self.value)\ndone\n".write(to: layout.previewLog(name: "web"), atomically: true, encoding: .utf8)
        try w.store.savePreviewState(PreviewState(surfaceId: surface.id, companyId: w.company.id, status: .building, commit: "abcdef1234567",
                                                  logPath: layout.previewLog(name: "web").path, updatedAt: Date()))
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        func tail() -> [Shown] {
            guard case .status(_, _, let t) = w.model.previewBody(forTab: PreviewTabID.surface(surface.id)) else { return [] }
            return t
        }
        #expect(tail().contains { $0.text.contains(Self.value) }, "not a value yet")
        try w.store.setSecret(companyId: w.company.id, name: "KEY_1", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
        #expect(tail().map(\.text) == ["compiling", RefBodies.withheldLine, "done"])
    }
}
