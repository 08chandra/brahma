import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

extension EngineConnectionTests {
    /// Final review F1: an engine running without the login shell's `PATH` says so in the banner (tools may be missing,
    /// why, what to do), and Settings shows where its `PATH` is from; with the login shell's or the saved one no banner.
    @Test func bannerAndSettingsSayWhereTheEnginesPathIsFrom() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths)
        await model.load()
        await model.refreshDisplayGates(force: true)
        defer { model.stopPolling() }
        let client = FakeEngineClient()
        let c = connection(paths, client: client)
        model.engine = c
        #expect(await c.poll())
        #expect(model.shownToolPathWarning == nil && model.shownBannerNotice == nil)
        #expect(model.engineSettings?.rows.contains { $0.label.text == "Tools PATH" } == false, "an engine that does not say")

        let warning = "The engine could not read your login shell's PATH (the login shell /bin/zsh did not answer within 3 seconds), "
            + "and none is saved from an earlier start. Tools installed outside /usr/bin and /bin (Homebrew, nvm: node, gh, rclone) "
            + "may be missing in agent turns, checks, previews and deploys. Check that a new Terminal window opens without an error, then restart the engine: "
            + "Settings › Engine › Restart, or brahma engine restart."
        client.toolPath = ToolPathLine(source: "unavailable", detail: "launchd's only: the login shell /bin/zsh did not answer within 3 seconds",
                                       warning: warning)
        #expect(await c.poll())
        let shown = try #require(model.shownBannerNotice)
        #expect(shown.text == warning && !shown.isWithheld)
        let row = try #require(model.engineSettings?.rows.first { $0.label.text == "Tools PATH" })
        #expect(row.value.text.hasPrefix("launchd's only: the login shell /bin/zsh did not answer"))

        client.toolPath = ToolPathLine(source: "saved", detail: "saved from an earlier start (the login shell /bin/zsh ended with status 1 and gave no PATH)")
        #expect(await c.poll())
        #expect(model.shownBannerNotice == nil)
        #expect(model.engineSettings?.rows.first { $0.label.text == "Tools PATH" }?.value.text.hasPrefix("saved from an earlier start") == true)

        // The startup notice keeps its place; the warning shows when there is none.
        client.toolPath = ToolPathLine(source: "unavailable", detail: "launchd's only", warning: warning)
        #expect(await c.poll())
        model.setStartupNotice("the secret store fell back to a file")
        #expect(model.shownBannerNotice?.text == "the secret store fell back to a file")
        model.setStartupNotice(nil)
        #expect(model.shownBannerNotice?.text == warning)
    }
}
