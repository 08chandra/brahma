import Foundation
import Testing
@testable import BrahmaAppModel
import BrahmaCore

/// Controller ruling (final review half B): text that leaves Brahma (Open in…, a link to the browser, the handbook export,
/// the pasteboard) is gated with every company's stored values, each read; a secret that can't be read anywhere refuses it.
@MainActor @Suite(.scratch) struct LeavingBrahmaGateTests {
    static let betaValue = "kp4" + "Wn8Qz2Lr6Tx9"

    /// A second company, Beta, with a stored value; unreadable when its vault entry is gone.
    static func beta(_ w: WorkWorld, readable: Bool) throws {
        let beta = try w.store.createCompany(name: "Beta", goal: "Other", workspacesRoot: w.paths.workspaces)
        try w.store.setSecret(companyId: beta.id, name: "BETA_KEY", value: betaValue, isTest: false, vault: w.model.secretVault)
        if !readable { try w.model.secretVault.delete(companyId: beta.id, name: "BETA_KEY") }
    }

    static func world() async throws -> WorkWorld {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        return w
    }

    // MARK: Open in… and links

    @Test func openInHoldsAnotherCompanysValue() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: true)
        let file = try tempDir().appending(path: "notes.txt")
        try Data("deploy with \(Self.betaValue)\n".utf8).write(to: file)
        let checked = await w.model.handoffCheck(url: file, canonical: "AR-7", kinds: nil)
        #expect(checked.verdict == .holds(names: ["BETA_KEY"]))
        w.model.discardHandoffCopy(checked)
        let link = try #require(URL(string: "https://example.com/?k=\(Self.betaValue)"))
        #expect(await w.model.linkHandoffRefusal(link, companyId: w.company.id) != nil)
        #expect(await w.model.linkHandoffRefusal(try #require(URL(string: "https://example.com/")), companyId: w.company.id) == nil)
    }

    @Test func openInIsRefusedWhenAnySecretIsUnreadable() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: false)
        let file = try tempDir().appending(path: "notes.txt")
        try Data("nothing here\n".utf8).write(to: file)
        let checked = await w.model.handoffCheck(url: file, canonical: "AR-7", kinds: nil)
        #expect(checked.verdict == .refused(AppModel.handoffHeld))
        #expect(checked.copy == nil, "nothing is written for the opener")
        let link = try #require(URL(string: "https://example.com/"))
        #expect(await w.model.linkHandoffRefusal(link, companyId: w.company.id) != nil)
    }

    // MARK: The handbook export

    @Test func handbookExportHoldsAnotherCompanysValue() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: true)
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/pay", body: "# Pay\n\nuse \(Self.betaValue)\n",
                                knownValues: [])
        let handbook = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: w.model.secretVault)
        #expect(await handbook.exportCheck() == .holds(names: []))
    }

    @Test func handbookExportIsRefusedWhenAnySecretIsUnreadable() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: false)
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/plain", body: "# Plain\n\nwords\n", knownValues: [])
        let handbook = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: w.model.secretVault)
        #expect(await handbook.exportCheck() == .refused(HandbookModel.exportHeld))
    }

    @Test func handbookExportCleanWhenEveryValueIsReadable() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: true)
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/plain", body: "# Plain\n\nwords\n", knownValues: [])
        let handbook = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: w.model.secretVault)
        #expect(await handbook.exportCheck() == .clean)
    }

    // MARK: The pasteboard

    @Test func copyWithholdsAnotherCompanysValue() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: true)
        // Drawn with Acme's gate (which doesn't know Beta's value), the text passes; the copy check refuses it.
        let drawn = w.model.companyGate.exact("https://example.com/?k=\(Self.betaValue)", max: 4000)
        #expect(!drawn.isWithheld)
        #expect(await w.model.pasteboardCheck(drawn) == .refused(AppModel.copyHolds))
        #expect(await w.model.pasteboardCheck(.engine("https://example.com/")) == .copy("https://example.com/"))
    }

    @Test func copyIsRefusedWhenAnySecretIsUnreadable() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: false)
        #expect(await w.model.pasteboardCheck(.engine("https://example.com/")) == .refused(AppModel.copyHeld))
    }

    @Test func copyOfAWithheldTextIsRefused() async throws {
        let w = try await Self.world()
        #expect(await w.model.pasteboardCheck(DisplayGate.unread.exact("ok", max: 10)) == .refused(AppModel.copyHolds))
    }

    /// The refusals are engine words: the error line draws them as they are.
    @Test func refusalsAreDrawnAsEngineWords() async throws {
        let w = try await Self.world()
        try Self.beta(w, readable: false)
        w.model.reportEngine(AppModel.copyHeld)
        #expect(w.model.shownError == AppModel.copyHeld)
        w.model.dismissError()
    }
}
