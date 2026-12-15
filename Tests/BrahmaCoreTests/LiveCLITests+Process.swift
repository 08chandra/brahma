import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 3: the dev host over real TCP and URLSession (process tier). The unit sibling is
/// `LiveCLITests.devHostServesOnlyItsFolderAndGrantsOnlyTheCopy` (the same answers over a socket pair).
@Suite(.scratch, .processTier) struct LiveCLIProcessTests {
    @Test func devHostServesOverTCP() async throws {
        let root = try tempDir().appending(path: "host", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "R-1"), withIntermediateDirectories: true)
        try "<title>ok</title>".write(to: root.appending(path: "R-1/index.html"), atomically: true, encoding: .utf8)
        let server = try DevHostServer(base: root)
        defer { server.stop() }
        #expect(await DevHostServerProbe.status(server.url) == 404)
        server.serve(folder: "R-1")
        #expect(await DevHostServerProbe.status(server.url) == 200)
        let adapter = LocalCopyHostingAdapter(id: .cloudflarePages, hostDir: root, server: server.url)
        let settings = HostingSettings(companyId: "c", project: "p", updatedAt: Date())
        let ok = server.url.absoluteString
        #expect(adapter.deployURL(fromOutput: "noise\n\(ok)\n", settings: settings)?.absoluteString == ok)
    }
}
